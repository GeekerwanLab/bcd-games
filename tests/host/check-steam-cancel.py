#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Exercise the real Steam Stop path with delayed publication and local files only."""

from pathlib import Path
import os
import subprocess
import tempfile


app = Path(__file__).resolve().parents[2] / "app/Madeira"
pieces = ["import Foundation"]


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


def include(source, *markers):
    pieces.extend(block(source, marker) for marker in markers)


own = read("SteamOwnedLibrary")
live = read("BCDLiveStore")
store = read("BCDStore")
view = read("BCDDownloadsView")
include(store, "enum BCDStoreFront:", "struct BCDDownload:")
include(live, "enum BCDLiveID {")
include(read("SwiftSteam/Content/DepotDownloader"), "struct SteamDownloadProgress:")
pieces.append("""
enum DeckMacPacks {
    struct Build { let appID = 0 }
    static let build = Build(), field = "key", marker = "1"
}
enum DeckMacStorage { static func allocated(_ state: SteamValue, apps: URL) -> Int64? { nil } }
enum SteamLANSetting { static let enabled = false }
enum SteamLog { static func event(_ line: String) {} }
enum BCDFormat { static func bytes(_ bytes: Int64) -> String { "" } }
struct Item { var id = 17, folderName = "game", library = SteamInstallPaths.libraryRelative }
struct Cloud { enum Phase { case checking }; var phase: Phase }
@MainActor final class GameMover { static let shared = GameMover(); var moving: Int? }
@MainActor final class SteamGamesModel { static let shared = SteamGamesModel(); var games = [Item]() }
@MainActor final class ExternalDrives {
    static let shared = ExternalDrives()
    static func driveName(library: String) -> String? { nil }
    var folders: [(name: String, path: String)] = []
    static var directory: URL!
    static var failure: Error?
    static func nativeURL(_ path: String, write: Bool) throws -> URL {
        precondition(path == SteamInstallPaths.libraryRelative && write)
        if let failure { throw failure }
        return directory
    }
}
class Choices {
    var forgotten = [Int]()
    func forget(_ id: Int) { forgotten.append(id) }
}
struct DLC { let choices = Choices() }
@MainActor final class SteamOwnedLibrary {
    static var shared = SteamOwnedLibrary()
    static let enabled = true, installLibrary = SteamInstallPaths.libraryRelative
    var downloads = [Int:Download](), queue = [Int](), targets = [Int:String]()
    var deleting = Set<Int>(), cloudBusy = Set<Int>(), cloud = [Int:Cloud]()
    var resumeAfterBackgroundIDs = [Int](), resumeAfterSession = Set<Int>()
    var signedIn = true, inSession = false
    var active: (id: Int, task: Task<Void,Never>)?
    var error: String?
    let dlc = DLC()
    func game(_ appID: Int) -> Item? { Item(id: appID) }
    func setTarget(_ appID: Int, _ library: String?) { targets[appID] = library }
    func pump() {}
    func startTimer() {}
""")
include(own, "struct Download:", "func library(for appID:", "func install(_ appID:",
        "private func enqueueInstall(", "func pause(_ appID:", "func cancelInstall(_ appID:")
