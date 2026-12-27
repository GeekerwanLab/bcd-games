#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Exercise the real sync controller with a local install and an in-memory service."""
import os
import shutil
import subprocess
import tempfile
from pathlib import Path


def main():
    host = Path(__file__).resolve().parent
    epic = host.parents[1] / "app/Madeira/BCDEpic"
    compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not compiler:
        raise SystemExit("swiftc is needed to run the Epic sync checks")
    with tempfile.TemporaryDirectory(prefix="epic-sync-") as scratch:
        work = Path(scratch)
        # Keep even a failed regression away from the user's Documents folder.
        source = (epic / "BCDEpicCloud.swift").read_text()
        documents = "FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]"
        if source.count(documents) != 1:
            raise SystemExit("Check the controller's backup root before running this fixture")
        caller = work / "BCDEpicCloud.swift"
        caller.write_text(source.replace(documents, "BCDEpic.folder"))
        exe = work / "sync"
        subprocess.run([compiler, "-parse-as-library", "-swift-version", "5", "-o", exe, caller,
                        epic / "EpicFormats.swift", epic / "EpicCloudSaves.swift", epic / "BCDEpicCloudCore.swift",
                        host / "epic-cloud/runs.swift"], check=True)
        subprocess.run([exe, work], timeout=90, check=True)


if __name__ == "__main__":
    main()
