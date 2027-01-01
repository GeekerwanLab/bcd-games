#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# See LICENSE-EXCEPTION.md.
"""Exercise the separately built HOI4 address hint with the verified runtime's mock Mach map."""
import argparse
import ast
from pathlib import Path
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--mach", action="store_true", help="also measure repeated lookups in a private macOS VM map")
args = parser.parse_args()
if args.mach and sys.platform != "darwin":
    parser.error("--mach requires macOS")
root = Path(__file__).resolve().parents[2]
here = Path(__file__).resolve().parent
v = (root / "build/ntdll-unix/virtual_ios.c").read_text()


def function(prefix):
    start = v.index(prefix)
    return v[start:v.index("\n}\n", start) + 3]


# Extract the literal mock from the restored test, leaving the upstream file unchanged.
upstream = (root / "tests/host/check-va-scan-interior.py").read_text()
mock, = [ast.literal_eval(row.value) for row in ast.parse(upstream).body
         if isinstance(row, ast.Assign) and isinstance(row.targets[0], ast.Name) and row.targets[0].id == "mock"]
assert mock.count("blocks[24]") == 1
body = function("static NTSTATUS map_view( struct file_view **view_ret, void *base, size_t size,")
assert body.index("if ((ptr = map_reserved_area( start, end,") < body.index("hoi4_slot(")
assert body.index("hoi4_try_recent(") < body.index("unsigned int tries0 = ") < body.index("map_free_area_scanned(")
assert body.count("if (hint && ptr && ios_va_scan_tries - tries0 >= 1024)") == 1
assert body.count("hoi4_remember( hint, start, end, ptr );") == 1
assert function("static void unregister_view( struct file_view *view )").count("hoi4_forget_lower( view );") == 1
assert body.count("ios_af = af;") == 1 and body.count("errno = saved_errno;") >= 1
assert "find_view_range" in function("static void *hoi4_try_recent(")
probe = function("static void *hoi4_try_recent(")
assert probe.index("hoi4_candidate_clear") < probe.index("hoi4_region( a, a + size,") < probe.index("try_map_free_area(")
assert probe.count("try_map_free_area(") == 1
# Any drift in the exclusions must be reviewed against the restored mapper.
strict = function("static int ios_va_interior_clear(")
preference = "ios_layerkit_hi && hi > ios_layerkit_lo && lo < ios_layerkit_hi"
assert strict.count(preference) == 1
assert function("static int hoi4_candidate_clear(") == strict.replace(
    "ios_va_interior_clear", "hoi4_candidate_clear").replace(preference, "ios_in_layerkit( lo, hi - lo )")
assert "ios_in_layerkit(" in function("static void* try_map_free_area(")
assert "ios_layerkit_enforce" not in v[v.index("#define HOI4_HIT_LIMIT "):v.index("static NTSTATUS map_view(")]
assert "remaining=%u walk=4" in body
assert "ios_va_scan_query(" in function("static int hoi4_region(")
functions = (
    "static int ios_jit_low_overlaps(", "static int ios_jit_pool_intersects(",
    "static ULONG_PTR ios_wow_slot_reservation(", "static ULONG_PTR ios_wow_window_covering(",
    "static kern_return_t ios_va_scan_query(", "static int ios_skip_occupied(",
    "static inline int ios_in_layerkit(", "static uintptr_t ios_va_map_floor(void)",
    "static uintptr_t ios_va_map_ceiling( int refresh )", "static int ios_va_no_region_in(",
    "static int ios_va_intersects(", "static int ios_va_interior_clear(")
trial = mock.replace("blocks[24]", "blocks[16384]") + "".join(map(function, functions))
trial += v[v.index("/* va-interior:begin */"):v.index("/* va-interior:end */")]
trial += function("static void* try_map_free_area(") + (here / "HOI4Mock.h").read_text()
trial += function("static struct file_view *find_view_range( const void *addr, size_t size )\n{")
trial += v[v.index("#define HOI4_HIT_LIMIT "):v.index("static NTSTATUS map_view( struct file_view **view_ret, void *base, size_t size,")]
trial += "\n#define G 0x10000ULL\n#define DATA (VPROT_READ|VPROT_WRITE|VPROT_COMMITTED)\n#define TYPE (MEM_RESERVE|MEM_COMMIT)\n"
owner = function("static int ios_exe_name_in_list( const WCHAR *path, size_t len, const char *list )\n{")
owner += function("static void *hoi4_owner( void )\n{")
with tempfile.TemporaryDirectory() as dirname:
    tmp = Path(dirname)
    (tmp / "hoi4-trial.h").write_text(trial)
    (tmp / "hoi4-owner.h").write_text(owner)
    walk = function("static struct wine_rb_entry *find_view_inside_range(")
    walk += v[v.index("static void *map_free_area_inner("):v.index("/********", v.index("static void *map_free_area_inner("))]
    walk += function("static int ios_va_interior_mode(")
    (tmp / "hoi4-walk.h").write_text(walk)
    branch = body[body.index("int mode = ios_va_interior_mode("):body.index("#ifdef WINE_IOS", body.index("if (hint && ptr &&"))]
    assert branch.count("map_free_area_scanned(") == 1
    (tmp / "hoi4-branch.h").write_text(branch)
    for test in ("HOI4Trial", "HOI4Random", "HOI4Owner", "HOI4Scan"):
        subprocess.run(["xcrun", "clang", "-O2", "-std=c11", "-Wall", "-Werror", "-Wno-unused-function",
                        "-fsanitize=address,undefined", "-I", tmp, here / (test + ".c"), "-o", tmp / test], check=True)
        subprocess.run([tmp / test], check=True)
    if args.mach:
        # Replace only the simulated Mach interfaces and mapping attempt.
        start = trial.index("typedef uintptr_t mach_vm_address_t, mach_vm_size_t;")
        end = trial.index("static int ios_jit_low_overlaps(")
        real = (trial[:start] + trial[end:]).replace("#define MAP_FAILED ((void *)-1)", "")
        (tmp / "hoi4-mach.h").write_text(real)
        subprocess.run(["xcrun", "clang", "-O2", "-std=c11", "-Wall", "-Werror", "-Wno-unused-function",
                        "-Wno-unused-variable", "-I", tmp, here / "HOI4Mach.c", "-o", tmp / "HOI4Mach"], check=True)
        subprocess.run([tmp / "HOI4Mach"], timeout=90, check=True)
