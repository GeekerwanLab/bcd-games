/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission: Madeira Converter Exception v1, see LICENSE-EXCEPTION.md.
 * Host checks for the runtime's private x64 high-page registry. */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PAGE_NOACCESS          0x01
#define PAGE_READONLY          0x02
#define PAGE_READWRITE         0x04
#define PAGE_EXECUTE_READ      0x20
#define PAGE_EXECUTE_READWRITE 0x40
#define DECK_VA_IMPLEMENTATION
#include "DeckHighVA.h"

#define LIMIT UINT64_C(0x8000000000)
#define HIGH  UINT64_C(0x700100000000)
static int first, second;

static enum deck_va_result reserve(void *who, uintptr_t addr, unsigned prot)
{
    return deck_va_allocate(who, addr, 4096, LIMIT, 0, 1, 1, prot);
}

static void check_ranges(void)
{
    static const uintptr_t invalid[] = {
        0, 0x10000, LIMIT - 0x10000, HIGH + 1, HIGH + 4096, DECK_VA_TOP,
        UINT64_C(0x800000000000), UINT64_MAX - 4095, UINT64_MAX
    };
    for (unsigned i = 0; i < sizeof(invalid)/sizeof(invalid[0]); ++i)
        assert(reserve(&first, invalid[i], PAGE_READWRITE) == DECK_VA_MISS);
    assert(!deck_va_candidate(HIGH, 1, LIMIT, 1, 1));
    assert(!deck_va_candidate(HIGH, 1, HIGH+1, 0, 1));
    assert(!deck_va_candidate(HIGH, 1, 0, 0, 1));
    assert(!deck_va_candidate(HIGH, 0, LIMIT, 0, 1));
    assert(!deck_va_candidate(HIGH, 4097, LIMIT, 0, 1));
    assert(!deck_va_candidate(HIGH, SIZE_MAX, LIMIT, 0, 1));
    assert(deck_va_candidate(DECK_VA_TOP - 65536, 4096, LIMIT, 0, 1));
    assert(deck_va_candidate(LIMIT, 1, LIMIT, 0, 1));
    assert(reserve(NULL, HIGH, PAGE_READWRITE) == DECK_VA_MISS);
    assert(reserve(&first, HIGH, PAGE_READWRITE | 0x100) == DECK_VA_MISS);
    assert(!deck_va_space.live);
}

