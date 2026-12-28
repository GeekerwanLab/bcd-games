#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run the backup index, two settings actions and the backup part of a move on a scratch file."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
work = (app / "BCDSaveBackups/GameSaveWork.swift").read_text()
live = (app / "BCDSaveBackups/BCDGamePageLiveSaves.swift").read_text()
move = (app / "LibraryBCD.swift").read_text()


def span(text, begin, end):
    start = text.index(begin)
    return text[start:text.index(end, start + len(begin))]


store = span(work, "struct GameSaveRecord:", "    /// The game's last session,")
store = store.replace("FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]",
                      "URL(fileURLWithPath: FileManager.default.currentDirectoryPath)")
assert store.count("write(to: fileURL,") == 1
store = store.replace("write(to: fileURL,", "write(to: target(),")
find = span(live, "    private func findSaves(", "        if roots.isEmpty {")
merge = find[find.index("        }.value\n") + len("        }.value\n"):]
manual = span(live, "    private func manualBackup(", "    private func findSaves(")
manualEnd = manual[manual.index("        }.value\n") + len("        }.value\n"):manual.index('        return "Backed up')]
automatic = work[work.index("    static func backUpAfterSession("):]
finish = automatic[automatic.index("            let made = try GameSaveBackups.backUp"):]
swift = "import Foundation\n" + store + """
    nonisolated(unsafe) static var denied = 0
    private static func target() -> URL {
        if denied == 0 { return fileURL }
        denied -= 1
        return fileURL.appendingPathComponent("missing")
    }
    static func reopen() { cache = nil }
}
enum BCDGameSaves { static let auto = "auto", forget = "forget" }
struct LogStore { static let shared = Self(); func log(_ text: String) {} }
@main final class Probe {
    var note = ""
    func say(_ game: Int, _ setting: String, _ text: String) { note = text }
    func select(_ setting: String, _ key: String, _ value: String) -> Bool {
        let game = 0
        switch setting {
""" + span(live, "        case BCDGameSaves.auto:", "        case BCDGameSaves.now:") + \
    span(live, "        case BCDGameSaves.forget:", "        case let id where") + """
        default: return false
        }
        return true
    }
    static func carry(from old: String, to new: String) {
""" + span(move, "        // The save-backup record (", '        LogStore.shared.log("[external] a game') + """
    }
    static func learn(_ key: String, _ found: [GameSaveRoot]) throws -> [GameSaveRoot] {
        let cloud = [GameSaveRoot]()
""" + merge + """
        _ = added
        return roots
    }
    static func archive(_ key: String, _ cloud: [GameSaveRoot], _ auto: Bool, during: () -> Void) {
        if auto {
            let learned = [GameSaveRoot]()
""" + span(automatic, "        var record = GameSaveStore.record(key)", "        func say(") + """
            let signature = "backup"
""" + span(automatic, "        record = GameSaveStore.record(key)", "        if signature == record.signature") + """
            if signature == record.signature { return }
            during()
""" + span(finish, "            GameSaveStore.update(key)", "            GameSaveBackups.rotate") + """
        } else {
""" + span(manual, "        let record = GameSaveStore.record(key)", "        guard !roots.isEmpty") + """
            during()
""" + manualEnd + """
        }
    }
    static func main() throws {
        typealias S = GameSaveStore
        let page = Probe(), file = S.fileURL
        let p = GameSaveRoot(path: "users/u/Documents/P", isFile: false, source: .played)
        let a = GameSaveRecord(roots: [p], automatic: true, keep: 7, signature: "S")
        let b = GameSaveRecord(keep: 8)
        let seed = ["a": a, "b": b]
        let encoded = try JSONEncoder().encode(seed), bad = Data("incomplete".utf8)
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "PASS" : "FAIL", name)
            if !ok { failed = true }
        }
        func stored() throws -> [String: GameSaveRecord] {
            try JSONDecoder().decode([String: GameSaveRecord].self, from: Data(contentsOf: file))
        }
        _ = page.select("auto", "c", "1")
        let on = page.note
        check("first", try stored()["c"]?.automatic == true)
        for action in ["auto", "forget"] {
            try bad.write(to: file)
            S.reopen()
            _ = page.select(action, "a", "0")
            let refused = page.note
            check("invalid " + action, try Data(contentsOf: file) == bad)
            try encoded.write(to: file)
            S.denied = 1
            _ = page.select(action, "a", "0")
            let blocked = page.note
            check("write " + action, try stored() == seed && S.record("a") == a)
            _ = page.select(action, "a", "0")
            S.reopen()
            var expected = a
            if action == "auto" { expected.automatic = false }
            else { expected.roots = []; expected.signature = nil }
            check("retry " + action, try stored() == ["a": expected, "b": b] && S.record("a") == expected
                  && !blocked.isEmpty && !refused.isEmpty && page.note != blocked && page.note != refused)
        }
        try bad.write(to: file)
        S.reopen()
        _ = S.record("c")
        try encoded.write(to: file)
        _ = page.select("auto", "c", "1")
        check("other game", try stored() == ["a": a, "b": b, "c": GameSaveRecord(automatic: true)] && page.note == on)
        try bad.write(to: file)
        S.reopen()
        _ = S.record("a")
        try encoded.write(to: file)
        var q = p
        q.path = "users/u/Documents/Q"
        let learned = try learn("a", [q])
        check("merge", try stored()["a"]?.roots == [p, q] && learned == [p, q] && S.record("b") == b)
        var r = p
        r.path = "users/u/Documents/R"
        for auto in [false, true] {
            for edit in ["none", "forget", "add"] {
                try encoded.write(to: file)
                S.reopen()
                S.denied = auto ? 1 : 0
                archive("a", [q], auto) {
                    if edit == "forget" { _ = page.select("forget", "a", "") }
                    if edit == "add" { S.update("a") { $0.roots.append(r) } }
                }
                var expected = [p, q]
                if edit == "forget" { expected = [] }
                if edit == "add" { expected = auto ? [p, r] : [p, q, r] }
                let result = try stored()
                check((auto ? "automatic " : "manual ") + edit, result["a"]?.roots == expected && result["b"] == b)
            }
        }
        for denied in 0...2 {
            try encoded.write(to: file)
            S.reopen()
            S.denied = denied
            carry(from: "a", to: denied == 0 ? "b" : "c")
            let expected = denied == 1 ? ["c": a, "b": b] : seed
            check("move " + String(denied), try stored() == expected && S.record("a") == (expected["a"] ?? GameSaveRecord()))
        }
        if failed { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    probe, exe = Path(tmp) / "Index.swift", Path(tmp) / "index"
    probe.write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", app / "BCDSaveBackups/GameSaveRules.swift", probe, "-o", exe], check=True)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=30).returncode)
