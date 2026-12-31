#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission: Madeira Converter Exception v1, see LICENSE-EXCEPTION.md.
"""Exercise the iOS guest page registry, Wine calls and native Apple silicon faults."""
from pathlib import Path
import platform
import re
import subprocess
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[1]


def extract(text, name):
    match = re.search(r"^static [^\n;]+\b" + re.escape(name) + r"\([^;\n]*\)\n\{", text, re.M)
    if not match:
        raise RuntimeError(f"Missing ARM64 helper {name}")
    return text[match.start():text.index("\n}", match.end())+2] + "\n"


def check(native, tmp):
    wine = native / "build/ntdll-unix"
    vm = (wine/"virtual_ios.c").read_text()
    sig = (wine/"signal_arm64_ios.c").read_text()
    for fn, count in {"deck_va_retry": 2, "deck_va_query": 1, "deck_va_copy": 2,
                      "deck_va_free": 1, "deck_va_protect": 1, "deck_va_drop_owner": 1}.items():
        assert vm.count(fn + "(") == count, fn
    assert "deck_va_mach(thread, &state, sf_peb" in sig and "deck_va_fault(ctx, peb" in sig
    cc = ["xcrun", "clang", "-std=gnu11", "-Wall", "-Wextra", "-Werror", "-I", wine, "-I", tmp]
    for level in ("-O0", "-O2"):
        subprocess.run([*cc, level, TESTS/"HighVA.c", "-o", tmp/"pages"], check=True)
        subprocess.run([tmp/"pages"], check=True, timeout=30)
        subprocess.run([*cc, level, TESTS/"HighVAWine.c", "-o", tmp/"api"], check=True)
        subprocess.run([tmp/"api"], check=True, timeout=30)
    if platform.system() == "Darwin" and platform.machine() == "arm64":
        helpers = ["ios_get_reg", "ios_emulate_store", "ios_ld_extend", "ios_ld_setreg",
                   "ios_ld_setvec", "ios_emulate_load", "ios_emulate_store_rel",
                   "ios_subfloor_writeback", "ios_subfloor_classify"]
        (tmp/"high_va_arm.h").write_text("".join(extract(sig, fn) for fn in helpers))
        for level in ("-O0", "-O2"):
            subprocess.run([*cc, level, "-mcpu=apple-m1", TESTS/"HighVAFault.c",
                            "-o", tmp/"faults"], check=True)
            subprocess.run([tmp/"faults"], check=True, timeout=30)
    else:
        print("Native fault test requires an arm64 Mac.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        check(ROOT, Path(work))
