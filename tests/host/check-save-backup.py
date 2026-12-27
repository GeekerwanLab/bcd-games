#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Exercise the whole-drive save backup on a synthetic drive on macOS."""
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
src = (here.parents[1] / "app/Madeira/SavesAndShortcuts.swift").read_text()
backup = src[src.index("final class SaveZipWriter {"):]
# FileManager may ignore TMPDIR on macOS. Redirect only the temporary output
# directory and supply a synthetic LibraryModel.drive in the test harness.
backup = backup.replace("fm.temporaryDirectory", "LibraryModel.output")
if ".temporaryDirectory" in backup or "LibraryModel.output" not in backup:
    sys.exit("Check the backup output directory before running the host test")
with tempfile.TemporaryDirectory(prefix="save-backup-") as work:
    main = Path(work) / "main.swift"
    main.write_text((here / "save_backup_checks.swift").read_text() + "\n" + backup)
    exe = Path(work) / "check"
    subprocess.run([swiftc, "-O", "-j", "1", "-num-threads", "1", "-whole-module-optimization",
                    "-swift-version", "5", main, "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=30)
