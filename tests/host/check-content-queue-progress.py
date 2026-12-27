#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Offline queue regression. The engine gets an empty plan and never opens a connection."""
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
content = here.parents[1] / "app/Madeira/BCDContent"
engine = [content / f"BCDContent{name}.swift" for name in ("Plan", "Codec", "Journal", "Fetch", "Engine", "Secrets")]
with tempfile.TemporaryDirectory(prefix="bcd-queue-progress-") as work:
    # Keep the test extension in the queue's file so it can replay a download notification
    # at the private update method without a test hook in the shipping code.
    queue = Path(work) / "BCDContentQueue.swift"
    queue.write_text((content / queue.name).read_text() + "\n" + (here / "bcd_queue_progress_checks.swift").read_text())
    exe = Path(work) / "check"
    subprocess.run([swiftc, "-O", "-j1", "-num-threads", "1", "-whole-module-optimization",
                    "-swift-version", "5", "-parse-as-library", *engine, queue, "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=30)
