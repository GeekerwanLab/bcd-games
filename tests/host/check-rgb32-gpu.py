#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# See LICENSE-EXCEPTION.md.
# Added by GeekerwanLab for GLaDiOS on 2027-01-02.
"""Verify GPU R32G32B32 typed-buffer shadow expansion (typed-view-rgb32 = 2)."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
metal = (root / "madeira-d3d12/src/pe/mad_kernels.metal").read_text()
d3d = (root / "madeira-d3d12/src/pe/madeira_d3d12.c").read_text()

ok = True


def check(name, cond, detail=""):
    global ok
    print(f"  {'PASS' if cond else 'FAIL'}: {name}" + (f" ({detail})" if detail and not cond else ""))
    if not cond:
        ok = False


print("=== mad_kernels.metal ===")
check("mad_rgb32_job struct present", "struct mad_rgb32_job {" in metal)
check("mad_rgb32_expand kernel present", "kernel void mad_rgb32_expand(" in metal)
check("3-to-4 word stride math present", "(ulong)i * 3ul" in metal and "(ulong)i * 4ul" in metal and "dst[d + 3] = j.fill_w;" in metal)

if shutil.which("xcrun"):
    try:
        sdk = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"],
                             check=True, capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        sdk = ""
    if sdk:
        with tempfile.TemporaryDirectory(prefix="rgb32-metal-") as td:
            for target in ("26.0", "18.0"):
                out = Path(td) / f"mad_kernels_{target}.metallib"
                r = subprocess.run(
                    ["xcrun", "metal", "-std=metal3.0", "-isysroot", sdk,
                     f"--target=air64-apple-ios{target}",
                     f"-fmodules-cache-path={td}/cache",
                     "-o", str(out), str(root / "madeira-d3d12/src/pe/mad_kernels.metal")],
                    capture_output=True, text=True,
                )
                check(f"mad_kernels.metal compiles for air64-apple-ios{target}", r.returncode == 0, r.stderr[-1000:])
                if r.returncode == 0:
                    data = out.read_bytes()
                    check(f"ios{target} metallib exports mad_rgb32_expand", b"mad_rgb32_expand" in data)
    else:
        print("  SKIP: iphoneos SDK unavailable for Metal compilation")
else:
    print("  SKIP: xcrun unavailable for Metal compilation")

print("=== madeira_d3d12.c wiring ===")
check("mad_rgb32_job 24-byte static assert", '_Static_assert(sizeof(struct mad_rgb32_job) == 24,' in d3d)
check("typed-view-rgb32 = 2 mode parsing", "g_tv_rgb32 = v >= 2 ? 2 : v > 0 ? 1 : 0;" in d3d)
check("k_rgb32_pso created from mad_rgb32_expand", 'MTLLibrary_newFunction(d->k_lib, "mad_rgb32_expand")' in d3d)

tv_start = d3d.index("static int mad_typed_buffer_view(")
tv_end = d3d.index("static int mad_raw_typed_view(", tv_start) if "static int mad_raw_typed_view(" in d3d[tv_start:] else d3d.index("\n/* madeira-bcd raw-typed-views", tv_start)
tv_body = d3d[tv_start:tv_end]
lock_pos = tv_body.index("EnterCriticalSection(&d->view_lock);")
ready_pos = tv_body.index("if (x3 >= 2) (void)mad_kernels_ready(d);")
check("mad_kernels_ready(d) called before view_lock", 0 < ready_pos < lock_pos)
check("CPU shadow skipped for >64 KB UPLOAD in mode 2",
      "if (!x3_gpu && (x3 < 2 || num <= MAD_TVS_MAX_VIEW / 16))" in tv_body)
check("GPU fallback handles DEFAULT/GPU and >64 KB UPLOAD",
      "if (!tex && x3 >= 2 && d->k_rgb32_pso)" in tv_body and "mad_rgb32_view(d, r, &ti, byte_off, num, fmt, &sh_gpu, &rgb)" in tv_body)
check("mad_view_grow rollback clears is_upload and dirty",
      "if (rgb->is_upload) { rgb->is_upload = 0; InterlockedDecrement(&g_rgb32_upload_n); }" in tv_body)

ecl_start = d3d.index("static void STDMETHODCALLTYPE queue_ExecuteCommandLists(")
ecl_body = d3d[ecl_start:ecl_start + 1200]
check("queue_ExecuteCommandLists calls mad_rgb32_mark_uploads_dirty",
      "mad_rgb32_mark_uploads_dirty();" in ecl_body)

check("mad_rgb32_flush wired in draw and dispatch",
      d3d.count("if (__atomic_load_n(&g_rgb32_dirty_count, __ATOMIC_ACQUIRE) > 0) mad_rgb32_flush(e);") >= 2)
check("mad_rgb32_invalidate_range wired for FILL/WBI/COPY_BB",
      d3d.count("mad_rgb32_invalidate_range(c->u.") >= 3)
check("mad_rgb32_invalidate_uav wired after compute dispatch",
      "if (__atomic_load_n(&g_rgb32_n_atomic, __ATOMIC_ACQUIRE) > 0) mad_rgb32_invalidate_uav(e);" in d3d)
check("mad_rgb32_forget wired in resource teardown",
      "mad_rgb32_forget(r);" in d3d)
check("has_rgb32 present on mad_resource and mad_memheap",
      d3d.count("volatile LONG has_rgb32;") == 2 and "mad_heap_has_rgb32(dst->placed_heap)" in d3d)
check("mad_tvs_report prints exact rgb32 mode",
      "g_tv_rgb32 > 0 ? g_tv_rgb32 : 0" in d3d)
check("no diagnostic capture hunks leaked into madeira_d3d12.c",
      "capture-at" not in d3d and "cs %.28s %08x" not in d3d
      and "(g_capture_on || g_list_seq <= 3" not in d3d
      and "(g_capture_on || (g_mad_auto_dump" not in d3d)

print("=== C host unit test ===")
if shutil.which("xcrun"):
    harness = r'''#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint64_t UINT64;
typedef uint32_t UINT32;

struct mad_rgb32_job { UINT64 src_word_off, dst_word_off; UINT32 count, fill_w; };
_Static_assert(sizeof(struct mad_rgb32_job) == 24, "mad_rgb32_job size");

static void expand_cpu_ref(const UINT32 *src, UINT32 *dst, const struct mad_rgb32_job *j) {
    for (UINT32 i = 0; i < j->count; i++) {
        UINT64 s = j->src_word_off + (UINT64)i * 3u;
        UINT64 d = j->dst_word_off + (UINT64)i * 4u;
        dst[d + 0] = src[s + 0];
        dst[d + 1] = src[s + 1];
        dst[d + 2] = src[s + 2];
        dst[d + 3] = j->fill_w;
    }
}

static int range_overlaps(UINT64 doff, UINT64 len, UINT64 b0, UINT64 b1) {
    UINT64 a0 = doff;
    UINT64 a1 = (!len || len > ~0ull - a0) ? ~0ull : a0 + len;
    return a0 < b1 && b0 < a1;
}

struct slot { int r, is_upload, dirty; };
static int g_upload_n = 0, g_dirty_n = 0;

static void slot_assign(struct slot *t, int r, int is_upload) {
    if (t->is_upload) { t->is_upload = 0; g_upload_n--; }
    t->r = r;
    t->is_upload = is_upload;
    if (t->is_upload) g_upload_n++;
    if (!t->dirty) { t->dirty = 1; g_dirty_n++; }
}

static void slot_forget(struct slot *t) {
    t->r = 0;
    if (t->is_upload) { t->is_upload = 0; g_upload_n--; }
    if (t->dirty) { t->dirty = 0; g_dirty_n--; }
}

int main(void) {
    const UINT32 src[9] = { 99, 10, 20, 30, 40, 50, 60, 0, 0 };
    UINT32 dst[12];
    memset(dst, 0xaa, sizeof dst);
    struct mad_rgb32_job jf = { 1, 0, 2, 0x3f800000u };
    expand_cpu_ref(src, dst, &jf);
    assert(dst[0] == 10 && dst[1] == 20 && dst[2] == 30 && dst[3] == 0x3f800000u);
    assert(dst[4] == 40 && dst[5] == 50 && dst[6] == 60 && dst[7] == 0x3f800000u);
    assert(dst[8] == 0xaaaaaaaaU);

    struct mad_rgb32_job ji = { 1, 4, 1, 1u };
    expand_cpu_ref(src, dst, &ji);
    assert(dst[4] == 10 && dst[5] == 20 && dst[6] == 30 && dst[7] == 1u);

    /* Placed-heap overlap checks including whole-buffer len == 0 and overflow guard */
    assert(range_overlaps(100, 24, 120, 200) == 1);
    assert(range_overlaps(100, 20, 120, 200) == 0);
    assert(range_overlaps(200, 16, 120, 200) == 0);
    assert(range_overlaps(150, 0, 120, 200) == 1);
    assert(range_overlaps(~0ull - 8, 64, ~0ull - 16, ~0ull) == 1);

    /* Upload counter balance across create / recycle / forget */
    struct slot s = {0};
    slot_assign(&s, 1, 1);
    assert(g_upload_n == 1 && g_dirty_n == 1);
    slot_assign(&s, 2, 0);
    assert(g_upload_n == 0 && g_dirty_n == 1);
    slot_assign(&s, 3, 1);
    assert(g_upload_n == 1 && g_dirty_n == 1);
    slot_forget(&s);
    assert(g_upload_n == 0 && g_dirty_n == 0);
    slot_forget(&s);
    assert(g_upload_n == 0 && g_dirty_n == 0);

    /* Periodic report formatting for mode 0, 1, 2 */
    char buf[64];
    int modes[] = { -1, 0, 1, 2 };
    int expected[] = { 0, 0, 1, 2 };
    for (int i = 0; i < 4; i++) {
        snprintf(buf, sizeof buf, "typed-view-rgb32 %d:", modes[i] > 0 ? modes[i] : 0);
        char want[64];
        snprintf(want, sizeof want, "typed-view-rgb32 %d:", expected[i]);
        assert(strcmp(buf, want) == 0);
    }
    return 0;
}
'''
    with tempfile.TemporaryDirectory(prefix="rgb32-c-") as td:
        src = Path(td) / "t.c"
        exe = Path(td) / "t"
        src.write_text(harness)
        r = subprocess.run(["xcrun", "clang", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", str(src), "-o", str(exe)],
                           capture_output=True, text=True)
        check("C unit test compiles cleanly", r.returncode == 0, r.stderr)
        if r.returncode == 0:
            run = subprocess.run([str(exe)], capture_output=True, text=True)
            check("C unit test passes", run.returncode == 0, run.stderr)
else:
    print("  SKIP: xcrun unavailable for C unit test")

print("PASS: rgb32 gpu" if ok else "FAILED: rgb32 gpu")
sys.exit(0 if ok else 1)
