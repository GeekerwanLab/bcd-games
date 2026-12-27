# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Replay edits before the program icon callback. No executable or real library is opened."""
from pathlib import Path
import os
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
source = (app / "BCDGameSetup/BCDGamePageLiveSetup.swift").read_text()


def method(signature):
    i = source.index("    " + signature)
    return source[i:source.index("\n    }", i)] + "\n    }\n"


# Return the task so the main actor can apply each edit before yielding to it.
icon = method("private func useProgramIcon")
icon = icon.replace("LibraryEntry) {", "LibraryEntry) -> Task<Void, Never> {", 1)
icon = icon.replace("Task { [weak self]", "return Task { [weak self]", 1)
start = icon.index("                guard let program =")
stop = icon.index("            }.value", start)
icon = icon[:start] + """                let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
                return (png, 1)
""" + icon[stop:]

swift = source[:source.index("extension BCDGamePageLive {")] + """
struct BCDGame { let id = "local.fixture" }
struct LibraryEntry {
    var id = UUID(), title = "A", launchRelativePath = "a.exe"
    var desktop: Bool?, steamAppID: Int?, steamID: Int?, coverFile: String?
}
typealias BCDGameSetting = String
enum BCDGameSetupPage {
    static let exeIcon = "setup.exeicon"
    static func exeIconRow(_ notes: [String: String]) -> String { exeIcon }
}
@main @MainActor final class Page {
    var current: LibraryEntry?, onChange: (() -> Void)?
    var saved = false
    func entry(for game: BCDGame) -> LibraryEntry? { current }
    func setCover(from file: URL, for game: BCDGame) async throws { saved = true }
""" + method("func exeIconRows") + method("fileprivate func setupNote") + icon + """
    static func main() async {
        let game = BCDGame(), row = LibraryEntry(), id = BCDGameSetupPage.exeIcon
        for key in ["rename", "manual", "removed", "newID", "changed", "store", "newerNote"] {
            let page = Page()
            page.current = row
            let task = page.useProgramIcon(game, row)
            switch key {
            case "rename": page.current?.title = "edited"
            case "manual": page.current?.coverFile = "manual.jpg"
            case "removed": page.current = nil
            case "newID": page.current = LibraryEntry()
            case "changed": page.current?.launchRelativePath = "b.exe"
            case "store": page.current?.steamID = 42
            default:
                page.current?.coverFile = "selected.jpg"
                page.setupNote(game, id, "later")
            }
            await task.value
            let note = BCDGameSetupNotes.shared.notes[game.id]?[id]
            precondition(page.saved == (key == "rename"), key)
            if !page.saved { precondition(note == (key == "newerNote" ? "later" : nil), key) }
        }
        print("program icon cover passed")
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    test, exe = Path(tmp) / "Icon.swift", Path(tmp) / "icon"
    test.write_text(swift)
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", test, "-o", exe], check=True)
    subprocess.run([exe], cwd=tmp, env={**os.environ, "TMPDIR": tmp}, timeout=20, check=True)
