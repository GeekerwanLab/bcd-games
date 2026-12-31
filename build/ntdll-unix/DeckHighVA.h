/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (c) 2026 GeekerwanLab
 * Sparse private x64 pages beyond the host VA limit. Windows pointers stay in
 * the guest namespace. The host stores bytes only, never native executable code.
 * Include in the two rebuilt ntdll units. No locks or allocation in a fault.
 */
#ifndef GLADIOS_DECK_HIGH_VA_H
#define GLADIOS_DECK_HIGH_VA_H

#include <pthread.h>
#include <stdint.h>
#include <string.h>

#define DECK_VA_PAGE 4096u
#define DECK_VA_SLOTS 32u
#define DECK_VA_TOP UINT64_C(0x7fffffff0000)
#define DECK_VA_LIVE (1u << 31)

enum deck_va_access { DECK_VA_DESCRIBE, DECK_VA_LOAD, DECK_VA_STORE };
enum deck_va_result {
    DECK_VA_OK, DECK_VA_MISS, DECK_VA_CONFLICT, DECK_VA_FULL,
    DECK_VA_BOUNDS, DECK_VA_UNCOMMITTED, DECK_VA_DENIED, DECK_VA_BUSY
};

/* A slot has one publisher, plus a bounded set of references. Closing clears
 * LIVE. Reuse is possible only when the final outstanding reference is gone.
 * Keys are immutable from publication to the end of the last reference. */
struct deck_va_slot {
    unsigned life;
    unsigned protect;  /* zero is reserved, PAGE_NOACCESS is committed */
    unsigned initial;
    uintptr_t base;
    void *owner;
};

struct deck_va_ref {
    struct deck_va_slot *slot;
    unsigned char *data;
    unsigned protect;
};

struct deck_va_space {
    unsigned live;
    struct deck_va_slot slots[DECK_VA_SLOTS];
    unsigned char bytes[DECK_VA_SLOTS][DECK_VA_PAGE] __attribute__((aligned(DECK_VA_PAGE)));
};

extern struct deck_va_space deck_va_space;
_Static_assert(__atomic_always_lock_free(sizeof(unsigned), 0), "signal path needs lock-free words");

static inline int deck_va_maybe(uintptr_t addr)
{
    return addr >= UINT64_C(0x100000000) && addr < DECK_VA_TOP &&
           __atomic_load_n(&deck_va_space.live, __ATOMIC_ACQUIRE);
}

static inline int deck_va_fits(uintptr_t addr, size_t len)
{
    return len && len <= DECK_VA_PAGE - (addr & (DECK_VA_PAGE - 1u));
}

static inline int deck_va_valid_protection(unsigned p)
{
    return p == PAGE_NOACCESS || p == PAGE_READONLY || p == PAGE_READWRITE ||
           p == PAGE_EXECUTE_READ || p == PAGE_EXECUTE_READWRITE;
}

static inline int deck_va_access_ok(unsigned p, enum deck_va_access op)
{
    if (op == DECK_VA_DESCRIBE) return 1;
    if (p == PAGE_READWRITE || p == PAGE_EXECUTE_READWRITE) return 1;
    return op == DECK_VA_LOAD && (p == PAGE_READONLY || p == PAGE_EXECUTE_READ);
}

static inline void deck_va_unpin(struct deck_va_ref *ref)
{
    __atomic_fetch_sub(&ref->slot->life, 1, __ATOMIC_RELEASE);
    ref->slot = NULL;
    ref->data = NULL;
}

