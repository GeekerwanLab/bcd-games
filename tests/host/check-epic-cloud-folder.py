#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Exercise Epic sync across a whole-prefix restore on a synthetic drive."""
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
app = here.parents[1] / "app/Madeira"
epic = app / "BCDEpic"


def method(file, signature):
    source = (app / file).read_text()
    start = source.index("    " + signature)
    return source[start:source.index("\n    }", start) + 6]


# Keep the real selector, including its AppData ordering. Substitute both
# Unix names so the host's user and environment never affect the fixture.
selector = method("SteamCloud.swift", "static func userFolder(drive:")
selector = selector.replace('getenv("USER").map { String(cString: $0) }', "fixtureUser")
selector = selector.replace("let entry = getpwuid(getuid()), let url = find(String(cString: entry.pointee.pw_name))",
                            'let url = find("FixtureFallback")')
backup = (app / "SavesAndShortcuts.swift").read_text()
backup = backup[backup.index("final class SaveZipWriter {"):].replace("fm.temporaryDirectory", "LibraryModel.root")
restore = method("BCDGamePageLive.swift", "func restoreSaves(from file:")
caller = (epic / "BCDEpicCloud.swift").read_text()
caller = caller.replace("FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]", "LibraryModel.root")
if ("getenv" in selector or "getpwuid" in selector or ".temporaryDirectory" in backup
        or ".documentDirectory" in caller or "LibraryModel.root" not in backup or "LibraryModel.root" not in caller):
    sys.exit("Check the fixture's names and output directories before running")

# Replace only the service transport with an in-memory implementation.
core = (epic / "BCDEpicCloudCore.swift").read_text()
core = core[:core.index("struct BCDEpicCloudHTTP:")] + core[core.index("// MARK: Where a game's saves are"):]
with tempfile.TemporaryDirectory(prefix="epic-folder-") as tmp:
    work = Path(tmp)
    fixture = work / "Fixture.swift"
    fixture.write_text((here / "epic-cloud/folder.swift").read_text()
                       + "\nextension SteamCloudPaths {\n" + selector + "\n}\n"
                       + "\n@MainActor struct BCDGamePageLive {\n" + restore + "\n}\n" + backup)
    cloud = work / "Cloud.swift"
    cloud.write_text(caller + "\nextension BCDEpicCloud { static func open() -> BCDEpicCloud { BCDEpicCloud() } }\n" + core)
    exe = work / "check"
    subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", "-O", "-whole-module-optimization",
                    "-j", "1", "-num-threads", "1", epic / "EpicFormats.swift", epic / "EpicCloudSaves.swift",
                    cloud, fixture, here / "epic-cloud/folder_store.swift", "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=60)
