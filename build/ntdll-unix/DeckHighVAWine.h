/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (c) 2026 GeekerwanLab
 * Included by virtual_ios.c after the ordinary NT allocation implementation.
 * Preserve the host ceiling and the NT failure for unsupported requests. */
#ifndef GLADIOS_DECK_HIGH_VA_WINE_H
#define GLADIOS_DECK_HIGH_VA_WINE_H

static int deck_va_enabled(void)
{
    const char *option = getenv("MADEIRA_HIGH_VA_PAGES");
    const char *app;
    if (option) return !strcmp(option, "1");
    app = getenv("MADEIRA_STEAM_HOST_APPID");
    return app && !strcmp(app, "2288340");
}

static NTSTATUS deck_va_retry(NTSTATUS status, HANDLE process, void **address, SIZE_T *size,
                              const void *requested, SIZE_T wanted, ULONG flags, ULONG protect)
{
    enum deck_va_result result;
    static unsigned reports;
    int reserve = (flags & MEM_RESERVE) != 0, commit = (flags & MEM_COMMIT) != 0;

    if (process != NtCurrentProcess() || !address || !size || !requested ||
        (reserve ? status != STATUS_CONFLICTING_ADDRESSES : !NT_ERROR(status)) ||
        (flags & ~(MEM_RESERVE | MEM_COMMIT)) || (!reserve && !commit) ||
        (uintptr_t)requested < (uintptr_t)host_addr_space_limit || !deck_va_enabled())
        return status;

    result = deck_va_allocate(ios_jit_current_peb(), (uintptr_t)requested, wanted,
                              (uintptr_t)host_addr_space_limit, ios_wow_base() != 0,
                              reserve, commit, protect);
    if (result != DECK_VA_MISS && __atomic_fetch_add(&reports, 1, __ATOMIC_RELAXED) < 24)
        dprintf(2, "[gva64] op=allocate va=%p bytes=%llu flags=%x prot=%x result=%d\n",
                requested, (unsigned long long)wanted, (unsigned)flags, (unsigned)protect, result);
    if (result != DECK_VA_OK) return status;
    *address = (void *)((uintptr_t)requested & ~(uintptr_t)(DECK_VA_PAGE - 1));
    *size = DECK_VA_PAGE;
    return STATUS_SUCCESS;
}

static int deck_va_query(const void *addr, MEMORY_INFORMATION_CLASS cls, void *buffer,
                         SIZE_T len, SIZE_T *returned, NTSTATUS *status)
{
    struct deck_va_ref ref;
    MEMORY_BASIC_INFORMATION basic;
    MEMORY_REGION_INFORMATION region;
    uintptr_t base;
    unsigned initial, protect;
    SIZE_T written;
    if ((cls != MemoryBasicInformation && cls != MemoryRegionInformation) ||
        deck_va_pin(ios_jit_current_peb(), (uintptr_t)addr, 1, DECK_VA_DESCRIBE, &ref) != DECK_VA_OK)
        return 0;
    base = ref.slot->base;
    initial = ref.slot->initial;
    protect = ref.protect;
    deck_va_unpin(&ref);
    *status = STATUS_INFO_LENGTH_MISMATCH;
    if (cls == MemoryBasicInformation)
    {
        if (len < sizeof(basic)) return 1;
        memset(&basic, 0, sizeof(basic));
        basic.BaseAddress = basic.AllocationBase = (void *)base;
        basic.AllocationProtect = initial;
        basic.Protect = protect;
        basic.RegionSize = DECK_VA_PAGE;
        basic.State = protect ? MEM_COMMIT : MEM_RESERVE;
        basic.Type = MEM_PRIVATE;
        written = sizeof(basic);
        memcpy(buffer, &basic, written);
    }
    else
    {
        if (len < FIELD_OFFSET(MEMORY_REGION_INFORMATION, CommitSize)) return 1;
        memset(&region, 0, sizeof(region));
        region.AllocationBase = (void *)base;
        region.AllocationProtect = initial;
        region.RegionType = 1; /* Private */
        region.RegionSize = DECK_VA_PAGE;
        region.CommitSize = protect ? DECK_VA_PAGE : 0;
        written = len < sizeof(region) ? len : sizeof(region);
        memcpy(buffer, &region, written);
    }
    if (returned) *returned = written;
    *status = STATUS_SUCCESS;
    return 1;
}

/* Only a current-process transfer. The peer pointer may be untrusted. Keep
 * Wine's fault boundary and release the pin even if the peer faults. */
static int deck_va_copy(const void *addr, void *buffer, SIZE_T size, SIZE_T *count,
                        int write, unsigned int *status)
{
    struct deck_va_ref ref;
    enum deck_va_result result;
    if (!size || !deck_va_maybe((uintptr_t)addr)) return 0;
    result = deck_va_pin(ios_jit_current_peb(), (uintptr_t)addr, size,
                         write ? DECK_VA_STORE : DECK_VA_LOAD, &ref);
    if (result == DECK_VA_MISS) return 0;
    *status = STATUS_PARTIAL_COPY;
    if (result == DECK_VA_OK)
    {
        __TRY
        {
            if (write) memmove(ref.data, buffer, size);
            else memmove(buffer, ref.data, size);
            *status = STATUS_SUCCESS;
        }
        __EXCEPT
        {
            *status = STATUS_PARTIAL_COPY;
        }
        __ENDTRY
        deck_va_unpin(&ref);
    }
    if (count) *count = *status == STATUS_SUCCESS ? size : 0;
    return 1;
}
#endif