static inline enum deck_va_result deck_va_pin(void *owner, uintptr_t addr, size_t len,
                                             enum deck_va_access op, struct deck_va_ref *out)
{
    unsigned i;
    if (!owner || !deck_va_maybe(addr)) return DECK_VA_MISS;
    for (i = 0; i < DECK_VA_SLOTS; ++i)
    {
        struct deck_va_slot *slot = &deck_va_space.slots[i];
        unsigned state = __atomic_load_n(&slot->life, __ATOMIC_RELAXED);
        while (state & DECK_VA_LIVE)
        {
            struct deck_va_ref ref;
            if (state == UINT32_MAX) return DECK_VA_BUSY;
            if (!__atomic_compare_exchange_n(&slot->life, &state, state + 1, 0,
                                             __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) continue;
            ref.slot = slot;
            if (slot->owner != owner || addr - slot->base >= DECK_VA_PAGE)
            {
                deck_va_unpin(&ref);
                break;
            }
            if (!deck_va_fits(addr, len))
            {
                deck_va_unpin(&ref);
                return DECK_VA_BOUNDS;
            }
            ref.protect = __atomic_load_n(&slot->protect, __ATOMIC_ACQUIRE);
            if (!deck_va_access_ok(ref.protect, op))
            {
                deck_va_unpin(&ref);
                return DECK_VA_DENIED;
            }
            ref.data = &deck_va_space.bytes[i][addr - slot->base];
            *out = ref;
            return DECK_VA_OK;
        }
    }
    return DECK_VA_MISS;
}

#ifdef DECK_VA_IMPLEMENTATION
struct deck_va_space deck_va_space;
static pthread_mutex_t deck_va_writer = PTHREAD_MUTEX_INITIALIZER;

static int deck_va_candidate(uintptr_t addr, size_t len, uintptr_t ceiling, int wow, int reserve)
{
    /* Only single-page x64 requests. Never claim a low, partially overlapping,
     * tagged, non-canonical or unaligned fixed reservation. */
    return !wow && ceiling >= UINT64_C(0x100000000) && ceiling < DECK_VA_TOP &&
           addr >= ceiling && addr < DECK_VA_TOP && deck_va_fits(addr, len) &&
           (!reserve || !(addr & 0xffffu));
}

static struct deck_va_slot *deck_va_find_locked(void *owner, uintptr_t addr)
{
    unsigned i;
    for (i = 0; i < DECK_VA_SLOTS; ++i)
    {
        struct deck_va_slot *slot = &deck_va_space.slots[i];
        if ((__atomic_load_n(&slot->life, __ATOMIC_ACQUIRE) & DECK_VA_LIVE) &&
            slot->owner == owner && addr - slot->base < DECK_VA_PAGE) return slot;
    }
    return NULL;
}

static void deck_va_retire_locked(struct deck_va_slot *slot)
{
    __atomic_fetch_and(&slot->life, ~DECK_VA_LIVE, __ATOMIC_ACQ_REL);
    __atomic_fetch_sub(&deck_va_space.live, 1, __ATOMIC_RELEASE);
}

static enum deck_va_result deck_va_allocate(void *owner, uintptr_t addr, size_t len,
                                            uintptr_t limit, int wow, int reserve,
                                            int commit, unsigned protect)
{
    struct deck_va_slot *slot;
    enum deck_va_result result = DECK_VA_MISS;
    unsigned i;
    if (!owner || (!reserve && !commit) || !deck_va_valid_protection(protect) ||
        !deck_va_candidate(addr, len, limit, wow, reserve)) return result;
    pthread_mutex_lock(&deck_va_writer);
    slot = deck_va_find_locked(owner, addr);
    if (slot && reserve) result = DECK_VA_CONFLICT;
    else if (slot)
    {
        /* Commit on a committed page preserves its bytes and access rights.
         * A decommit followed by a commit must never expose stale bytes. */
        if (__atomic_load_n(&slot->protect, __ATOMIC_ACQUIRE)) result = DECK_VA_OK;
        else if (__atomic_load_n(&slot->life, __ATOMIC_ACQUIRE) != DECK_VA_LIVE)
            result = DECK_VA_BUSY;
        else
        {
            memset(deck_va_space.bytes[slot - deck_va_space.slots], 0, DECK_VA_PAGE);
            __atomic_store_n(&slot->protect, protect, __ATOMIC_RELEASE);
            result = DECK_VA_OK;
        }
    }
    else if (reserve)
    {
        result = DECK_VA_FULL;
        for (i = 0; i < DECK_VA_SLOTS; ++i)
        {
            slot = &deck_va_space.slots[i];
            if (__atomic_load_n(&slot->life, __ATOMIC_ACQUIRE)) continue;
            memset(deck_va_space.bytes[i], 0, DECK_VA_PAGE);
            slot->owner = owner;
            slot->base = addr;
            slot->initial = protect;
            __atomic_store_n(&slot->protect, commit ? protect : 0, __ATOMIC_RELAXED);
            __atomic_store_n(&slot->life, DECK_VA_LIVE, __ATOMIC_RELEASE);
            __atomic_fetch_add(&deck_va_space.live, 1, __ATOMIC_RELEASE);
            result = DECK_VA_OK;
            break;
        }
    }
    pthread_mutex_unlock(&deck_va_writer);
    return result;
}

static enum deck_va_result deck_va_protect(void *owner, uintptr_t addr, size_t len,
                                          unsigned protect, unsigned *previous)
{
    struct deck_va_slot *slot;
    enum deck_va_result result = DECK_VA_MISS;
    if (!owner || !deck_va_maybe(addr)) return result;
    pthread_mutex_lock(&deck_va_writer);
    slot = deck_va_find_locked(owner, addr);
    if (slot)
    {
        if (!deck_va_fits(addr, len)) result = DECK_VA_BOUNDS;
        else if (!deck_va_valid_protection(protect)) result = DECK_VA_DENIED;
        else if (!__atomic_load_n(&slot->protect, __ATOMIC_ACQUIRE)) result = DECK_VA_UNCOMMITTED;
        else
        {
            *previous = __atomic_exchange_n(&slot->protect, protect, __ATOMIC_ACQ_REL);
            result = DECK_VA_OK;
        }
    }
    pthread_mutex_unlock(&deck_va_writer);
    return result;
}

static enum deck_va_result deck_va_free(void *owner, uintptr_t addr, size_t len, int release)
{
    struct deck_va_slot *slot;
    enum deck_va_result result = DECK_VA_MISS;
    if (!owner || !deck_va_maybe(addr)) return result;
    pthread_mutex_lock(&deck_va_writer);
    slot = deck_va_find_locked(owner, addr);
    if (slot)
    {
        if ((!len && addr != slot->base) || (len && !deck_va_fits(addr, len)) ||
            (release && (addr != slot->base || len)))
            result = DECK_VA_BOUNDS;
        else
        {
            if (release) deck_va_retire_locked(slot);
            else __atomic_store_n(&slot->protect, 0, __ATOMIC_RELEASE);
            result = DECK_VA_OK;
        }
    }
    pthread_mutex_unlock(&deck_va_writer);
    return result;
}

static void deck_va_drop_owner(void *owner)
{
    unsigned i;
    if (!owner || !__atomic_load_n(&deck_va_space.live, __ATOMIC_ACQUIRE)) return;
    pthread_mutex_lock(&deck_va_writer);
    for (i = 0; i < DECK_VA_SLOTS; ++i)
    {
        struct deck_va_slot *slot = &deck_va_space.slots[i];
        if ((__atomic_load_n(&slot->life, __ATOMIC_ACQUIRE) & DECK_VA_LIVE) &&
            slot->owner == owner) deck_va_retire_locked(slot);
    }
    pthread_mutex_unlock(&deck_va_writer);
}
#endif
#endif