pieces.append("""
}
@MainActor final class BCDStore {
    var downloads = [BCDDownload]()
    weak var actions: BCDLiveStore?
""")
include(store, "func stopTarget(for")
pieces.append("""
}
@MainActor final class BCDLiveStore {
    let store = BCDStore()
    enum Action { case cancel }
    var other = [String]()
    func gog(_ action: Action, _ id: String) -> Bool { route(id, "gog") }
    func epic(_ action: Action, _ id: String) -> Bool { route(id, "epic") }
    func ea(_ action: Action, _ id: String) -> Bool { route(id, "ea") }
    func amazon(_ action: Action, _ id: String) -> Bool { route(id, "amazon") }
    func route(_ id: String, _ prefix: String) -> Bool {
        if id.hasPrefix(prefix + ".") { other.append(id); return true }
        return false
    }
    func publish() { store.downloads = downloadList(names: [:]) }
""")
include(live, "private func downloadList(", "func cancelDownload(_ id: String)")
pieces.append("""
}
@MainActor final class Row {
    let store: BCDStore
    var stopping: BCDDownload.StopTarget?
    init(_ live: BCDLiveStore) { store = live.store; store.actions = live }
""")
# Invoke the actual button action, including when the UI has already rebuilt the row.
stop = block(view, 'chip("Stop download"')
pieces.append("func confirm(_ download: BCDDownload) " + stop[stop.index("{"):] + "\n}")
pieces.append(r'''
@main @MainActor struct Check {
    static func main() async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases = ["completed", "removed", "replacement", "republished", "kept", "wrongStore",
                     "finishWhileStopping", "cancelWhileRunning", "alreadyCommitted", "beforeRefresh",
                     "paused", "queued", "failed", "resume", "hold", "update", "repair", "busy",
                     "partialRecord", "invalidRecord", "wrongFolder", "wrongApp", "oversized",
                     "readOnly", "driveGone", "noJob", "freshScan", "reordered", "replacedWhileStopping"]
        for name in cases {
            let apps = base.appendingPathComponent(name)
            ExternalDrives.directory = apps
            ExternalDrives.failure = nil
            SteamGamesModel.shared.games = []
            let file = apps.appendingPathComponent("common/game/data")
            let journal = apps.appendingPathComponent("downloading/17/part.journal")
            let acf = apps.appendingPathComponent("appmanifest_17.acf")
            for url in [file, journal] {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0xAB]).write(to: url)
            }
            func finish() throws {
                try AppManifestWriter.writeManifest(appID: 17, name: "sample", installDir: "game",
                    buildID: 1, steamID: 0, steamAppsPath: apps.path, installedDepots: [.init(depotID: 19)])
            }
            let account = SteamOwnedLibrary()
            SteamOwnedLibrary.shared = account
            let live = BCDLiveStore(), row = Row(live)
            account.install(17)
            account.pause(17)
            if ["completed", "removed", "finishWhileStopping", "cancelWhileRunning"].contains(name) {
                account.downloads[17]?.state = .active
            }
            live.publish()
            let asked = live.store.downloads[0]
            row.stopping = asked.stopTarget
            var release: CheckedContinuation<Void, Never>?
            switch name {
            case "completed":
                try finish()
                account.downloads[17] = nil // the games scan has not published yet
            case "removed", "noJob": account.downloads[17] = nil
            case "replacement", "republished":
                account.downloads[17] = nil
                account.install(17)
                account.pause(17)
                if name == "republished" {
                    live.publish()
                    precondition(asked != live.store.downloads[0])
                }
            case "kept": row.stopping = nil
            case "wrongStore": live.store.downloads[0].store = .epic
            case "finishWhileStopping", "cancelWhileRunning", "freshScan", "replacedWhileStopping":
                account.downloads[17]?.state = .active
                account.active = (17, Task { @MainActor in
                    // Hold the worker at its last suspension before the install record.
                    await withCheckedContinuation { release = $0 }
                    precondition(Task.isCancelled)
                    if name == "finishWhileStopping" { try! finish() }
                    if name == "freshScan" { SteamGamesModel.shared.games = [Item()] }
                    if name == "replacedWhileStopping" { account.downloads[17] = .init(state: .paused) }
                    account.active = nil
                })
                while release == nil { await Task.yield() }
            case "beforeRefresh":
                try finish()
                account.downloads[17] = nil
                account.install(17)
                live.publish()
                row.stopping = live.store.downloads[0].stopTarget
            case "alreadyCommitted", "partialRecord", "wrongFolder", "wrongApp":
                try finish()
                let flags = name == "alreadyCommitted" ? "1028" : "1024"
                let text = try String(contentsOf: acf, encoding: .utf8)
                    .replacingOccurrences(of: "\"StateFlags\"\t\t\"4\"", with: "\"StateFlags\"\t\t\"\(flags)\"")
                let record = name == "wrongFolder" ? text.replacingOccurrences(of: "game", with: "other")
                    : name == "wrongApp" ? text.replacingOccurrences(of: "17", with: "18") : text
                try record.write(to: acf, atomically: true, encoding: .utf8)
            case "queued": account.install(17)
            case "paused": break
            case "reordered":
                account.downloads[1] = .init(state: .active)
                live.publish()
                precondition(live.store.downloads.first?.id == "steam.1")
            case "failed": account.downloads[17]?.state = .failed("offline")
            case "resume", "hold":
                account.inSession = true
                account.install(17)
                if name == "resume" { account.inSession = false; account.install(17) }
                account.downloads[17]?.progress.doneBytes = 100
                live.publish()
                precondition(row.stopping == live.store.downloads[0].stopTarget)
            case "update", "repair":
                SteamGamesModel.shared.games = [Item()]
                if name == "repair" { account.downloads[17]?.state = .failed("retry") }
            case "busy": account.cloudBusy.insert(17)
            case "invalidRecord": try Data([0]).write(to: acf)
            case "oversized": try Data(repeating: 0, count: (1 << 20) + 1).write(to: acf)
            case "readOnly": ExternalDrives.failure = CocoaError(.fileWriteVolumeReadOnly)
            case "driveGone": ExternalDrives.failure = ExternalStorageError.unavailable
            default: preconditionFailure(name)
            }
            let before = try? Data(contentsOf: acf)
            if name == "noJob" { account.cancelInstall(17, installed: false) }
            else { row.confirm(name == "beforeRefresh" ? live.store.downloads[0] : asked) }
            release?.resume()
            while account.deleting.contains(17) { await Task.yield() }
            let discard = ["paused", "queued", "failed", "resume", "hold", "partialRecord",
                           "reordered", "cancelWhileRunning"].contains(name)
            let remains = ["kept", "replacement", "republished", "wrongStore", "busy",
                           "replacedWhileStopping"].contains(name)
            if name == "reordered" { precondition(account.downloads[1]?.state == .active) }
            let forget = discard || name == "driveGone"
            for url in [file, journal] {
                let data = try? Data(contentsOf: url)
                precondition(data == (discard ? nil : Data([0xAB])), name)
            }
            let after = try? Data(contentsOf: acf)
            if name == "finishWhileStopping" { precondition(after != nil) }
            else { precondition(after == (discard ? nil : before), name) }
            precondition((account.downloads[17] != nil) == remains && account.queue.isEmpty, name)
            precondition(account.resumeAfterSession.isEmpty && (account.targets[17] == nil) == forget, name)
            precondition(account.dlc.choices.forgotten == (forget ? [17] : []), name)
            precondition((account.error != nil) == ["busy", "readOnly"].contains(name), name)
            print("PASS", name)
        }
        let live = BCDLiveStore()
        let ids = ["gog.17", "epic.17", "ea.17", "amazon.17"]
        for id in ids + ["local.17"] { live.cancelDownload(id) }
        precondition(live.other == ids)
        print("PASS: \(cases.count) Steam Stop cases, other stores stay on their own routes")
    }
}
''')

with tempfile.TemporaryDirectory(prefix="steam-cancel-") as tmp:
    work = Path(tmp)
    (work / "Check.swift").write_text("\n".join(pieces))
    subprocess.run([os.environ.get("SWIFTC") or "swiftc", "-j", "1", "-num-threads", "1",
                    "-swift-version", "5", "-O", "-parse-as-library", "Check.swift",
                    app / "SteamInstall.swift", app / "SteamKeyValues.swift",
                    app / "SwiftSteam/Install/AppManifestWriter.swift", app / "ExternalStorage.swift",
                    "-o", "check"], cwd=work, check=True)
    subprocess.run([work / "check", work / "library"], cwd=work, check=True, timeout=30)
