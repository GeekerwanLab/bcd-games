#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run the Duo button, store checks and five queue admissions offline on macOS."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
pieces = ["import Foundation", "import Combine"]


def read(name):
    text = (app / (name + ".swift")).read_text()
    for line in text.splitlines():
        if not line.startswith("//"):
            break
        pieces.append(line)
    return text


def block(source, marker):
    start = source.index(marker)
    end = source.index("{", start)
    depth = 1
    while depth:
        end += 1
        depth += (source[end] == "{") - (source[end] == "}")
    return source[start:end + 1]


def methods(source, *markers):
    pieces.extend(block(source, marker) for marker in markers)


view = read("BCDDownloadsView")
store = read("BCDStore")
live = read("BCDLiveStore")
steam = read("SteamOwnedLibrary")
queue = read("BCDContent/BCDContentQueue")
gog = read("BCDGOG/BCDGOG")
epic = read("BCDEpic/BCDEpicDriver")
front = read("BCDFrontEnd")
assert "case .downloads: BCDDownloadsView(nativeControllerNavigation: true)" in front
methods(store, "enum BCDStoreFront:", "struct BCDDownload:", "enum BCDDownloadResume {")
methods(view, "enum BCDDownloadButton:")
methods(read("BCDGamePage"), "struct BCDGameQuestion:")
methods(live, "enum BCDLiveID {")
methods(read("BCDContent/BCDContentPlan"), "struct BCDContentKey:")
methods(read("BCDContent/BCDContentEngine"), "struct BCDContentProgress:")
methods(read("BCDGOG/BCDGOGUpdate"), "enum BCDGOGJobKind:")
pieces.append("""
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    static var sessionsThisRun = 1
    @Published var current: UUID? = UUID()
    var activeEntry: Record? = Record()
    var launching = false, desktopClosing = false, desktopHome = true
}
struct Record {
    var id = 17, library = "test", title: String? = "test", desktop = true
    var kind = Kind.game
    enum Kind { case game }
}
@MainActor final class BCDStore {
    var inGame = false, windowsRunning = true, windowsStarting = false, windowsClosing = false
    var stopWindows: (() -> Void)?
    weak var actions: BCDLiveStore?
    var downloads = [BCDDownload]()
""")
methods(store, "func resumeRequest(for download: BCDDownload) -> BCDDownloadResume? {", "func confirmResume(")
pieces.append("""
}
""")
menu = read("BCDMenu")
methods(menu, "struct BCDMenuAsk {")
pieces.append("""
@MainActor final class Menu {
    var ask: BCDMenuAsk?
    var isOpen: Bool { ask != nil }
    private var afterClose: (() -> Void)?
""")
methods(menu, "func confirm(", "func answer(", "func closed(")
pieces.append("""
}
@MainActor struct Row {
    let store: BCDStore
    let menu: Menu?
    let nativeControllerNavigation = true
    func press(_ job: BCDDownload) { primary(job) }
""")
methods(view, "private func primary(", "private var waitingForWindows:")
pieces.append("""
}
@MainActor final class BCDLiveStore {
    var direct = [String]()
    var onResume: (() -> Void)?
    func resumeDownload(_ id: String) { direct.append(id); onResume?() }
    func pauseDownload(_ id: String) { preconditionFailure() }
""")
methods(live, "func resumeRequest(")
for name, parser in (("EA", "eaGame"), ("Amazon", "amazonGame"), ("GOG", "gogProduct")):
    methods(read(f"BCD{name}/BCDLiveStore{name}"), "static func " + parser + "(")
