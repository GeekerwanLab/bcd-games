#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Drive the page's real tasks, controller callbacks and focus layer without a Steam session."""

from pathlib import Path
import subprocess
import tempfile


app = Path(__file__).resolve().parents[2] / "app"
page = (app / "Madeira/BCDAchievementPage.swift").read_text()
focus = (app / "Madeira/BCDFocus.swift").read_text()


def between(text, start, end):
    a = text.index(start) + len(start)
    return text[a:text.index(end, a)]


# Exclude platform controller polling, layout and image loading. Use the same
# enabled expression as the button when mounting or removing the focus target.
enabled = between(page, '.bcdFocusable("achievements.refresh", enabled: ', ', cornerRadius:')
source = r'''
import SwiftUI
enum BCDDuoFeatures { static let active = true }
enum BCDFocusSteppers { static func step(_ id: String?, _ move: BCDMove) -> Bool { false } }
''' + between(focus, "import UIKit", "    init(watchControllers:") + '''
    private func updatePolling() {}
    private func stopRepeat() {}
''' + between(focus, "// MARK: Registration (from .bcdFocusable)", "    // MARK: Controllers") + '''
}
''' + between(page, "import ImageIO", "@MainActor enum BCDAchievementSource") + '''
@MainActor final class Backend: BCDAchievementBackend {
    var availability = BCDAchievementAvailability.ready
    var invalidated: (() -> Void)?
    var interrupt = false
    var calls = 0
    func fetch(appID: UInt32) async throws -> [BCDAchievementRow] {
        calls += 1
        if interrupt { invalidated?() }
        return [.init(id: UInt32(calls), title: "Row", description: "", icon: nil, status: .locked)]
    }
}

// Hold the page state across callback captures without mounting a SwiftUI window.
@propertyWrapper final class Cell<T> {
    var wrappedValue: T
    init(wrappedValue: T) { self.wrappedValue = wrappedValue }
    init() where T: ExpressibleByNilLiteral { wrappedValue = nil }
}
@MainActor struct Page {
    let focus = BCDFocus()
    let backend: BCDAchievementBackend?
    let close: () -> Void = {}
    let route = (appID: UInt32(42), title: "Test")
''' + between(page, '@State private var backend: BCDAchievementBackend?', '    init(route:').replace('@State private', '@Cell') + '''
    init(_ source: Backend) { backend = source }
''' + between(page, '    private var layout:', '    var body:').partition('\n')[2] + '''
    func appear() {
''' + between(page, '.onAppear {', '\n        }\n        .onChange(of: rows') + '''
    }
    func mount(_ id: String, at x: CGFloat, _ action: @escaping () -> Void) {
        let owner = UUID()
        focus.setAction(id, action, owner: owner)
        focus.register(id, frame: CGRect(x: x, y: 0, width: 44, height: 44), owner: owner)
    }
    func render() {
        mount("achievements.back", at: 0, close)
        let updated = rows
''' + between(page, '(of: rows, initial: true) { _, updated in', '\n        }\n        .onDisappear') + '''
        if ''' + enabled + ''' {
            mount("achievements.refresh", at: 120, refresh)
        } else {
            focus.unregister("achievements.refresh")
        }
    }
''' + page[page.index("    private func invalidate()"):] + '''
@main @MainActor struct Checks {
    static func require(_ ok: Bool, _ reason: String) {
        if !ok { print("FAIL", reason); exit(1) }
    }
    static func main() async {
        let source = Backend(), page = Page(source), f = page.focus
        let refresh = "achievements.refresh"
        page.appear()
        page.render()
        await page.worker?.value
        page.render()
        f.move(.right)
        f.move(.right)
        require(f.focused == refresh && f.hasControl(refresh), "controller reaches Refresh")
        f.press(.a)
        f.move(.down) // Before the old controls have disappeared.
        require(f.focused == refresh, "Down must not enter the old list")
        page.render()
        require(f.focused == refresh, "loading must not clear controller focus")
        f.press(.a)
        await page.worker?.value
        page.render()
        require(source.calls == 2 && f.focused == refresh, "ignore duplicate presses while loading")
        f.move(.down)
        require(f.focused == "achievements.row.2", "first Down must select the new row")
        source.invalidated?()
        f.move(.down) // The old navigator may still be installed.
        f.unregister("achievements.row.2")
        page.render()
        require(page.rows.isEmpty && f.focused == refresh, "account changed while on a row")
        source.interrupt = true
        f.press(.a)
        await page.worker?.value
        page.render()
        require(source.calls == 3 && page.rows.isEmpty && !page.loading, "discard interrupted replies")
        source.interrupt = false
        f.press(.a)
        await page.worker?.value
        page.render()
        f.move(.down)
        require(f.focused == "achievements.row.4", "retry after invalidation")
        f.touched()
        source.invalidated?()
        f.unregister("achievements.row.4")
        require(!f.controllerActive && f.focused == nil, "do not restore a ring after touch")
        f.move(.right)
        f.move(.right)
        f.press(.a)
        page.render()
        f.move(.left)
        f.move(.right)
        require(f.focused == "achievements.back", "do not re-enter Refresh before its view disappears")
        page.render()
        require(!f.hasControl(refresh), "Refresh stays disabled once focus leaves it")
        await page.worker?.value
        page.render()
        require(f.focused == "achievements.back" && source.calls == 5, "do not steal focus on completion")
        f.openLayer("other.")
        f.focused = "other.back"
        source.invalidated?()
        require(f.focused == "other.back", "do not steal focus from another layer")
        print("Achievement controller refresh and invalidation passed")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="bcd-achievement-focus-") as folder:
    swift = Path(folder) / "Checks.swift"
    binary = Path(folder) / "checks"
    swift.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-O", "-j", "1", "-parse-as-library", str(swift),
                    str(app / "GLaDiOS/Core/DeckFocusLayout.swift"), "-o", str(binary)], check=True)
    result = subprocess.run([str(binary)], timeout=15)
    if result.returncode:
        raise SystemExit(result.returncode)
