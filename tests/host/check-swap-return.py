#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""打孔失败的区间不能再次分配。 Check file offsets after mixed successful and failed returns."""
import os
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[2] / 'build/ntdll-unix/virtual_ios.c').read_text()


def function(name):
    first = source.index('static ' + name + '(')
    return source[first:source.index('\n}', first) + 2] + '\n'


flag = next(line for line in source.splitlines() if line.startswith('#define IOS_POOL_FLAG '))
code = r'''
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/types.h>

enum { PAGE = 16384, N = 8, F_PUNCHHOLE = 12 };
static int ios_swap_fd = 13, ios_swap_v2;
static uint64_t ios_swap_bump, ios_swap_logical = PAGE * N;
static unsigned ios_swap_nfree;
static struct { uint64_t off, len; } ios_swap_free[8192];
static unsigned long long ios_swap_free_drop, ios_swap_bump_back, ios_swap_merges;
struct fpunchhole { off_t fp_offset, fp_length; };

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d: %s\n", __LINE__, #x); return 2; } } while (0)
static unsigned failed, file_calls, pool_calls;
static void ios_pool_give(uint64_t off, size_t len) {
    if (off == 2 * PAGE && len == PAGE) ++pool_calls;
}
static int punch(int fd, int op, const struct fpunchhole *p) {
    CHECK(fd == ios_swap_fd && op == F_PUNCHHOLE && p->fp_length == PAGE);
    CHECK(p->fp_offset >= 0 && p->fp_offset < N * PAGE && p->fp_offset % PAGE == 0);
    ++file_calls;
    if (!(failed & (1u << (p->fp_offset / PAGE)))) return 0;
    errno = EIO;
    return -1;
}
#define fcntl punch
#define dprintf(...) ((void)0)
''' + flag + '\n' + function('uint64_t ios_swap_take') + function('void ios_swap_free_add') + function('void ios_swap_give') + r'''

/* Compare every mix of successful and failed releases with an independent bit map.
 * Releasing in a non-monotonic order exercises merging and bump rollback. */
static int check_layout(void) {
    unsigned available = 0, drops = 0;
    file_calls = pool_calls = ios_swap_nfree = 0;
    ios_swap_bump = ios_swap_free_drop = ios_swap_bump_back = ios_swap_merges = 0;
    for (unsigned i = 0; i < N; ++i) CHECK(ios_swap_take(PAGE) == i * PAGE);
    CHECK(ios_swap_take(PAGE) == UINT64_MAX);
    ios_swap_give(IOS_POOL_FLAG | (2 * PAGE), PAGE);
    CHECK(!file_calls && pool_calls == 1 && !ios_swap_nfree && ios_swap_bump == N * PAGE);
    for (unsigned i = 0; i < N; ++i) {
        unsigned n = (i * 5 + 3) % N;
        ios_swap_give(n * PAGE, PAGE);
        if (failed & (1u << n)) ++drops;
        else available |= 1u << n;
        CHECK(ios_swap_free_drop == drops);
    }
    CHECK(file_calls == N && pool_calls == 1);
    /* No successful join or bump rollback may span an unpunched page. */
    for (unsigned run = N; run; --run) {
        uint64_t off;
        while ((off = ios_swap_take(run * PAGE)) != UINT64_MAX) {
            CHECK(off % PAGE == 0 && off <= (N - run) * PAGE);
            unsigned bits = ((1u << run) - 1) << (off / PAGE);
            CHECK((available & bits) == bits);
            available &= ~bits;
        }
    }
    CHECK(!available && ios_swap_take(PAGE) == UINT64_MAX);
    return 0;
}

int main(void) {
    for (ios_swap_v2 = 0; ios_swap_v2 <= 1; ++ios_swap_v2)
        for (failed = 0; failed < (1u << N); ++failed)
            CHECK(!check_layout());
    puts("PASS: 512 file return patterns, classic and merged lists, helper dispatch");
    return 0;
}
'''
with tempfile.TemporaryDirectory() as folder:
    exe = Path(folder) / 'return'
    subprocess.run([os.environ.get('CC', 'cc'), '-std=c11', '-O1', '-Wall', '-Wextra', '-Werror',
                    '-fsanitize=address,undefined', '-fno-sanitize-recover=all', '-x', 'c', '-', '-o', exe],
                   input=code, text=True, check=True)
    subprocess.run([exe], check=True)
