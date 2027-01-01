// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission under GPL-3.0 section 7 applies. See LICENSE-EXCEPTION.md.
/* Optional macOS-only microbenchmark. This process owns one alternating
 * protection map. Real Mach region queries and no-replacement requests
 * exercise the lookup, with an empty mock Wine view tree. It measures a
 * successful repeat in a synthetic map. It cannot predict iPad load times,
 * game hit rates, view creation costs or translation overhead. */
#ifdef NDEBUG
#error This test requires assertions.
#endif
#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <sys/mman.h>
#include <time.h>

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
static unsigned host_probes;
static void *occupy_before_map;
static void *anon_mmap_tryfixed(void *address, size_t bytes, int protection, int flags)
{
    mach_vm_address_t a = (uintptr_t)address;
    assert(flags == 0 && protection == (VM_PROT_READ | VM_PROT_WRITE));
    ++host_probes;
    if (occupy_before_map)
    {
        /* A second allocation in our own test process wins just after
         * the last region query. Never allow a replacement mapping. */
        assert(occupy_before_map == address);
        occupy_before_map = NULL;
        mach_vm_address_t other = a;
        assert(mach_vm_map(mach_task_self(), &other, bytes, 0, VM_FLAGS_FIXED, MEMORY_OBJECT_NULL, 0, FALSE,
                           protection, protection, VM_INHERIT_NONE) == KERN_SUCCESS &&
               other == a);
        *(volatile unsigned char *)(uintptr_t)other = 0x67;
    }
    kern_return_t k = mach_vm_map(mach_task_self(), &a, bytes, 0, VM_FLAGS_FIXED, MEMORY_OBJECT_NULL, 0, FALSE,
                                  protection, protection, VM_INHERIT_NONE);
    if (k != KERN_SUCCESS)
    {
        errno = k == KERN_NO_SPACE ? EEXIST : ENOMEM;
        return MAP_FAILED;
    }
    assert(a == (uintptr_t)address);
    return address;
}
#include "hoi4-mach.h"
static uint64_t now_ns(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}
static int by_time(const void *a, const void *b)
{
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}
static void compare(unsigned count, size_t bytes)
{
    const vm_prot_t rw = VM_PROT_READ | VM_PROT_WRITE;
    const mach_port_t task = mach_task_self();
    mach_vm_address_t base = 0;
    mach_vm_size_t prefix = G * count;
    assert(mach_vm_map(task, &base, prefix + bytes + G, G - 1, VM_FLAGS_ANYWHERE, MEMORY_OBJECT_NULL, 0, FALSE,
                       VM_PROT_READ, rw, VM_INHERIT_NONE) == KERN_SUCCESS);
    assert(base && !(base & (G - 1)));
    for (unsigned i = 0; i < count; i += 2)
        assert(mach_vm_protect(task, base + i * G, G, FALSE, VM_PROT_NONE) == KERN_SUCCESS);
    uintptr_t gap = base + prefix;
    void *start = (void *)(uintptr_t)base, *end = (void *)(gap + bytes);
    struct hoi4_recent *s = hoi4_slot(TYPE, DATA, 0, 0, bytes, G - 1, 0);
    assert(s);
    s->floor = 0;
    /* A stale host address in the prefix must be rejected without replacement.
     * Only the tail hole is released. The sentinel after it stays mapped. */
    hoi4_remember(s, start, end, start);
    assert(hoi4_try_recent(s, start, end, bytes, rw, G - 1) == NULL && s->floor == 0);
    assert(mach_vm_protect(task, gap, bytes, FALSE, rw) == KERN_SUCCESS);
    volatile unsigned char *marker = (volatile unsigned char *)gap;
    *marker = 0x2a;
    hoi4_remember(s, start, end, (void *)gap);
    assert(hoi4_try_recent(s, start, end, bytes, rw, G - 1) == NULL);
    assert(!s->floor && *marker == 0x2a);
    assert(mach_vm_deallocate(task, gap, bytes) == KERN_SUCCESS);
    host_probes = 0;
    hoi4_remember(s, start, end, (void *)gap);
    occupy_before_map = (void *)gap;
    assert(!hoi4_try_recent(s, start, end, bytes, rw, G - 1));
    assert(!occupy_before_map && !s->floor && host_probes == 1 && *marker == 0x67);
    assert(mach_vm_deallocate(task, gap, bytes) == KERN_SUCCESS);
    enum
    {
        RUNS = 21
    };
    uint64_t ordinary[RUNS], recent[RUNS];
    unsigned first_count = 0, repeat_count = 0;
    /* Prime one validated slot before alternating the order of each pair. */
    hoi4_remember(s, start, end, (void *)gap);
    for (int i = 0; i < RUNS; ++i)
    {
        for (int j = 0; j < 2; ++j)
        {
            int use = (i + j) & 1;
            host_probes = 0;
            uint64_t began = now_ns();
            void *got = use ? hoi4_try_recent(s, start, end, bytes, rw, G - 1)
                            : try_map_free_area(start, end, G, start, bytes, rw, NULL);
            uint64_t elapsed = now_ns() - began;
            assert((uintptr_t)got == gap && host_probes == (use ? 1 : count + 1));
            if (!use)
            {
                hoi4_remember(s, start, end, got);
                ordinary[i] = elapsed;
                first_count += host_probes;
            }
            else
            {
                recent[i] = elapsed;
                repeat_count += host_probes;
            }
            *(volatile unsigned char *)got = 0x42;
            assert(mach_vm_deallocate(task, gap, bytes) == KERN_SUCCESS);
        }
    }
    qsort(ordinary, RUNS, sizeof(*ordinary), by_time);
    qsort(recent, RUNS, sizeof(*recent), by_time);
    assert(mach_vm_deallocate(task, base, prefix) == KERN_SUCCESS);
    assert(mach_vm_deallocate(task, gap + bytes, G) == KERN_SUCCESS);
    printf("%zu KiB, %u occupied regions, %u pairs, median search %.3f us vs %.3f us, mapping attempts/request "
           "%u vs %u\n",
           bytes / 1024, count, RUNS, ordinary[RUNS / 2] / 1000.0, recent[RUNS / 2] / 1000.0,
           first_count / RUNS, repeat_count / RUNS);
}
int main(void)
{
    compare(1024, 0x210000);
    compare(14932, 0x210000);
    compare(14932, 0x110000);
}
