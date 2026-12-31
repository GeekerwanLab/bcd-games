/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission: Madeira Converter Exception v1, see LICENSE-EXCEPTION.md. */
/* Stub only the Windows types and current process for this macOS unit test. */
#define main high_va_registry_main
#include "HighVA.c"
#undef main
#include <stddef.h>
typedef int32_t NTSTATUS;
typedef void *HANDLE;
typedef uint32_t ULONG;
typedef size_t SIZE_T;
typedef enum { MemoryBasicInformation, MemoryRegionInformation, Other } MEMORY_INFORMATION_CLASS;
typedef struct {
    void *BaseAddress, *AllocationBase;
    ULONG AllocationProtect;
    SIZE_T RegionSize;
    ULONG State, Protect, Type;
} MEMORY_BASIC_INFORMATION;
typedef struct {
    void *AllocationBase;
    ULONG AllocationProtect, RegionType;
    SIZE_T RegionSize, CommitSize, PartitionId;
} MEMORY_REGION_INFORMATION;
#define STATUS_SUCCESS 0
#define STATUS_CONFLICTING_ADDRESSES ((NTSTATUS)0xc0000018)
#define STATUS_PARTIAL_COPY ((NTSTATUS)0x8000000d)
#define STATUS_INFO_LENGTH_MISMATCH ((NTSTATUS)0xc0000004)
#define NT_ERROR(s) ((s) < 0)
#define MEM_RESERVE 0x2000
#define MEM_COMMIT 0x1000
#define MEM_PRIVATE 0x20000
#define FIELD_OFFSET(t,f) offsetof(t,f)
#define __TRY if (1)
#define __EXCEPT else
#define __ENDTRY
static void *host_addr_space_limit = (void *)LIMIT;
static int wow;
static void *NtCurrentProcess(void) { return &first; }
static void *ios_jit_current_peb(void) { return &first; }
static int ios_wow_base(void) { return wow; }
#include "DeckHighVAWine.h"

int main(void)
{
    NTSTATUS status;
    MEMORY_BASIC_INFORMATION basic;
    MEMORY_REGION_INFORMATION region;
    SIZE_T size = 4096, actual = 0;
    void *base = (void *)HIGH, *ptr = base;
    const NTSTATUS conflict = STATUS_CONFLICTING_ADDRESSES;
    const ULONG flags = MEM_RESERVE | MEM_COMMIT;
    unsigned previous = 0, code, value = 444, received = 0;
    unsetenv("MADEIRA_HIGH_VA_PAGES");
    unsetenv("MADEIRA_STEAM_HOST_APPID");
    assert(!deck_va_enabled());
    setenv("MADEIRA_STEAM_HOST_APPID", "42", 1);
    assert(!deck_va_enabled());
    setenv("MADEIRA_STEAM_HOST_APPID", "2288340", 1);
    assert(deck_va_enabled());
    setenv("MADEIRA_HIGH_VA_PAGES", "0", 1);
    assert(deck_va_retry(conflict, &first, &ptr, &size, base, size, flags, 0x40) == conflict);
    setenv("MADEIRA_HIGH_VA_PAGES", "1", 1);
    assert(deck_va_retry(conflict, &second, &ptr, &size, base, size, flags, 0x40) == conflict);
    assert(deck_va_retry(conflict, &first, &ptr, &size, base, size, flags|0x100000, 0x40) == conflict);
    assert(deck_va_retry(-123, &first, &ptr, &size, base, size, flags, 0x40) == -123);
    assert(deck_va_retry(0, &first, &ptr, &size, base, size, flags, 0x40) == 0);
    wow = 1;
    assert(deck_va_retry(conflict, &first, &ptr, &size, base, size, flags, 0x40) == conflict);
    wow = 0;
    assert(!deck_va_space.live);
    assert(!deck_va_retry(conflict, &first, &ptr, &size, base, size, flags, 0x40));
    assert(ptr == base && size == 4096 && deck_va_space.live == 1);
    assert(deck_va_retry(conflict, &first, &ptr, &size, base, size, flags, 0x40) == conflict);
    assert(!deck_va_query(base, Other, &basic, sizeof(basic), &actual, &status));
    assert(deck_va_query(base, MemoryBasicInformation, &basic, 0, NULL, &status));
    assert(status == STATUS_INFO_LENGTH_MISMATCH);
    assert(deck_va_query((void *)(HIGH+9), MemoryBasicInformation, &basic, sizeof(basic), &actual, &status));
    assert(!status && actual == sizeof(basic) && basic.Protect == 0x40 && basic.AllocationProtect == 0x40);
    assert(basic.Type == MEM_PRIVATE && basic.State == MEM_COMMIT && basic.RegionSize == 4096);
    assert(basic.BaseAddress == ptr && basic.AllocationBase == ptr);
    assert(deck_va_query(base, MemoryRegionInformation, &region, sizeof(region), &actual, &status));
    assert(!status && region.AllocationBase == base && region.RegionSize == 4096 && region.CommitSize == 4096);
    assert(deck_va_copy(base, &value, sizeof(value), &actual, 1, &code) && !code);
    assert(deck_va_copy(base, &received, sizeof(value), &actual, 0, &code) && !code);
    assert(received == value && actual == sizeof(value));
    assert(deck_va_protect(&first, HIGH, 4096, PAGE_READONLY, &previous) == DECK_VA_OK);
    assert(previous == 0x40);
    assert(deck_va_copy(base, &received, 4, &actual, 1, &code) && code == (unsigned)STATUS_PARTIAL_COPY);
    assert(!actual);
    assert(deck_va_copy((void *)(HIGH+4095), &value, 2, &actual, 0, &code) && !actual);
    assert(deck_va_free(&first, HIGH, 0, 1) == DECK_VA_OK);
    assert(!deck_va_query(base, MemoryBasicInformation, &basic, sizeof(basic), &actual, &status));
    puts("Wine high VA request, query, process, protection and transfer checks passed.");
    return 0;
}
