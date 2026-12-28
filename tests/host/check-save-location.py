#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Check save folder moves on macOS with Xcode using a temporary prefix."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
source = (app / "BCDGameSetup/BCDSaveRedirect.swift").read_text()
# Only the record commit hits a missing parent. Reads still see the original table.
write = "let url = folder.appendingPathComponent(stateName)"
link = "try fm.createSymbolicLink(atPath: source.path, withDestinationPath: relative)"
move = "try fm.moveItem(at: held, to: target)"
assert source.count(write) == source.count(link) == source.count(move) == 1
source = source.replace(write, """let url = folder.appendingPathComponent(
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("reject").path) ? "missing/records" : stateName)""")
# Let a launch try to restore the missing link before each move finishes.
for step, game in ((link, "outStart"), (move, "backStart")):
    source = source.replace(step, f'if game == "{game}" {{ try Probe.launch(game, drive, folder) }}\n            ' + step)
source = source.replace(link, 'if fm.fileExists(atPath: folder.appendingPathComponent("noLink").path) { throw CocoaError(.fileWriteUnknown) }\n            ' + link)
source = source.replace(move, """let blocked = fm.fileExists(atPath: folder.appendingPathComponent("backMove").path)
            try fm.moveItem(at: blocked ? folder.appendingPathComponent("missing") : held, to: target)""")
# Rendezvous after the read. A serialized writer continues on timeout.
for guard in ("guard !list.contains", "guard let index = list.firstIndex"):
    assert source.count(guard) == 1
    source = source.replace(guard, """if game == "pair" {
            Probe.meet.leave()
            _ = Probe.meet.wait(timeout: .now() + .milliseconds(150))
        }
        """ + guard)
source += """
@main struct Probe {
    typealias R = BCDSaveRedirect
    static let repairing = DispatchGroup()
    static func launch(_ game: String, _ drive: URL, _ folder: URL) throws {
        let started = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async(group: repairing) {
            started.signal()
            _ = R.repair(game: game, drive: drive, folder: folder)
        }
        guard started.wait(timeout: .now() + 2) == .success else { throw CocoaError(.fileWriteUnknown) }
        // A serialized repair cannot finish until the move returns.
        _ = repairing.wait(timeout: .now() + .milliseconds(150))
    }
    static let meet = DispatchGroup()
    static func parallel(_ drive: URL, _ folder: URL) throws -> Bool {
        let roots = ["First", "Second"].map { GameSaveRoot(path: "users/u/Documents/" + $0, isFile: false, source: .played) }
        for root in roots {
            try FileManager.default.createDirectory(at: drive.appendingPathComponent(root.path), withIntermediateDirectories: true)
        }
        for back in [false, true] {
            meet.enter()
            meet.enter()
            DispatchQueue.concurrentPerform(iterations: roots.count) { i in
                if back { try? R.restore(roots[i], game: "pair", drive: drive, folder: folder) }
                else { _ = try? R.redirect(roots[i], game: "pair", drive: drive, folder: folder) }
            }
            let paths = R.records(in: folder).map { $0.root }.sorted()
            guard paths == (back ? [] : roots.map { $0.path }) else { return false }
        }
        return true
    }
    static func run(_ name: String) throws -> Bool {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(name)
        let folder = R.folder(documents: dir), drive = dir.appendingPathComponent("drive")
        if name == "parallel" { return try parallel(drive, folder) }
        let manifest = folder.appendingPathComponent(R.stateName)
        let root = GameSaveRoot(path: "users/u/Documents/Sample", isFile: false, source: .played)
        let src = drive.appendingPathComponent(root.path), bytes = Data("save".utf8)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: src.appendingPathComponent("slot"))
        if name.hasSuffix("Peer") {
            let peer = GameSaveRoot(path: "users/u/Documents/Peer", isFile: false, source: .played)
            try fm.createDirectory(at: drive.appendingPathComponent(peer.path), withIntermediateDirectories: true)
            try R.redirect(peer, game: "peer", drive: drive, folder: folder)
        }
        let others = R.records(in: folder)
        let back = name.hasPrefix("back")
        if name.contains("Start") {
            let game = back ? "backStart" : "outStart"
            let moved = try R.redirect(root, game: game, drive: drive, folder: folder)
            if back { try R.restore(root, game: game, drive: drive, folder: folder) }
            guard repairing.wait(timeout: .now() + 2) == .success else { return false }
            let rows = R.records(in: folder)
            let expected: R.State = back ? .inPrefix : .redirected(place: moved.place)
            return try Data(contentsOf: src.appendingPathComponent("slot")) == bytes
                && R.state(of: root, game: game, drive: drive, folder: folder) == expected
                && rows.count == others.count + (back ? 0 : 1) && rows.filter { $0.game != game } == others
        }
        var held = src
        if back {
            let moved = try R.redirect(root, game: "game", drive: drive, folder: folder)
            held = folder.appendingPathComponent(moved.place)
            if name == "backReset" { try fm.removeItem(at: src) }
        }
        let failure = ["link": "noLink", "backMove": "backMove"][name] ?? "reject"
        let marker = name == "bad" ? manifest : folder.appendingPathComponent(failure)
        try bytes.write(to: marker)
        let before = try? Data(contentsOf: manifest)
        let state = R.state(of: root, game: "game", drive: drive, folder: folder)
        do {
            if back { try R.restore(root, game: "game", drive: drive, folder: folder) }
            else { try R.redirect(root, game: "game", drive: drive, folder: folder) }
            return false
        } catch {}
        guard (try? Data(contentsOf: manifest)) == before,
              R.state(of: root, game: "game", drive: drive, folder: folder) == state,
              try Data(contentsOf: held.appendingPathComponent("slot")) == bytes else { return false }
        try fm.removeItem(at: marker)
        if !back { try R.redirect(root, game: "game", drive: drive, folder: folder) }
        try R.restore(root, game: "game", drive: drive, folder: folder)
        return try Data(contentsOf: src.appendingPathComponent("slot")) == bytes && R.records(in: folder) == others
            && fm.fileExists(atPath: manifest.path) == !others.isEmpty
    }
    static func main() {
        var failed = false
        for name in ["out", "outPeer", "back", "backPeer", "backReset", "backMove", "link", "bad", "parallel",
                     "outStart", "outStartPeer", "backStart", "backStartPeer"] {
            let ok = (try? run(name)) == true
            print(ok ? "PASS" : "FAIL", name)
            if !ok { failed = true }
        }
        if failed { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    probe, exe = Path(tmp) / "Probe.swift", Path(tmp) / "location"
    probe.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", app / "BCDSaveBackups/GameSaveRules.swift", probe, "-o", exe], check=True)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=30).returncode)
