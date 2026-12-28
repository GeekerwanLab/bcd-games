// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int64_t LONG64;
typedef uint64_t UINT64, obj_handle_t;
#define MB (1ull << 20)
#define WMTResourceStorageModePrivate 2
#define InterlockedExchangeAdd64(p, n) (*(p) += (n))
#define EnterCriticalSection(p) do { assert(!*(p)); *(p) = 1; } while (0)
#define LeaveCriticalSection(p) do { assert(*(p)); *(p) = 0; } while (0)
#define d3d12_log(...) ((void)0)

struct mad_hblk { UINT64 off, size; };
struct mad_texheap { obj_handle_t heap; UINT64 size; struct mad_hblk *fl; unsigned nfl, fl_cap; };
struct mad_hret { unsigned heap; UINT64 off, size, serial; };
struct mad_mhret { obj_handle_t heap; UINT64 serial; void *mem; obj_handle_t obj; };
struct mad_device {
    unsigned ntheaps, theaps_cap, nhret, hret_cap, hp_blocks, nmhret, mhret_cap;
    struct mad_texheap *theaps;
    struct mad_hret *hret;
    struct mad_mhret *mhret;
    LONG64 hp_live_bytes, hp_total_bytes;
    obj_handle_t mtl_device;
    UINT64 gpu_serial;
    int heap_lock;
};
struct mad_resource { unsigned hp_heap; UINT64 hp_off, hp_size; };
static int tier, failed, fail_heap, config_reads;
static unsigned live, discarded;
static long long choice;
static UINT64 completed, next_handle, quantum;
static long long mad_cfg_int_pe(const char *name, long long fallback) {
    assert(strcmp(name, "d3d12-texture-heap-mb") == 0 && fallback == 64);
    config_reads++;
    return choice;
}
static int mad_deep_pressure_now(void) { return tier; }
static UINT64 mad_gpu_completed(struct mad_device *d) {
    assert(d->heap_lock && completed <= d->gpu_serial);
    return completed;
}
static void mad_resident(struct mad_device *d, obj_handle_t h) {
    assert(d->heap_lock && h);
    live++;
}
static void NSObject_release(obj_handle_t h) { assert(h); discarded++; }
static obj_handle_t MTLDevice_newPlacementHeap(obj_handle_t device, UINT64 size, int mode) {
    assert(device == 7 && size == quantum && mode == WMTResourceStorageModePrivate);
    return fail_heap ? 0 : ++next_handle;
}
static void *test_realloc(void *old, size_t size) {
    if (failed && !--failed) return NULL;
    int fresh = !old;
    void *p = realloc(old, size);
    // New table slots must not rely on zero-filled storage.
    if (fresh && p) memset(p, 0xa5, size);
    return p;
}
#define realloc test_realloc
#include "texture_heap.h"
#undef realloc

static int alloc(struct mad_device *d, struct mad_resource *r, UINT64 bytes, UINT64 align) {
    UINT64 offset = UINT64_MAX;
    obj_handle_t handle = 0;
    int slot = mad_hp_alloc(d, bytes, align, &offset, &handle);
    assert(!d->heap_lock);
    if (slot < 0) {
        assert(!handle && offset == UINT64_MAX);
        return 0;
    }
    assert((unsigned)slot < d->ntheaps && handle && handle == d->theaps[slot].heap);
    assert(offset + bytes <= d->theaps[slot].size && (!align || !(offset % align)));
    *r = (struct mad_resource){(unsigned)slot, offset, bytes};
    return 1;
}
static void verify(struct mad_device *d) {
    UINT64 free_bytes = 0, total = 0;
    for (unsigned i = 0; i < d->ntheaps; ++i) {
        struct mad_texheap *h = &d->theaps[i];
        if (!h->heap) { assert(!h->nfl && !h->size); continue; }
        total += h->size;
        assert(h->size == quantum && h->nfl <= h->fl_cap);
        for (unsigned j = 0; j < h->nfl; ++j) {
            struct mad_hblk b = h->fl[j];
            assert(b.size && b.off + b.size <= h->size);
            if (j) assert(h->fl[j-1].off + h->fl[j-1].size < b.off);
            free_bytes += b.size;
        }
    }
    assert(total == (UINT64)d->hp_total_bytes && free_bytes + d->hp_live_bytes == total);
    assert(live == total / quantum + d->nmhret);
    assert(d->nhret <= d->hp_blocks && d->hp_blocks <= d->hret_cap);
}
static void reclaim(struct mad_device *d) {
    EnterCriticalSection(&d->heap_lock);
    mad_hp_reclaim_locked(d, 0);
    LeaveCriticalSection(&d->heap_lock);
    verify(d);
}

