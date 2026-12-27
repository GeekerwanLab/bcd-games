#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Compile the metadata loop of SteamGamesModel.refresh with the real ACF reader."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1] / "app/Madeira"


def refresh_source(games):
    start = games.index("            var builds:", games.index("let found = MadeiraDock.games(drive: drive)"))
    end = games.index("            await MainActor.run {", start)
    return """
import Foundation

// Inputs normally supplied by Dock discovery. Keep duplicate IDs testable.
struct DockGame {
    let id: Int
    var library = SteamInstallPaths.libraryRelative
    var installed = true
}

// Only sizeOnDisk uses the Mac storage adapter, outside the loop under test.
enum DeckMacPacks { struct Build { let appID = 0 }; static let build = Build() }
enum DeckMacStorage { static func allocated(_ state: SteamValue, apps: URL) -> Int64? { nil } }

func refresh(_ found: [DockGame], drive: URL) -> (
    builds: [Int: Int], languages: [Int: String], depots: [Int: Set<Int>], branches: [Int: String]
) {
""" + games[start:end] + """
    return (recorded, recordedLanguages, recordedDepots, recordedBranches)
}
"""


def instrument(install):
    # In the temporary copy only, observe the read and parse separately. Both
    # probes call the original operations, including on malformed input.
    start = install.index("static func record(appID: Int, steamApps: URL)")
    end = install.index("\n    }", start)
    record = install[start:end].replace("Data(contentsOf: url)", "Probe.read(url)")
    record = record.replace("parser.read()", "Probe.parse(&parser)")
    return install[:start] + record + install[end:]


def main():
    with tempfile.TemporaryDirectory(prefix="steam-install-snapshot-") as tmp:
        work = Path(tmp)
        (work / "Refresh.swift").write_text(refresh_source((APP / "SteamGames.swift").read_text()))
        (work / "SteamInstall.swift").write_text(instrument((APP / "SteamInstall.swift").read_text()))
        shutil.copyfile(HERE / "steam_install_snapshot_checks.swift", work / "main.swift")
        subprocess.run([os.environ.get("SWIFTC") or "swiftc", "-swift-version", "5", "-j", "1",
                        "-whole-module-optimization", "-num-threads", "1", "-o", "check",
                        "main.swift", "Refresh.swift", "SteamInstall.swift",
                        APP / "SteamKeyValues.swift", APP / "ExternalStorage.swift"], cwd=work, check=True)
        subprocess.run([work / "check"], cwd=work, check=True)


if __name__ == "__main__":
    main()
