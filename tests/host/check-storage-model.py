#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Exercise the shared storage rows against temporary files and controlled queues."""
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
    sys.exit("swiftc on macOS required" if args.require_swift else 0)

here = Path(__file__).resolve().parent
model = here.parents[1] / "app/Madeira/StorageModel.swift"
with tempfile.TemporaryDirectory(prefix="storage-model-") as work:
    exe = Path(work) / "check"
    subprocess.run([swiftc, "-O", "-j", "1", "-num-threads", "1", "-whole-module-optimization",
                    "-swift-version", "5", "-parse-as-library", model, here / "storage_model_checks.swift",
                    "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=30)