pieces.append("}\nenum BCDEpicRules {")
methods(read("BCDEpic/BCDEpicRules"), "static func claimedApp(")
pieces.append("}\nenum BCDEpicCatalog {")
methods(read("BCDEpic/BCDEpicCatalog"), "private static func isName(", "static func validAppName(")
pieces.append("}\nenum BCDGOGCatalog {")
methods(read("BCDGOG/BCDGOGCatalog"), "static func validID(")
pieces.append("""
}
enum GameMover { static let shared = GameMoverStub() }
struct GameMoverStub { let moving: Int? = nil }
enum SteamGamesModel { static let shared = Games() }
struct Games { let games: [Record] = [] }
enum ExternalDrives {
    static let shared = Drives()
    static func driveName(library: String) -> String? { nil }
}
struct Drives { let folders: [(name: String, path: String)] = [] }
enum ExternalInstallTarget {
    static func select(existing: String?, installed: String?, requested: String?, fallback: String) -> String { fallback }
}
enum SteamInstallPaths { static func isManaged(library: String) -> Bool { true } }
struct SteamDownloadProgress: Equatable {}
@MainActor final class SteamOwnedLibrary {
    static var shared = SteamOwnedLibrary()
    static var enabled = true
    static let installLibrary = "test"
    var deleting = Set<Int>(), targets = [Int:String](), resumeAfterSession = Set<Int>()
    var signedIn = true, inSession = true, error: String?
    var downloads = [Int:Download](), queue = [Int]()
    var active: Record?
    func startTimer() {}
    func pump() {}
    func setTarget(_ id: Int, _ library: String?) { targets[id] = library }
    func reconcileSession() {}
""")
methods(steam, "struct Download:", "func resumeAfterWindows(", "private func enqueueInstall(")
pieces.append("""
}
enum BCDContentLog { static func write(_ message: String) {} }
@MainActor final class BCDContentQueue {
    static var shared = BCDContentQueue()
    var drivers = ["gog": true, "epic": true], cancelling = Set<BCDContentKey>()
    var inSession = true, held = [BCDContentKey: Hold](), order = [BCDContentKey]()
    var jobs = [BCDContentKey: Job]()
    private var stepBack = Set<BCDContentKey>()
    var active: (key: BCDContentKey, task: Task<Void, Never>)?
    func sessionRunning() -> Bool { LibraryModel.shared.current != nil }
    func save() {}
    func startTimer() {}
    func pump() {}
""")
methods(queue, "struct Job:", "enum Hold ", "func job(", "func canHold(", "@discardableResult\n    func enqueue(",
        "func sessionChanged(", "private func resume(")
pieces.append("""
}
enum BCDGOGError { case signedOut; var errorDescription: String? { "out" } }
@MainActor final class BCDGOG {
    static var shared = BCDGOG()
    static var enabled = true
    let store = "gog"
    var queue: BCDContentQueue { .shared }
    var signedIn = true, installs = [String:Record](), requested = [String:BCDGOGJobKind]()
    var saved: BCDGOGJobKind?
    struct Pending { var kind: BCDGOGJobKind? }
    func pending(_ id: String) -> Pending? { Pending(kind: saved) }
    func tell(_ message: String) {}
""")
methods(gog, "func key(", "func kind(", "func blocker(", "func resumeAfterWindows(")
pieces.append("""
}
enum BCDEpicLog { static func write(_ message: String) {}; static func app(_ id: String) -> String { id } }
typealias BCDEpicError = BCDGOGError
@MainActor final class BCDEpic {
    static var shared = BCDEpic()
    static var enabled = true, installEnabled = true
    let store = "epic"
    var queue: BCDContentQueue { .shared }
    var signedIn = true, installs = [String:Record](), available = true, refusal: String?
    func item(_ app: String) -> Record? { available ? Record() : nil }
    func advice(_ app: String) -> (blocker: String?, warning: String?) { (refusal, nil) }
    func tell(_ message: String) {}
    func start() {}
    static func target(_ id: String) -> String? { nil }
    static func setTarget(_ id: String, drive: String) { preconditionFailure() }
""")
methods(epic, "func key(", "func install(")
pieces.append("""
}
func wine_process_is_running() -> Int32 { 0 }
func wineserver_is_running() -> Int32 { 0 }
struct Worker {
    let id: String
    var task: Worker { self }
    func cancel() {}
}
struct EADownloadProgress: Equatable {}
struct AmazonProgress: Equatable {}
enum EAAPIError: Error { case signedOut }
enum EALog { static func event(_ message: String) {} }
struct LogStore { static let shared = LogStore(); func log(_ message: String) {} }
""")
for name in ("EA", "Amazon"):
    lib = read(f"Swift{name}/{name}Library")
    pieces.append(f"@MainActor final class {name}Library {{\n    static var shared = {name}Library()")
    pieces.append("""
    static var enabled = true
    var signedIn = true, inSession = true, available = true, error: String?
    var downloads = [String:Download](), installed = [String:Record]()
    var resumeAfterSession = Set<String>(), queue = [String](), workers = [String]()
    var active: Worker?
    var resumeAfterBackground = Set<String>()
    var watchers = Set<AnyCancellable>()
    func finishWorker() { active = nil; pump() }
    struct Game { let title = "sample" }
    func game(_ id: String) -> Game? { available ? Game() : nil }
    func switchedOff() {}
    func startTimer() {}
    func launchEnded() {}
""")
    subscription = lib.index("        LibraryModel.shared.$current.receive")
    end = ".store(in: &watchers)"
    pieces.append("    func observe() {\n" + lib[subscription:lib.index(end, subscription) + len(end)] + "\n    }")
    methods(lib, "struct Download:", "func resumeAfterWindows(", "func install(", "func pause(", "func reconcileSession(")
    if name == "EA":
        methods(lib, "func repair(", "private func enqueue(", "func sessionChanged(", "var sessionRunning:")
    # Keep the real queue-to-worker transition, then record instead of starting a download.
    pieces.append(block(lib, "private func pump()").split("let task = Task")[0])
    if name == "Amazon":
        pieces.append("        _ = game")
    pieces.append("        active = Worker(id: id)\n        workers.append(id)\n    }\n}")

