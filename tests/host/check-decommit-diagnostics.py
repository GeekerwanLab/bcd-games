#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""验证成功采样与失败告警。 Test remap results, read-back and decommit report frequency."""
import errno
import os
from pathlib import Path
import re
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[2] / 'build/ntdll-unix/virtual_ios.c').read_text()
body = source.split('static NTSTATUS decommit_pages( struct file_view', 1)[1].split('\n}', 1)[0]


def section(start, stop):
    pos = body.index(start)
    return body[pos:body.index(stop, pos)]


state = section('const char *dc_branch', '/* ml610 [dc-census] sample')
remap = section('if (ios_swap_punch_resv(', '/* Zero the guest sub-ranges')
report = section('static unsigned long dc_hi,', '\n        }\n    }\n    /* ml610 [dc-census] AFTER')
code = r'''
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
enum result { NORMAL, REMAP_ERROR, OTHER_ADDRESS, FILE_HOLE, ALIAS_REFUSED };
static char page[16384];
static int lean, arena, releases, maps, probes, invalid;
static enum result result;

#define ios_lean_diag_virtual() lean
#define ios_is_arena_addr(p) arena
#define ios_swap_punch_resv(p, n) (result == FILE_HOLE)
#define ios_swap_release_range(p, n, keep) ((void)++releases)

static void *anon_mmap_fixed(void *address, size_t count, int prot, int flags) {
    ++maps;
    if (address != page || count != sizeof page || prot != (PROT_READ | PROT_WRITE) || flags) ++invalid;
    errno = ENOMEM;
    if (result == REMAP_ERROR) return MAP_FAILED;
    if (result == OTHER_ADDRESS) return page + 1;
    return address;
}
static long ios_first_nonzero(const void *p, size_t n) {
    if (lean || result != NORMAL || p != page || n != 64) ++invalid;
    ++probes;
    return page[17] ? 17 : -1;
}

static void sample(enum result kind) {
    char *base = page, *host_start = base, *host_end = base + sizeof page;
    size_t size = sizeof page;
    result = kind;
    ''' + state + r'''
    if (kind == ALIAS_REFUSED) dc_branch = "alias-REFUSED(NOT zeroed)";
    else {
        ''' + remap + r'''
    }
    ''' + report + r'''
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    lean = argv[1][0] == '1';
    for (arena = 0; arena < 2; ++arena) {
        page[17] = 0;
        for (int i = 0; i < 8193; ++i) sample(NORMAL);
        sample(REMAP_ERROR);
        sample(REMAP_ERROR);
        sample(OTHER_ADDRESS);
        page[17] = 7;
        sample(NORMAL);
        sample(NORMAL);
        sample(ALIAS_REFUSED);
    }
    /* Same counts, interleaved across both address categories. */
    for (int i = 8200; i <= 12288; ++i)
        for (arena = 0; arena < 2; ++arena) sample(FILE_HOLE);
    printf("%d %d %d %d\n", releases, maps, probes, invalid);
    return 0;
}
'''


def verify(exe, lean):
    run = subprocess.run([exe, str(lean)], capture_output=True, text=True, check=True)
    assert list(map(int, run.stdout.split())) == [16396, 16396, 0 if lean else 16390, 0]
    rows = run.stderr.splitlines()
    expected = [*range(1, 9), 4096, 8192, 8194, 8195, 8196]
    if not lean:
        expected.extend([8197, 8198])
    expected.append(8199)
    assert [int(re.search(r'#(\d+)', r)[1]) for r in rows] == expected * 2 + [12288, 12288]
    for idx, band in enumerate(('GUEST', 'arena/pool')):
        group = rows[idx * len(expected):(idx + 1) * len(expected)]
        success = 'succeeded, not read back' if lean else band + ' OK'
        assert all(success in row and 'branch=mmap-over' in row for row in group[:10])
        assert all(f'remap FAILED errno={errno.ENOMEM}, not read back' in row for row in group[10:12])
        assert 'remap FAILED errno=0, not read back' in group[12]
        if not lean:
            assert all('*** NOT ZEROED ***' in row and 'first_nonzero=+0x11' in row for row in group[13:15])
        assert 'alias-REFUSED' in group[-1]
    assert all('branch=swap-hole' in row for row in rows[-2:])


with tempfile.TemporaryDirectory() as folder:
    exe = Path(folder) / 'remap'
    subprocess.run([os.environ.get('CC', 'cc'), '-std=c11', '-O1', '-Wall', '-Wextra', '-Werror',
                    '-fsanitize=address,undefined', '-fno-sanitize-recover=all', '-x', 'c', '-', '-o', exe],
                   input=code, text=True, check=True)
    for mode in (0, 1):
        verify(exe, mode)
print('PASS: lean and full probes, remap failures, independent counters, nonzero and alias warnings')