static void check_owner_and_protection(void)
{
    struct deck_va_ref a, b;
    unsigned prev = 0;
    assert(reserve(&first, HIGH, PAGE_EXECUTE_READWRITE) == DECK_VA_OK);
    assert(reserve(&first, HIGH, PAGE_EXECUTE_READWRITE) == DECK_VA_CONFLICT);
    assert(deck_va_pin(&second, HIGH, 1, DECK_VA_LOAD, &a) == DECK_VA_MISS);
    assert(deck_va_pin(NULL, HIGH, 1, DECK_VA_LOAD, &a) == DECK_VA_MISS);
    assert(deck_va_free(&second, HIGH, 0, 1) == DECK_VA_MISS);
    assert(deck_va_pin(&first, HIGH+4095, 2, DECK_VA_LOAD, &a) == DECK_VA_BOUNDS);
    assert(deck_va_pin(&first, HIGH+1, SIZE_MAX, DECK_VA_LOAD, &a) == DECK_VA_BOUNDS);
    assert(deck_va_pin(&first, HIGH+4096, 1, DECK_VA_LOAD, &a) == DECK_VA_MISS);
    assert(deck_va_pin(&first, HIGH, 4096, DECK_VA_STORE, &a) == DECK_VA_OK);
    assert(a.slot->base == HIGH && a.slot->initial == PAGE_EXECUTE_READWRITE);
    memset(a.data, 0x58, 4096);
    deck_va_unpin(&a);
    assert(reserve(&second, HIGH, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_pin(&second, HIGH, 1, DECK_VA_STORE, &b) == DECK_VA_OK);
    assert(*b.data == 0);
    *b.data = 0xaa;
    deck_va_unpin(&b);
    assert(deck_va_protect(&first, HIGH+4094, 4, PAGE_READONLY, &prev) == DECK_VA_BOUNDS);
    assert(deck_va_protect(&first, HIGH, 4096, 0, &prev) == DECK_VA_DENIED);
    assert(deck_va_protect(&first, HIGH+1, 2, PAGE_EXECUTE_READ, &prev) == DECK_VA_OK);
    assert(prev == PAGE_EXECUTE_READWRITE);
    assert(deck_va_pin(&first, HIGH, 1, DECK_VA_STORE, &a) == DECK_VA_DENIED);
    assert(deck_va_pin(&first, HIGH+4095, 1, DECK_VA_LOAD, &a) == DECK_VA_OK);
    assert(*a.data == 0x58 && a.protect == PAGE_EXECUTE_READ);
    deck_va_unpin(&a);
    assert(deck_va_protect(&first, HIGH, 4096, PAGE_NOACCESS, &prev) == DECK_VA_OK);
    assert(deck_va_pin(&first, HIGH, 1, DECK_VA_LOAD, &a) == DECK_VA_DENIED);
    assert(deck_va_pin(&first, HIGH, 1, DECK_VA_DESCRIBE, &a) == DECK_VA_OK);
    assert(a.protect == PAGE_NOACCESS);
    deck_va_unpin(&a);
    assert(deck_va_free(&first, HIGH+2, 0, 1) == DECK_VA_BOUNDS);
    assert(deck_va_free(&first, HIGH, 4096, 1) == DECK_VA_BOUNDS);
    assert(deck_va_free(&first, HIGH, 4097, 1) == DECK_VA_BOUNDS);
    assert(deck_va_free(&first, HIGH, 0, 1) == DECK_VA_OK);
    assert(deck_va_pin(&second, HIGH, 1, DECK_VA_LOAD, &b) == DECK_VA_OK && *b.data == 0xaa);
    deck_va_unpin(&b);
    deck_va_drop_owner(&second);
    assert(!deck_va_space.live);
}

static void check_commit_and_reuse(void)
{
    struct deck_va_ref a, b;
    unsigned prev;
    assert(deck_va_allocate(&first, HIGH, 4096, LIMIT, 0, 1, 0, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_protect(&first, HIGH, 4096, PAGE_READONLY, &prev) == DECK_VA_UNCOMMITTED);
    assert(deck_va_pin(&first, HIGH, 1, DECK_VA_LOAD, &a) == DECK_VA_DENIED);
    assert(deck_va_allocate(&first, HIGH+1, 7, LIMIT, 0, 0, 1, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_pin(&first, HIGH+5, 1, DECK_VA_STORE, &a) == DECK_VA_OK);
    *a.data = 89;
    assert(deck_va_allocate(&first, HIGH, 4096, LIMIT, 0, 0, 1, PAGE_READONLY) == DECK_VA_OK);
    assert(*a.data == 89);
    assert(deck_va_free(&first, HIGH, 4096, 0) == DECK_VA_OK);
    assert(deck_va_allocate(&first, HIGH, 4096, LIMIT, 0, 0, 1, PAGE_READWRITE) == DECK_VA_BUSY);
    deck_va_unpin(&a);
    assert(deck_va_allocate(&first, HIGH, 4096, LIMIT, 0, 0, 1, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_pin(&first, HIGH+5, 1, DECK_VA_LOAD, &a) == DECK_VA_OK && !*a.data);
    deck_va_drop_owner(&first);
    assert(reserve(&first, HIGH, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_pin(&first, HIGH+5, 1, DECK_VA_LOAD, &b) == DECK_VA_OK && b.data != a.data);
    deck_va_unpin(&b);
    deck_va_unpin(&a);
    deck_va_drop_owner(&first);
    for (unsigned i=0; i<DECK_VA_SLOTS; ++i)
        assert(reserve(&first, HIGH + 65536u*i, PAGE_READWRITE) == DECK_VA_OK);
    assert(reserve(&second, HIGH, PAGE_READONLY) == DECK_VA_FULL);
    deck_va_drop_owner(&first);
    assert(!deck_va_space.live);
}

static unsigned finished;
static void *reader(void *unused)
{
    (void)unused;
    do
    {
        struct deck_va_ref ref;
        if (deck_va_pin(&first, HIGH, 1, DECK_VA_LOAD, &ref) == DECK_VA_OK)
        {
            assert(*ref.data == 0 && ref.slot->owner == &first && ref.slot->base == HIGH);
            deck_va_unpin(&ref);
        }
    } while (!__atomic_load_n(&finished, __ATOMIC_ACQUIRE));
    return NULL;
}

static void check_race(void)
{
    pthread_t threads[4];
    for (unsigned i=0; i<4; ++i) assert(!pthread_create(&threads[i], NULL, reader, NULL));
    for (int j=0; j<10000; ++j)
    {
        assert(reserve(&first, HIGH, PAGE_READONLY) == DECK_VA_OK);
        assert(deck_va_free(&first, HIGH, 0, 1) == DECK_VA_OK);
        assert(reserve(&second, HIGH, PAGE_READWRITE) == DECK_VA_OK);
        struct deck_va_ref ref;
        assert(deck_va_pin(&second, HIGH, 1, DECK_VA_STORE, &ref) == DECK_VA_OK);
        *ref.data = 0xcd;
        deck_va_unpin(&ref);
        assert(deck_va_free(&second, HIGH, 0, 1) == DECK_VA_OK);
    }
    __atomic_store_n(&finished, 1, __ATOMIC_RELEASE);
    for (unsigned i=0; i<4; ++i) assert(!pthread_join(threads[i], NULL));
    assert(!deck_va_space.live);
    for (unsigned i=0; i<DECK_VA_SLOTS; ++i) assert(!deck_va_space.slots[i].life);
}

int main(void)
{
    check_ranges();
    check_owner_and_protection();
    check_commit_and_reuse();
    check_race();
    puts("High VA bounds, isolation, protections, reuse and concurrent reclamation passed.");
    return 0;
}