pieces.append(r'''
@main @MainActor struct Checks {
    static func run(_ front: BCDStoreFront, _ test: String) {
        let id = "17", key = BCDContentKey(store: front.rawValue, id: id)
        let desktop = LibraryModel.shared
        desktop.current = UUID(); desktop.launching = false; desktop.desktopClosing = false
        let ui = BCDStore(), live = BCDLiveStore(), menu = Menu()
        ui.actions = live
        let s = SteamOwnedLibrary(), ea = EALibrary(), az = AmazonLibrary()
        let q = BCDContentQueue(), gog = BCDGOG(), epic = BCDEpic()
        SteamOwnedLibrary.shared = s; EALibrary.shared = ea; AmazonLibrary.shared = az
        BCDContentQueue.shared = q; BCDGOG.shared = gog; BCDEpic.shared = epic
        BCDEpic.installEnabled = true
        SteamOwnedLibrary.enabled = true; EALibrary.enabled = true; AmazonLibrary.enabled = true
        BCDGOG.enabled = true; BCDEpic.enabled = true
        let failed = ["failed", "changed", "nowPaused"].contains(test)
        let job = BCDDownload(id: key.description, title: "sample", store: front, doneBytes: 3, totalBytes: 8,
                              bytesPerSecond: 0, paused: !failed, failed: failed ? "old" : nil)
        ui.downloads = [job]
        func seed(_ phase: String) {
            // Keep same-numbered jobs in the other four stores throughout each change.
            switch front {
            case .steam:
                s.downloads[17] = .init(state: phase == "active" ? .active : phase == "queued" ? .queued :
                                         phase == "paused" ? .paused : .failed(phase))
                if phase == "removed" { s.downloads[17] = nil }
            case .ea:
                ea.downloads[id] = .init(kind: .repair, state: phase == "active" ? .active : phase == "queued" ? .queued :
                                        phase == "paused" ? .paused : .failed(phase))
                if phase == "removed" { ea.downloads[id] = nil }
            case .amazon:
                az.downloads[id] = .init(state: phase == "active" ? .active : phase == "queued" ? .queued :
                                        phase == "paused" ? .paused : .failed(phase))
                if phase == "removed" { az.downloads[id] = nil }
            case .gog, .epic:
                q.jobs[key] = .init(key: key, title: "sample", state: phase == "active" ? .active : phase == "queued" ? .queued :
                                    phase == "paused" ? .paused : .failed(phase))
                if phase == "removed" { q.jobs[key] = nil }
            default: preconditionFailure()
            }
        }
        s.downloads[17] = .init(state: .paused)
        ea.downloads[id] = .init(kind: .repair, state: .paused)
        az.downloads[id] = .init(state: .paused)
        for store in ["epic","gog"] {
            let k = BCDContentKey(store: store, id: id)
            q.jobs[k] = .init(key: k, title: "sample", state: .paused)
        }
        if test != "install" {
            gog.installs[id] = Record()
            if test == "saved" { gog.saved = .repair }
            else { gog.requested[id] = test == "update" ? .update : .repair }
        }
        seed(failed ? "old" : "paused")
        let alreadyHeld = test == "automatic" || test == "signedOutHeld"
        if alreadyHeld {
            switch front {
            case .steam: s.resumeAfterSession.insert(17)
            case .ea: ea.resumeAfterSession.insert(id)
            case .amazon: az.resumeAfterSession.insert(id)
            default: q.held[key] = .session
            }
        }
        func holds() -> [String] {
            var stores = q.held.keys.map(\.store)
            if s.resumeAfterSession.contains(17) { stores.append("steam") }
            if ea.resumeAfterSession.contains(id) { stores.append("ea") }
            if az.resumeAfterSession.contains(id) { stores.append("amazon") }
            return stores
        }
        var stops = 0
        ui.stopWindows = { precondition(holds() == [front.rawValue]); stops += 1 }
        if test == "staleTap" { seed("removed") }
        if test == "idle" { desktop.current = nil; ui.windowsRunning = false }
        Row(store: ui, menu: menu).press(job)
        precondition((menu.ask == nil) == (test == "staleTap" || test == "idle") && stops == 0)
        switch test {
        case "active", "removed", "queued": seed(test)
        case "changed", "nowFailed": seed("new")
        case "nowPaused": seed("paused")
        case "wrongStore": ui.downloads[0].store = .local
        case "noStop": ui.stopWindows = nil
        case "off":
            SteamOwnedLibrary.enabled = false; EALibrary.enabled = false; AmazonLibrary.enabled = false
            BCDGOG.enabled = false; BCDEpic.enabled = false
        case "staleRow": ui.downloads.removeAll()
        case "progress": ui.downloads[0].doneBytes += 1
        case "missing": ui.actions = nil
        case "session": LibraryModel.sessionsThisRun += 1
        case "starting": desktop.launching = true
        case "closing": desktop.desktopClosing = true
        case "closed": desktop.current = nil; ui.windowsRunning = false
        case "signedOut", "signedOutHeld": s.signedIn = false; ea.signedIn = false; az.signedIn = false; epic.signedIn = false; gog.signedIn = false
        case "deleting": s.deleting.insert(17)
        case "refused": epic.refusal = "test"
        case "disabled": BCDEpic.installEnabled = false
        case "unavailable": epic.available = false; az.available = false
        case "cancelled": q.cancelling.insert(key)
        case "unregistered": q.drivers[key.store] = nil
        case "unconfirmedSession": q.inSession = false; ea.inSession = false; az.inSession = false; s.inSession = false
        case "unknownKind": gog.requested.removeAll()
        default: break
        }
        menu.answer(true)
        menu.closed()?()
        let accepted = ["paused","failed","automatic","progress","install","saved","update"].contains(test)
        let label = "\(front.rawValue) \(test)"
        precondition(stops == (accepted ? 1 : 0) && holds() == (accepted || alreadyHeld ? [front.rawValue] : []), label)
        precondition(live.direct == (test == "closed" || test == "idle" ? [job.id] : []), label)
        if !accepted { return }
        desktop.current = nil
        for _ in 0..<2 { q.sessionChanged(active: false); ea.sessionChanged(active: false); az.reconcileSession() }
        switch front {
        case .ea: precondition(ea.workers == [id] && ea.downloads[id]?.kind == .repair, label)
        case .amazon: precondition(az.workers == [id], label)
        case .gog, .epic:
            precondition(q.order == [key] && q.held.isEmpty, label)
            if front == .gog {
                precondition(gog.kind(id) == (test == "install" ? .install : test == "update" ? .update : .repair), label)
            }
        default: break
        }
    }
    // The menu may close after current is cleared but before the owner receives
    // that change. Exercise both main-queue orders without starting real workers.
    static func release(_ store: String, _ mode: String, fifo: Bool) -> Bool {
        let desktop = LibraryModel.shared, ui = BCDStore(), menu = Menu(), live = BCDLiveStore()
        let ea = EALibrary(), az = AmazonLibrary(), isEA = store != "amazon"
        EALibrary.shared = ea; AmazonLibrary.shared = az
        EALibrary.enabled = true; AmazonLibrary.enabled = true
        let id = "17", repair = store == "repair", failed = mode == "failed"
        let job = BCDDownload(id: (isEA ? "ea." : "amazon.") + id, title: "sample",
                              store: isEA ? .ea : .amazon, doneBytes: 1, totalBytes: 5,
                              bytesPerSecond: 0, paused: !failed, failed: failed ? "old" : nil)
        desktop.current = UUID(); desktop.launching = false; desktop.desktopClosing = false
        ui.downloads = [job]; ui.actions = live
        ui.stopWindows = { preconditionFailure("the desktop already exited") }
        ea.downloads[id] = .init(kind: repair ? .repair : .install, state: failed ? .failed("old") : .paused)
        az.downloads[id] = .init(state: failed ? .failed("old") : .paused)
        ea.downloads["manual"] = .init(kind: .install, state: .paused)
        az.downloads["manual"] = .init(state: .paused)
        func submit() {
            if !isEA { az.install(id) } else if repair { ea.repair(id) } else { ea.install(id) }
        }
        live.onResume = submit
        if mode == "automatic" {
            if isEA { ea.resumeAfterSession.insert(id) } else { az.resumeAfterSession.insert(id) }
        }
        if mode == "queued" { if isEA { ea.install("first") } else { az.install("first") } }
        if mode == "otherHeld" {
            if isEA {
                ea.downloads["other"] = .init(kind: .install, state: .paused)
                ea.resumeAfterSession.insert("other")
            } else {
                az.downloads["other"] = .init(state: .paused)
                az.resumeAfterSession.insert("other")
            }
        }
        if mode == "busy" { if isEA { ea.active = Worker(id: "busy") } else { az.active = Worker(id: "busy") } }
        if isEA { ea.observe() } else { az.observe() }
        func drain() {
            var delivered = false
            DispatchQueue.main.async { delivered = true }
            let end = Date().addingTimeInterval(1)
            while !delivered && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
            precondition(delivered)
        }
        drain()
        Row(store: ui, menu: menu).press(job)
        precondition(menu.ask != nil)
        menu.answer(mode != "declined")
        let invoke: @MainActor () -> Void = {
            precondition(desktop.current == nil && (isEA ? ea.inSession : az.inSession))
            menu.closed()?()
            precondition(menu.closed() == nil && ea.workers.isEmpty && az.workers.isEmpty)
            if mode == "pauseAgain" { if isEA { ea.pause(id) } else { az.pause(id) } }
        }
        if fifo {
            DispatchQueue.main.async { desktop.current = nil }
            DispatchQueue.main.async { invoke() }
        } else {
            desktop.current = nil
            invoke()
        }
        drain(); drain()
        precondition(!(isEA ? ea.inSession : az.inSession))
        for _ in 0..<3 { if isEA { ea.reconcileSession() } else { az.reconcileSession() } }
        func starts() -> [String] { isEA ? ea.workers : az.workers }
        var expected = ["declined", "pauseAgain"].contains(mode) ? [] : [id]
        if mode == "otherHeld" {
            guard starts() == [id] else { return false }
            if isEA { ea.finishWorker() } else { az.finishWorker() }
            expected.append("other")
        }
        if mode == "queued" || mode == "busy" {
            guard starts() == (mode == "busy" ? [] : ["first"]) else { return false }
            if mode == "queued" { expected.insert("first", at: 0) }
            if isEA { ea.finishWorker() } else { az.finishWorker() }
        }
        return starts() == expected && live.direct == (mode == "declined" ? [] : [job.id])
            && (isEA ? ea.queue.isEmpty && ea.resumeAfterSession.isEmpty : az.queue.isEmpty && az.resumeAfterSession.isEmpty)
            && ea.downloads["manual"]?.state == .paused && az.downloads["manual"]?.state == .paused
            && (!repair || ea.downloads[id]?.kind == .repair)
    }

    static func main() {
        var count = 0
        for front in BCDStoreFront.allCases where front != .local {
            var tests = ["paused","failed","automatic","progress","active","queued","removed","changed","staleTap",
                         "staleRow","missing","session","starting","closing","closed","signedOut","idle","signedOutHeld",
                         "nowPaused","nowFailed","wrongStore","off","noStop","unconfirmedSession"]
            if front == .steam { tests.append("deleting") }
            if front == .gog { tests += ["install","update","saved","unknownKind"] }
            if front == .gog || front == .epic { tests += ["cancelled","unregistered"] }
            if front == .epic { tests += ["refused","disabled","unavailable"] }
            if front == .amazon { tests.append("unavailable") }
            for test in tests { run(front, test); count += 1 }
        }
        print("PASS: \(count) Duo resume cases across five stores")
        var failures = 0, races = 0
        for store in ["ea", "amazon", "repair"] {
            for mode in ["manual", "automatic", "failed", "queued", "otherHeld", "busy", "pauseAgain", "declined"] {
                for fifo in [false, true] {
                    races += 1
                    if !release(store, mode, fifo: fifo) {
                        print("FAIL: \(store) \(mode) \(fifo ? "closeFIFO" : "closeDuringAnswer")")
                        failures += 1
                    }
                }
            }
        }
        print("Duo release failures: \(failures)/\(races)")
        if failures != 0 { exit(1) }
    }
}
''')

with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "duo.swift"
    binary = source.with_suffix("")
    source.write_text("\n".join(pieces))
    subprocess.run(["nice", "-n", "17", "swiftc", "-O", "-j1", "-num-threads", "1",
                    "-parse-as-library", str(source), "-o", str(binary)], check=True)
    subprocess.run(["nice", "-n", "17", str(binary)], check=True)
