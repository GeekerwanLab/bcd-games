#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""检查跨空洞后保留的镜像空间。 Exercise the actual split-pool reservation loop."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
src = (root / 'build/ntdll-unix/virtual_ios.c').read_text()
bridge = (root / 'app/Madeira/WineProcessBridge.m').read_text()
end = bridge.split('static void wine_session_end(void)\n{', 1)[1].split('\n}', 1)[0]
cleanup = 'unsetenv("MADEIRA_POOL_SPLIT_BUDGET");'
assert end.count(cleanup) == 1 and end.index('g_session_end_claim') < end.index(cleanup)


def function(name):
    first = src.index('static ' + name + '(')
    return src[first:src.index('\n}', first) + 2] + '\n'


begin = src.index('size_t reserve_offset, tail_added, tail_skipped = 0;')
assert src.index('ios_pool_low_take( &ios_jit_low_reserved') < begin
loop = src[src.index('size_t cur, start;', begin):src.index('reserve_offset = start;', begin)]
assert loop.index('ios_pool_split_over_budget(') < loop.index('__sync_bool_compare_and_swap(')
helpers = ''.join(function(n) for n in (
    'size_t ios_pool_hole_tail_start', 'size_t ios_pool_hole_between', 'size_t ios_pool_code_cap',
    'size_t ios_pool_holes_tail_start', 'size_t ios_pool_holes_between', 'int ios_pool_split_over_budget'))

code = r'''
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define MB ((size_t)1048576)
#define STATUS_NO_MEMORY 1
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d: %s\n", __LINE__, #x); return 2; } } while (0)

static size_t ios_jit_tail_reserved, raced_tail;
static unsigned attempts, reports;
static const char *setting;
static const char *read_option(const char *name) {
    return !strcmp(name, "MADEIRA_POOL_SPLIT_BUDGET") ? setting : NULL;
}
static int publish(size_t *where, size_t old, size_t next) {
    ++attempts;
    if (raced_tail) { *where = raced_tail; raced_tail = 0; }
    if (*where != old) return 0;
    *where = next;
    return 1;
}

#define getenv read_option
#define dprintf(...) ((void)++reports)
''' + helpers + r'''
static int reserve(size_t jit_pool_offset, size_t alloc_size, size_t ios_pool_head_reserve,
                   size_t ios_jit_hole_off_eff, size_t ios_jit_hole_end_eff,
                   size_t ios_jit_hole2_off, size_t ios_jit_hole2_end) {
    const size_t ios_jit_pool_size_global = 896 * MB;
    attempts = reports = 0;
    ''' + loop.replace('__sync_bool_compare_and_swap(', 'publish(') + r'''
    return 0;
}

/* Find the first run by scanning down in MiB. Count individual available cells;
 * do not reuse either of the allocator's interval or jump calculations. */
static int layouts(void) {
    unsigned tests = 0, retries = 0;
    for (size_t head = 256; head <= 448; head += 32)
    for (size_t top = 720; top <= 896; top += 8)
    for (size_t lower = 464; lower <= 672; lower += 16)
    for (size_t n = 16; n <= 128; n *= 2) {
        size_t bottom = top - n;
        while ((bottom < 712 && bottom + n > 704) ||
               (bottom < lower + 8 && bottom + n > lower)) --bottom;
        size_t free_mb = 0;
        for (size_t i = head; i < bottom; ++i)
            if ((i < lower || i >= lower + 8) && (i < 704 || i >= 712)) ++free_mb;
        for (size_t goal = 48; goal <= 256; goal += 16) {
            int retry = n > 16 && bottom + n < top && bottom >= head && free_mb < goal;
            ios_jit_tail_reserved = (896 - top) * MB;
            CHECK(reserve(head * MB, n * MB, goal * MB, lower * MB, (lower + 8) * MB,
                          704 * MB, 712 * MB) == retry);
            CHECK(attempts == (unsigned)!retry && reports == (unsigned)retry);
            CHECK(ios_jit_tail_reserved == (896 - (retry ? top : bottom)) * MB);
            ++tests;
            retries += retry;
        }
    }
    CHECK(retries && retries < tests);
    printf("PASS: %u layouts, %u retries\n", tests, retries);
    return 0;
}

int main(void) {
    const size_t h = 0x1efd8000, t = 0x8014000, a = 0x27c18000, b = 0x28290000;
    const char *off[] = { NULL, "0", "", "2", "01", "1 " };
    CHECK(ios_pool_code_cap(896 * MB, h, t, a, b, 128 * MB) == 128 * MB);
    CHECK(ios_pool_code_cap(896 * MB, h, t, a, b, 192 * MB) == 64 * MB);
    for (unsigned i = 0; i < sizeof off / sizeof off[0]; ++i) {
        setting = off[i];
        ios_jit_tail_reserved = t;
        CHECK(!reserve(h, 128 * MB, 128 * MB, a, b, 0, 0));
        CHECK(ios_jit_tail_reserved == 896 * MB - a + 128 * MB && attempts == 1 && !reports);
    }
    setting = "1";
    ios_jit_tail_reserved = t;
    CHECK(reserve(h, 128 * MB, 128 * MB, a, b, 0, 0) == STATUS_NO_MEMORY);
    CHECK(ios_jit_tail_reserved == t && reports == 1 && !attempts);
    CHECK(!reserve(h, 64 * MB, 128 * MB, a, b, 0, 0));
    CHECK(ios_jit_tail_reserved == t + 64 * MB && !reports && attempts == 1);

    /* A concurrent winner changes a non-jumping carve into a jump. */
    ios_jit_tail_reserved = 128 * MB;
    raced_tail = 200 * MB;
    CHECK(reserve(448 * MB, 64 * MB, 128 * MB + 1, 640 * MB, 648 * MB, 0, 0));
    CHECK(ios_jit_tail_reserved == 200 * MB && attempts == 1 && reports == 1);
    CHECK(!reserve(448 * MB, 64 * MB, 128 * MB, 640 * MB, 648 * MB, 0, 0));
    CHECK(ios_jit_tail_reserved == 320 * MB && attempts == 1 && !reports);

    /* Existing collision and tail-limit fallbacks own these cases. */
    CHECK(!ios_pool_split_over_budget(896 * MB, 530 * MB, 200 * MB, 256 * MB, 128 * MB,
                                      0, 0, 0, 0, SIZE_MAX, setting));
    CHECK(!ios_pool_split_over_budget(896 * MB, 0, 600 * MB, 624 * MB, 64 * MB,
                                      0, 0, 0, 0, SIZE_MAX, setting));
    CHECK(!ios_pool_split_over_budget(SIZE_MAX, 0, 0, SIZE_MAX - 1, 32 * MB,
                                      0, 0, 0, 0, SIZE_MAX, setting));
    return layouts();
}
'''
with tempfile.TemporaryDirectory() as folder:
    exe = Path(folder) / 'budget'
    subprocess.run([os.environ.get('CC', 'cc'), '-std=c11', '-O1', '-Wall', '-Wextra', '-Werror',
                    '-fsanitize=address,undefined', '-fno-sanitize-recover=all', '-x', 'c', '-', '-o', exe],
                   input=code, text=True, check=True)
    subprocess.run([exe], check=True)
