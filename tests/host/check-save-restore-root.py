# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Check two ordinary exports of the same save root across prefix resets."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
swift = """
import Foundation

@main struct Probe {
    typealias R = BCDSaveRedirect
    static func main() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: fm.currentDirectoryPath)
        let root = GameSaveRoot(path: "users/u/Documents/Atlas", isFile: false, source: .played)
        for mode in ["active", "reset", "repaired"] {
            let dir = base.appendingPathComponent(mode)
            let drive = dir.appendingPathComponent("drive"), folder = R.folder(documents: dir)
            let live = drive.appendingPathComponent(root.path)
            func slot(_ url: URL) -> Data? { try? Data(contentsOf: url.appendingPathComponent("slot")) }
            func export(_ game: String) throws -> URL {
                try fm.createDirectory(at: live, withIntermediateDirectories: true)
                try Data(game.utf8).write(to: live.appendingPathComponent("slot"))
                let moved = try R.redirect(root, game: game, title: "Atlas", drive: drive, folder: folder)
                return folder.appendingPathComponent(moved.place)
            }
            let b = try export("B")
            try fm.removeItem(at: drive)
            let a = try export("A")
            let table = folder.appendingPathComponent(R.stateName)
            let before = try Data(contentsOf: table)
            if mode == "active" {
                do {
                    try R.restore(root, game: "B", drive: drive, folder: folder)
                    print("FAIL switched away from active save")
                    exit(1)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {}
                precondition((try? Data(contentsOf: table)) == before && slot(live) == Data("A".utf8))
                precondition(slot(a) == Data("A".utf8) && slot(b) == Data("B".utf8))
            } else {
                try fm.removeItem(at: drive)
                if mode == "repaired" {
                    _ = R.repair(game: "B", drive: drive, folder: folder)
                    precondition(slot(live) == Data("B".utf8))
                }
            }
            let selected = mode == "active" ? "A" : "B", other = selected == "A" ? "B" : "A"
            try R.restore(root, game: selected, drive: drive, folder: folder)
            precondition(slot(live) == Data(selected.utf8) && slot(other == "A" ? a : b) == Data(other.utf8))
            precondition(R.records(in: folder).map { $0.game } == [other])
            print("PASS", mode)
        }
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    source, exe = Path(tmp) / "Restore.swift", Path(tmp) / "restore"
    source.write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", app / "BCDSaveBackups/GameSaveRules.swift",
                    app / "BCDGameSetup/BCDSaveRedirect.swift", source, "-o", exe], check=True)
    subprocess.run([exe], cwd=tmp, timeout=30, check=True)
