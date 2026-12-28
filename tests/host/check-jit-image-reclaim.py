#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Compile the process-exit insertion loop and the Wine iOS pool functions it calls."""
import os
from pathlib import Path
import subprocess
import tempfile

src = (Path(__file__).resolve().parents[2] / "build/ntdll-unix/virtual_ios.c").read_text()


def function(signature):
    start = src.index(signature)
    return src[start:src.index("\n}", start) + 2] + "\n"


reclaim = function("void ios_jit_reclaim_process( void *peb )\n{")
loop = reclaim[reclaim.index("for (r = 0; r < nr; r++)"):reclaim.index("if (put) { total +=")]
assert reclaim.index("pthread_mutex_lock( &ios_pool_lock )") < reclaim.index(loop)
assert reclaim.index(loop) < reclaim.index("pthread_mutex_unlock( &ios_pool_lock )")
tables = src[src.index("#define IOS_POOL_FREE_SLOTS "):src.index("static int ios_pool_free_count;")]
code = r'''
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef int (*ios_pool_clean_fn)(size_t, size_t);
static int ios_pool_free_count;
static const char *mode;
static time_t clock_value;
static size_t blocked;
static int ios_pool_range_clean(size_t off, size_t size)
{
    return !(off <= blocked && blocked - off < size);
}
static const char *option(const char *name)
{
    assert(!strcmp(name, "MADEIRA_POOL_RECYCLE_IMAGES"));
    return mode;
}
#define time(p) clock_value
#define getenv option
#define dprintf(...) ((void)0)
'''
code += tables
code += function("static int ios_pool_free_put(")
code += function("static int ios_pool_retry_full_reclaim(")
code += function("static int ios_pool_best_fit(")
code += r'''
enum { page = 16384 };
static int enqueue(size_t at, size_t len)
{
    int r, nr = 1, put = 0;
    size_t r_off[] = {at}, r_size[] = {len};
''' + loop + r'''
    return put;
}
static void start(const char *flag)
{
    mode = flag;
    blocked = SIZE_MAX;
    clock_value = 10;
    ios_pool_free_count = 0;
    ios_pool_free_cap = IOS_POOL_FREE_DEFAULT;
    for (int i = 1; i <= IOS_POOL_FREE_DEFAULT; ++i)
        assert(enqueue(4 * i * page, page));
    assert(ios_pool_free_count == 256 && IOS_POOL_FREE_MAX == 256);
}

int main(void)
{
    const char *flags[] = {NULL, "", "0", "true", "01", "1x", "1"};
    const size_t large = 2000 * page;
    for (size_t i = 0; i < sizeof flags / sizeof flags[0]; ++i) {
        start(flags[i]);
        int enabled = mode && !strcmp(mode, "1");
        for (int k = 0; k < 404; ++k)
            assert(enqueue(large + 4 * k * page, page) == enabled);
        assert(ios_pool_free_count == (enabled ? 660 : 256));
        assert(IOS_POOL_FREE_MAX == (enabled ? 1024 : 256));
    }

    start("1");
    assert(enqueue(5 * page, page)); /* Fits by merging, even at capacity. */
    assert(!enqueue(4 * page, page));
    assert(!enqueue(large, 0));
    assert(!enqueue(large + 1, page));
    assert(!enqueue(large, page - 1));
    assert(!enqueue(SIZE_MAX - page + 1, page));
    assert(ios_pool_free_count == 256 && IOS_POOL_FREE_MAX == 256);

    blocked = 8 * page;
    assert(enqueue(9 * page, 2 * page)); /* The neighbour is unavailable. */
    assert(ios_pool_free_count == 257 && IOS_POOL_FREE_MAX == 1024);
    assert(enqueue(large, 3 * page));
    for (int i = 0; i <= IOS_POOL_REUSE_GRACE_SEC; ++i) {
        int best = ios_pool_best_fit(ios_pool_freelist, ios_pool_free_count, 3 * page,
                                     clock_value + i, SIZE_MAX, 0);
        if (i < IOS_POOL_REUSE_GRACE_SEC) assert(best < 0);
        else assert(best >= 0 && ios_pool_freelist[best].off == large);
    }
    for (int i = 258; i < IOS_POOL_FREE_SLOTS; ++i)
        assert(enqueue(large + 4 * i * page, page));
    struct ios_pool_free before[IOS_POOL_FREE_SLOTS];
    memcpy(before, ios_pool_freelist, sizeof before);
    assert(!enqueue(large + 4 * IOS_POOL_FREE_SLOTS * page, page));
    assert(ios_pool_free_count == 1024 && IOS_POOL_FREE_MAX == 1024);
    assert(!memcmp(before, ios_pool_freelist, sizeof before));
    return 0;
}
'''
with tempfile.TemporaryDirectory() as directory:
    exe = Path(directory) / "pool"
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
                    "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-x", "c",
                    "-", "-o", exe], input=code, text=True, check=True)
    subprocess.run([exe], check=True)
