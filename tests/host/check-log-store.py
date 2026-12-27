#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Offline LogStore regression with real Combine. No app launch or user log files."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--require-swift", action="store_true")
args = parser.parse_args()
swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
if sys.platform != "darwin" or not swiftc:
    if args.require_swift:
        sys.exit("swiftc on macOS required")
    sys.exit(0)

here = Path(__file__).resolve().parent
app = here.parents[1] / "app/Madeira"
with tempfile.TemporaryDirectory(prefix="log-store-") as work:
    # Keep the real tail wiring, omit the app callbacks and observers. Only the
    # temporary copy gets a one-shot hook immediately after a real unlock.
    store = Path(work) / "LogStore.swift"
    source = (app / store.name).read_text()
    start = source.index("    private init() {")
    watch = source.index("        tail = LogTail(", start)
    started = source.index("        tail?.start()", watch) + len("        tail?.start()")
    end = source.index("\n    }", start)
    source = source[:start] + """
    private var onUnlock: (() -> Void)?
    private init() {
        logFileURL = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("bcd-log.txt")
""" + source[watch:started] + source[end:]
    source = source.replace("stateLock.unlock()", "stateLock.unlock(); runInterleaving()")
    (Path(work) / "bcd-log.txt").touch()
    source += "\n" + (app / "LogTail.swift").read_text()
    store.write_text(source + "\n" + (here / "log_store_checks.swift").read_text())
    exe = Path(work) / "check"
    subprocess.run([swiftc, "-O", "-j", "1", "-num-threads", "1", "-whole-module-optimization",
                    "-swift-version", "5", "-parse-as-library", app / "LogPattern.swift",
                    store, "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=30)