static void pressure_and_oom(void) {
    struct mad_device d = {.mtl_device=7, .gpu_serial=5};
    struct mad_resource t[128];
    live = 0;
    completed = d.gpu_serial;
    tier = 2;
    for (unsigned i = 0; i < 32; ++i) {
        assert(alloc(&d, &t[0], 65536, 16384));
        mad_hp_release(&d, &t[0]);
    }
    // A burst at one serial needs a single heap. A maintenance sweep can still retire it.
    assert(live == 1 && !d.nmhret && d.hp_blocks == 1);
    reclaim(&d);
    assert(d.nmhret == 1 && !d.hp_blocks && !d.hp_total_bytes);

    tier = 1;
    for (unsigned i = 0; i < 64; ++i) assert(alloc(&d, &t[i], 1024, 512));
    failed = 1;
    assert(!alloc(&d, &t[64], 1024, 512));  // cannot preallocate the next retirement slot
    assert(!failed && d.hp_blocks == 64 && d.hret_cap == 64);
    for (unsigned i = 64; i < 128; ++i) assert(alloc(&d, &t[i], 1024, 512));
    failed = 1;
    for (unsigned i = 0; i < 126; i += 2) mad_hp_release(&d, &t[i]);
    assert(failed == 1);  // no allocation during release
    reclaim(&d);
    assert(d.theaps[0].nfl == 64 && d.theaps[0].fl_cap == 64 && failed == 1);
    mad_hp_release(&d, &t[126]);
    reclaim(&d);  // insertion of the 65th disjoint free span fails
    assert(!failed && d.nhret == 1 && d.hp_blocks == 65 && d.hp_live_bytes == 65 * 1024);
    reclaim(&d);
    assert(!d.nhret && d.hp_blocks == 64 && d.theaps[0].nfl == 65);
    for (unsigned i = 1; i < 128; i += 2) mad_hp_release(&d, &t[i]);
    tier = 2;
    reclaim(&d);
    assert(!d.nhret && !d.hp_blocks && !d.hp_total_bytes && !d.hp_live_bytes);
    for (unsigned i = 0; i < d.ntheaps; ++i) free(d.theaps[i].fl);
    free(d.theaps); free(d.hret); free(d.mhret);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    choice = !strcmp(argv[1], "unset") ? 64 : strtoll(argv[1], NULL, 10);
    quantum = (choice == 8 || choice == 16 || choice == 32 ? (UINT64)choice : 64) * MB;
    struct mad_device d = {.mtl_device=7, .gpu_serial=5};
    struct mad_resource a, b, c;
    assert(mad_hp_heap_bytes() == quantum && config_reads == 1);

    failed = 1;  // retirement capacity unavailable
    assert(!alloc(&d, &a, 128, 16));
    assert(!d.hret && !d.ntheaps && !next_handle);
    failed = 2;  // no slot array
    assert(!alloc(&d, &a, 128, 16));
    assert(!d.ntheaps && !next_handle);
    failed = 2;  // heap acquired, tail metadata unavailable
    assert(!alloc(&d, &a, 128, 16));
    assert(!d.ntheaps && discarded == 1 && !live);
    fail_heap = 1;
    assert(!alloc(&d, &a, 128, 16));
    assert(!d.ntheaps && discarded == 1);
    fail_heap = 0;
    assert(alloc(&d, &a, 256, 0));
    struct mad_texheap *h = &d.theaps[0];
    assert(!a.hp_heap && !a.hp_off && h->nfl == 1 && h->fl[0].off == 256);
    h->fl_cap = 1;
    failed = 1;
    fail_heap = 1;
    assert(!alloc(&d, &b, 256, 4096));
    assert(h->nfl == 1 && h->fl[0].off == 256 && h->fl[0].size == quantum - 256);
    fail_heap = 0;
    assert(alloc(&d, &b, 256, 4096));
    assert(!b.hp_heap && b.hp_off == 4096 && h->nfl == 2);
    mad_hp_release(&d, &a);
    mad_hp_release(&d, &b);
    completed = 4;
    reclaim(&d);
    assert(d.nhret == 2 && d.hp_live_bytes == 512);
    completed = 5;
    reclaim(&d);
    assert(!d.nhret && !d.hp_live_bytes && h->nfl == 1 && h->fl[0].size == quantum);
    tier = 2;
    failed = 1;   // cannot enqueue retirement yet
    reclaim(&d);
    assert(h->heap && !d.nmhret);
    obj_handle_t first = h->heap;
    struct mad_hblk *old = h->fl;
    reclaim(&d);
    assert(!h->heap && d.nmhret == 1 && d.mhret[0].heap == first && d.mhret[0].serial == 5);
    assert(alloc(&d, &c, 2*MB, 65536));
    assert(!c.hp_heap && h->fl == old && h->heap != first);
    mad_hp_release(&d, &c);
    reclaim(&d);
    assert(!d.hp_live_bytes && !d.hp_total_bytes);

    // Cross the initial 64-slot capacity while every block is still in flight.
    tier = 1;
    d.gpu_serial++;
    unsigned count = (unsigned)(65 * (quantum / (2*MB)));
    for (unsigned i = 0; i < count; ++i) {
        assert(alloc(&d, &c, 2*MB, 65536));
        assert(c.hp_heap == i / (quantum / (2*MB)) && c.hp_off == (i*2*MB) % quantum);
        mad_hp_release(&d, &c);
    }
    verify(&d);
    assert(d.ntheaps == 65 && d.nhret == count && (UINT64)d.hp_live_bytes == 65 * quantum);
    completed = d.gpu_serial;
    reclaim(&d);
    assert(!d.nhret && (UINT64)d.hp_total_bytes == quantum);
    tier = 3;
    reclaim(&d);
    assert(!d.hp_live_bytes && !d.hp_total_bytes && d.nmhret == 67);
    assert(config_reads == 1);
    for (unsigned i = 0; i < d.ntheaps; ++i) free(d.theaps[i].fl);
    free(d.theaps); free(d.hret); free(d.mhret);
    pressure_and_oom();
    return 0;
}
