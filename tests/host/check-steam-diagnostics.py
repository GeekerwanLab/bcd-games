#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Exercise the production comparison guard, cleanup and Steam diagnosis rules without Steam or a live log."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
app = root / "app/Madeira"
library = (app / "SteamOwnedLibrary.swift").read_text()
cloud = (app / "SteamCloud.swift").read_text()


def section(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


# Keep the real state, early exits, current-check token and defer. Stand in
# for the asynchronous work between registering and publishing a comparison.
state = section(cloud, "struct SteamCloudState:", "\n}") + "\n}"
blocked = section(library, "private var cloudBlocked:", "\n")
guard = section(library[library.index("func checkCloud(_ appID:"):],
                "        guard Self.cloudEnabled,", "\n        do {")
source = r'''
import Foundation

typealias SteamCloudEntry = Int
typealias SteamCloudAudit = Int
''' + state + r'''

struct GameMover {
    static let shared = GameMover()
    var moving: Int?
}

final class Comparison {
    static var cloudEnabled = true
    var signedIn = true, inSession = false, cloudTakeover = false
    var cloudAccessRevision: UInt64 = 42
    var cloudWaitingFor: Int?
    var deleting = Set<Int>()
    var cloud = [Int: SteamCloudState]()
    var events = [String]()
    func event(_ text: String) { events.append(text) }
    ''' + blocked + r'''

    func compare(_ appID: Int, _ advance: (Comparison) -> Void) -> Bool? {
        let SteamLog = self
''' + guard + r'''
        advance(self)
        guard isCurrent() else { return nil }
        state.checkID = nil
        cloud[appID] = state
        return true
    }
}

@main
enum Checks {
    static func main() {
        let id = 1174180
        let stale = "[steam-cloud] app=\(id) stale comparison discarded"
        let superseded = "[steam-cloud] app=\(id) comparison superseded by game start"
        func start(_ c: Comparison) { c.cloudAccessRevision &+= 1; c.inSession = true }
        func interrupted(before: (Comparison) -> Void = { _ in },
                         after: (Comparison) -> Void = { _ in }) -> String {
            let c = Comparison()
            Comparison.cloudEnabled = true
            c.cloud[id] = SteamCloudState(phase: .ready)
            before(c)
            let result = c.compare(id) { start($0); after($0) }
            precondition(result == nil && c.cloud[id] == nil && c.events.count == 1)
            return c.events[0]
        }

        let idle = interrupted()
        precondition(idle == superseded)
        precondition(interrupted(before: { $0.cloud[id] = nil }) == superseded)
        precondition(interrupted(before: { $0.cloudAccessRevision = .max }) == superseded)
        precondition(interrupted(before: { $0.cloudWaitingFor = id }) == stale)
        precondition(interrupted(before: { $0.inSession = true; $0.cloudTakeover = true },
                                 after: { $0.cloudTakeover = false }) == stale)
        precondition(interrupted(before: { $0.cloud[id]?.checkID = UUID() }) == stale)
        precondition(interrupted(before: { $0.cloud[id]?.phase = .failed("error") }) == stale)
        precondition(interrupted(before: { $0.cloud[id]?.conflicts = [1] }) == stale)
        precondition(interrupted(before: { $0.cloud[id]?.pendingUp = [1] }) == stale)
        precondition(interrupted(before: { $0.cloud[id]?.pendingDown = [1] }) == stale)
        precondition(interrupted(before: { $0.cloud[id]?.problem = "error" }) == stale)
        precondition(interrupted(after: { $0.cloudWaitingFor = id }) == stale)
        precondition(interrupted(after: { $0.cloudAccessRevision &+= 1 }) == stale)
        precondition(interrupted(after: { $0.cloudTakeover = true }) == stale)
        precondition(interrupted(after: { $0.signedIn = false }) == stale)
        precondition(interrupted(after: { _ in Comparison.cloudEnabled = false }) == stale)
        Comparison.cloudEnabled = true
        let c = Comparison()
        precondition(c.compare(id) { _ in } == true && c.cloud[id]?.checkID == nil)
        let newer = UUID()
        precondition(c.compare(id) { start($0); $0.cloud[id]?.checkID = newer } == nil)
        precondition(c.cloud[id]?.checkID == newer && c.events.isEmpty)
        precondition(c.compare(id) { _ in fatalError("blocked session") } == nil)
        c.inSession = false
        for phase in [SteamCloudState.Phase.downloading(done: 0, of: 1), .uploading(done: 0, of: 1)] {
            c.cloud[id]?.phase = phase
            precondition(c.compare(id) { _ in fatalError("active transfer") } == nil)
            precondition(c.cloud[id]?.phase == phase && c.events.isEmpty)
        }

        let rules = AutoTuneRules.load(builtIn: AutoTuneBuiltInRules.json, override: nil)
        let signals = AutoTuneEngine.signals(rules)
        let end = AutoTuneSessionEnd(crashStatus: 1, presents: 0, seconds: 190)
        for pairs in [false, true] {
            func hits(_ lines: [String]) -> [String] {
                let scanner = AutoTuneLogScanner(signals: signals, pairFilter: pairs)
                let input = Data((["[dock-launch] start"] + lines).joined(separator: "\n").utf8)
                for i in stride(from: 0, to: input.count, by: 7) { scanner.feed(input.dropFirst(i).prefix(7)) }
                scanner.finish()
                return AutoTuneEngine.report(end, scanner, rules: rules, signals: signals).matched
            }
            let paused = "steam-cloud-save-transfer-paused-before-write"
            let other = ["The Rockstar update service is unavailable (code 234)",
                         "Failed to load social club UI, falling back to offline site"]
            precondition(hits([idle] + other).first == "rockstar-launcher-update-service-unavailable")
            precondition(!hits([idle] + other).contains(paused))
            for event in ["stale comparison discarded", "download paused before write after=1",
                          "local save changed before write", "local save changed before upload"] {
                precondition(hits([idle, "[steam-cloud] " + event] + other).contains(paused))
            }
            let hint = "steam-crash-upload-blocked-slow-start"
            let begin = #"[dns] madeira-bcd begin #1 "crash.steampowered.com" "443""#
            let refused = #"[dns] madeira-bcd refused #1 "crash.steampowered.com" = EAI_NONAME"#
            let err = "[srv-conn-done] dport=443 event=|HUP err=60"
            precondition(hits([begin, err, err]).contains(hint))
            precondition(!hits([begin, err]).contains(hint))
            precondition(!hits([begin, refused, err, err]).contains(hint))
            precondition(hits([begin, refused.replacingOccurrences(of: ".com", with: ".com.test"), err, err]).contains(hint))
            precondition(hits([begin, "[srv-conn] owner=1 dport=443 nb=0"]).contains("steam-crash-host-connect-stall"))
        }
        print("PASS Steam comparison lifecycle and crash-host diagnosis")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="steam-diagnostics-") as folder:
    fixture = Path(folder) / "Check.swift"
    result = Path(folder) / "check"
    fixture.write_text(source)
    core = root / "app/GLaDiOS/Core"
    # The host overlay adds localized rules and their language selector.
    language = core / "DeckLanguage.swift"
    extra = [language] if language.is_file() else []
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse-as-library", "-swift-version", "5",
                    *extra, core / "DeckProductText.swift", app / "AutoTuneCore.swift",
                    app / "AutoTuneRules.generated.swift", fixture, "-o", result], check=True)
    subprocess.run([result], check=True)
