// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Modified 2026-12-27 for GLaDiOS to check empty exports and the ZIP64 entry count marker.
// Modified 2026-12-28 for GLaDiOS to check Settings save sharing and cleanup.
// Modified 2026-12-28 for GLaDiOS to check archives delivered after leaving game options.
// Run with python3 tests/host/check-save-backup.py --require-swift

import Foundation
import Darwin
import Compression
import zlib

enum LibraryModel {
    static let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let drive = work.appendingPathComponent("drive_c")
    static let output = work.appendingPathComponent("out")
}
enum BCDFormat {
    static func fileStamp(_ date: Date, seconds: Bool) -> String { "2026-12-27_12-34" }
}
enum LibraryError: Error { case message(String) }
struct AutoTuneText {
    func deckText(_ zh: String, _ en: String) -> String { en }
}
struct LogStore {
    static let shared = LogStore()
    func log(_ text: String) {}
}

func check(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL: " + message); exit(1) }
}

let fm = FileManager.default
let output = LibraryModel.output
try fm.createDirectory(at: output, withIntermediateDirectories: true)
let first = "users/Test/Documents/slot.sav"
let second = "users/Test/Saved Games/进度.sav"
let empty = "users/Test/AppData/LocalLow/empty.sav"
let large = "users/Test/Documents/large.sav"
func file(_ name: String) -> URL { LibraryModel.drive.appendingPathComponent(name) }
for name in [first, second, empty, large, "users/Test/Documents/CaChe/ignored", "users/Test/AppData/Local/Steam/ignored"] {
    try fm.createDirectory(at: file(name).deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(name.utf8).write(to: file(name))
}
try Data().write(to: file(empty))
let sparse = try FileHandle(forWritingTo: file(large))
try sparse.truncate(atOffset: UInt64(SaveBackup.maxFile + 1))
try sparse.close()
try fm.createSymbolicLink(at: file("users/Test/Documents/linked"), withDestinationURL: file(first))

// Both UI callers may export into an initially empty directory in the same minute.
for round in 0..<24 {
    async let a = SaveBackup.backup()
    async let b = SaveBackup.backup()
    let (left, right) = try await (a, b)
    check(left.url != right.url, "simultaneous shares must have distinct URLs")
    let (discard, keep) = round.isMultiple(of: 2) ? (left.url, right.url) : (right.url, left.url)
    let bytes = try Data(contentsOf: discard)
    try fm.removeItem(at: discard)
    check(try Data(contentsOf: keep) == bytes, "discarding one share must preserve the other")
    try fm.removeItem(at: keep)
    check(try fm.contentsOfDirectory(atPath: output.path).isEmpty, "no unclaimed files")
}
print("PASS: simultaneous exports and independent share cleanup")

try await checkSharing()
print("PASS: Settings share, cancel, teardown, late delivery and URL reuse")

try await checkGameSharing()
print("PASS: game options, late backup, sheet teardown, URL reuse and text report")

let prior = try SaveBackup.backup()
check(prior.url.lastPathComponent == "GLaDiOS-saves-2026-12-27_12-34.zip", "minute stamp")
check(prior.files == 3 && prior.leftOut == 1, "only the oversized file counts as left out")
let original = try Data(contentsOf: prior.url)

// A zero-byte file is a save. An empty selection cannot be restored.
try fm.moveItem(at: file("users"), to: file("prior-users"))
let kept = try fm.contentsOfDirectory(atPath: output.path).sorted()
try fm.createDirectory(at: file("users"), withIntermediateDirectories: true)
for scenario in ["empty", "cache only", "all oversized"] {
    if scenario == "cache only" {
        try fm.createDirectory(at: file("users/Test/Documents/Cache"), withIntermediateDirectories: true)
        try Data([1]).write(to: file("users/Test/Documents/Cache/ignored"))
    } else if scenario == "all oversized" {
        try Data().write(to: file(large))
        let handle = try FileHandle(forWritingTo: file(large))
        try handle.truncate(atOffset: UInt64(SaveBackup.maxFile + 1))
        try handle.close()
    }
    do {
        _ = try SaveBackup.backup()
        check(false, "published an empty archive for " + scenario)
    } catch LibraryError.message(let reason) {
        check(!reason.isEmpty, "missing explanation for " + scenario)
    }
    check(try fm.contentsOfDirectory(atPath: output.path).sorted() == kept, "no partial or empty export")
    check(try Data(contentsOf: prior.url) == original, "old backup unchanged")
}
try Data().write(to: file(first))
let zero = try SaveBackup.backup()
check(zero.files == 1 && zero.leftOut == 1, "one empty file and one oversized file")
try fm.removeItem(at: file(first))
check(try SaveBackup.restore(from: zero.url) == 1, "zero-byte save restored")
check(try Data(contentsOf: file(first)).isEmpty, "zero-byte payload preserved")
try fm.removeItem(at: zero.url)
try fm.moveItem(at: file("users"), to: file("test-users"))
try fm.moveItem(at: file("prior-users"), to: file("users"))
print("PASS: no empty shares, cleanup, retry with a zero-byte save")

// The second root is visited after Documents, so a partial zip has already been written.
try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file(second).path)
check((try? Data(contentsOf: file(second))) == nil, "run as a user who cannot read mode 000")
do {
    let result = try SaveBackup.backup()
    check(false, "unreadable file returned success (files=\(result.files), leftOut=\(result.leftOut))")
} catch {
    check((error as? CocoaError)?.code == .fileReadNoPermission, "propagate the file read error")
}
check(try fm.contentsOfDirectory(atPath: output.path) == [prior.url.lastPathComponent], "no partial output")
check(try Data(contentsOf: prior.url) == original, "failure preserved the previous backup")

try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(second).path)
let changed = Data("updated".utf8)
try changed.write(to: file(first))
let retry = try SaveBackup.backup()
check(retry.url != prior.url && retry.url.pathExtension == "zip", "same-minute retry gets its own zip")
check(try Data(contentsOf: prior.url) == original, "retry preserved the previous backup")
check(retry.files == 3 && retry.leftOut == 1, "retry counts")
let archive = try SaveZipReader(url: retry.url)
check(Set(archive.entries.map { $0.name }) == [first, second, empty], "filtered paths")
for name in [first, second, empty] { try fm.removeItem(at: file(name)) }
check(try SaveBackup.restore(from: retry.url) == 3, "restore count")
check(try Data(contentsOf: file(first)) == changed, "retry backed up the changed file")
check(try Data(contentsOf: file(second)) == Data(second.utf8), "previously unreadable save")
check(try Data(contentsOf: file(empty)).isEmpty, "empty save")

// Missing optional roots are normal. An unreadable directory in a selected
// tree must fail the whole backup, even after other roots have been written.
let nested = "users/玩家🌍/Saved Games/嵌套 #1/Cafe\u{301} 100%/进度🧩.sav"
try fm.createDirectory(at: file(nested).deletingLastPathComponent(), withIntermediateDirectories: true)
try Data(nested.utf8).write(to: file(nested))
let existing = try fm.contentsOfDirectory(atPath: output.path).sorted()
for folder in ["users", "users/Test", "users/Test/Saved Games", "users/Test/AppData",
               "users/Test/AppData/LocalLow", "users/玩家🌍/Saved Games/嵌套 #1"] {
    let path = file(folder).path
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
    check((try? fm.contentsOfDirectory(atPath: path)) == nil, "directory must be unreadable")
    do {
        _ = try SaveBackup.backup()
        check(false, "returned success for unreadable directory " + folder)
    } catch {
        check((error as? CocoaError)?.code == .fileReadNoPermission, "directory read error")
    }
    check(try fm.contentsOfDirectory(atPath: output.path).sorted() == existing, "no partial zip")
    check(try Data(contentsOf: prior.url) == original, "old archive preserved")
}

let cache = file("users/Test/Documents/CaChe").path
try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cache)
defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cache) }
for (link, target) in [("users/Alias", "users/Test"), ("users/玩家🌍/AppData", "users/Test/AppData"),
                       ("users/Test/AppData/Roaming", "users/Test/Documents"),
                       ("users/Test/Documents/LinkFolder", "users/Test/Saved Games")] {
    try fm.createSymbolicLink(at: file(link), withDestinationURL: file(target))
}
let resumed = try SaveBackup.backup()
let saved = try SaveZipReader(url: resumed.url)
check(resumed.files == 4 && resumed.leftOut == 1, "retry ignores cache trees and directory links")
check(Set(saved.entries.map { $0.name }) == [first, second, empty, nested], "relative Unicode paths")
try fm.removeItem(at: file(nested))
check(try SaveBackup.restore(from: resumed.url) == 4, "directory retry restore count")
check(try Data(contentsOf: file(nested)) == Data(nested.utf8), "nested save restored")
print("PASS: directory errors, optional roots, skipped trees, Unicode paths and retry")

print("PASS: save backup failure, preservation, retry, filters and restore")

// A configured root can redirect to a separate profile on the same drive.
// Keep the Windows path in the ZIP, ignoring links inside the selected folder.
let profile = file("users/Redirected")
let documents = profile.appendingPathComponent("Documents")
let physical = file("Profiles/D/only.sav")
let logical = "users/Redirected/Documents/only.sav"
let only = Data("independent progress".utf8)
try fm.createDirectory(at: profile, withIntermediateDirectories: true)
try fm.createDirectory(at: physical.deletingLastPathComponent(), withIntermediateDirectories: true)
try only.write(to: physical)
try fm.createSymbolicLink(atPath: documents.path, withDestinationPath: "../../Profiles/D")
try fm.createSymbolicLink(at: file("Profiles/D/Inside"), withDestinationURL: file("users/Test/Documents"))
let linked = try SaveBackup.backup()
let linkedZip = try SaveZipReader(url: linked.url)
check(linked.files == 5 && linked.leftOut == 1, "include the independent root once")
check(Set(linkedZip.entries.map { $0.name }) == [first, second, empty, nested, logical], "logical root name")
let entry = linkedZip.entries.first { $0.name == logical }
check(try entry.map { try linkedZip.extract($0) } == only, "redirected file bytes")

// A configured link outside drive_c must not publish a partial success.
try fm.removeItem(at: documents)
let sibling = LibraryModel.work.appendingPathComponent("drive_c-other")
try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
try fm.createSymbolicLink(at: documents, withDestinationURL: sibling)
let protectedNames = try fm.contentsOfDirectory(atPath: output.path).sorted()
do {
    _ = try SaveBackup.backup()
    check(false, "accepted a root outside drive_c")
} catch {
    check((error as? CocoaError)?.code == .fileReadNoPermission, "invalid root must report failure")
}
check(try fm.contentsOfDirectory(atPath: output.path).sorted() == protectedNames, "failed link cleanup")
try fm.removeItem(at: documents)
try fm.createSymbolicLink(atPath: documents.path, withDestinationPath: "../../Profiles/D")
let recovered = try SaveBackup.backup()
check(try Data(contentsOf: recovered.url) == Data(contentsOf: linked.url), "redirected root retry")
print("PASS: independent redirected roots, logical names, boundary and retry")

// One small archive with real central-directory entries, no tree of 65,535 source files.
let limitURL = LibraryModel.work.appendingPathComponent("limit.zip")
let writer = try SaveZipWriter(url: limitURL)
for i in 1...65_535 {
    try writer.add(name: "users/Test/Documents/\(i)", data: Data())
}
let end = writer.offset
do {
    try writer.add(name: "users/Test/Documents/extra", data: Data())
    check(false, "accepted more than 65,535 entries")
} catch {
    check(writer.count == 65_535 && writer.offset == end, "rejected entry changed the archive")
}
try writer.finish()
let full = try SaveZipReader(url: limitURL)
check(full.entries.count == 65_535, "ZIP64 count")
check(full.entries.last?.name == "users/Test/Documents/65535", "last save retained")
print("PASS: ZIP64 count marker, last save retained and extra entry rejected")

// The activity can outlive the sheet binding. Hold the actual completion
// separately to replay late and repeated delivery after another export.
@propertyWrapper final class State<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
@MainActor protocol UIViewControllerRepresentable {
    typealias Context = Void
}
@MainActor final class UIActivityViewController {
    let items: [URL]
    var text: String?
    init(activityItems: [Any], applicationActivities: [Any]?) {
        items = activityItems.compactMap { $0 as? URL }
        text = activityItems.first as? String
    }
    var completionWithItemsHandler: ((String?, Bool, [Any]?, Error?) -> Void)?
    init(activityItems: [URL], applicationActivities: [Any]?) { items = activityItems }
}
@MainActor private final class ShareBackend {
    var savesBusy = false
    var pending = [(URL?) -> Void]()
    var removed = [URL]()
    var signal: CheckedContinuation<Void, Never>?
    func backupSaves(_ done: @escaping (URL?) -> Void) { pending.append(done) }
    func discardBackup(_ url: URL) {
        removed.append(url)
        Storage.discardBackup(url)
        signal?.resume()
        signal = nil
    }
    func waitForDiscard(_ action: () -> Void) async {
        await withCheckedContinuation { signal = $0; action() }
    }
}

@MainActor private func checkSharing() async throws {
    let page = SettingsHost(), backend = page.backend
    backend.savesBusy = true
    page.tap()
    check(backend.pending.isEmpty, "busy backend ignores a stale tap")
    backend.savesBusy = false
    page.tap()
    page.tap()
    check(backend.pending.count == 1, "repeated taps before delivery start only one export")
    backend.pending.removeFirst()(nil)
    check(page.backup == nil && backend.removed.isEmpty, "failed backup publishes nothing")
    for success in [false, true] {
        page.tap()
        let url = try SaveBackup.backup().url
        let other = try SaveBackup.backup().url
        let data = try Data(contentsOf: other)
        backend.pending.removeFirst()(url)
        let share = page.backup!
        let sheet = page.sheet(share)
        let controller = sheet.makeUIViewController(context: ())
        let coordinator = sheet.makeCoordinator()
        page.tap()
        check(backend.pending.isEmpty, "do not replace an active sheet")
        let finish = controller.completionWithItemsHandler!
        page.backup = nil
        check(controller.items == [url], "only this export enters the activity")
        check(try Data(contentsOf: url) == data, "binding cleared before activity completion")
        let n = backend.removed.count
        await backend.waitForDiscard { finish(nil, success, nil, nil) }
        check(backend.removed.count == n + 1 && backend.removed.last == url, "one discard per activity")
        check(!fm.fileExists(atPath: url.path), "finished or cancelled export removed")
        check(try Data(contentsOf: other) == data, "parallel export preserved")

        let next = try SaveBackup.backup().url
        check(next == url, "next export reuses the minute stamp")
        page.tap()
        backend.pending.removeFirst()(next)
        BCDShareSheet.dismantleUIViewController(controller, coordinator: coordinator)
        check(try Data(contentsOf: next) == data, "late close cannot remove the next export")
        await backend.waitForDiscard { page.backup = nil }
        check(backend.removed.count == n + 2, "abandoned presentation releases its archive")

        // UIKit may skip the activity completion for an interactive dismissal.
        // Keep the controller and sheet alive while the host dismantles them.
        page.tap()
        let swipe = try SaveBackup.backup().url
        backend.pending.removeFirst()(swipe)
        let interactive = page.sheet(page.backup!)
        let activity = interactive.makeUIViewController(context: ())
        let owner = interactive.makeCoordinator()
        page.backup = nil
        check(try Data(contentsOf: swipe) == data, "swipe in progress")
        BCDShareSheet.dismantleUIViewController(activity, coordinator: owner)
        check(!fm.fileExists(atPath: swipe.path), "swipe cleanup without activity completion")
        BCDShareSheet.dismantleUIViewController(activity, coordinator: owner)
        check(backend.removed.count == n + 3, "repeated dismantle is harmless")

        let logs = BCDShareSheet(items: [other])
        check(logs.makeCoordinator() == nil && logs.makeUIViewController(context: ()).completionWithItemsHandler == nil,
              "log sharing installs no cleanup")
        try fm.removeItem(at: other)
    }

    page.tap()
    page.leave()
    let abandoned = try SaveBackup.backup().url
    backend.pending.removeFirst()(abandoned)
    check(page.backup == nil && !fm.fileExists(atPath: abandoned.path), "late delivery to a closed page")

    page.tap()
    page.leave()
    page.tap()
    let late = try SaveBackup.backup().url, current = try SaveBackup.backup().url
    backend.pending.removeLast()(current)
    backend.pending.removeFirst()(late)
    check(page.backup?.url == current && !fm.fileExists(atPath: late.path), "late result after leaving")
    check(try SaveZipReader(url: current).entries.count == 3, "current export remains readable")
    page.backup?.finish()
    check(try fm.contentsOfDirectory(atPath: output.path).isEmpty, "no ZIP left after sharing")
    check(try Data(contentsOf: file(first)) == Data(first.utf8), "original save preserved")
}

private struct Game { var id = 1 }

@MainActor private final class GameWorker {
    var deliver: (() -> URL?)?
    func backUpSaves() async throws -> (file: URL, summary: String) {
        guard let url = deliver?() else { throw CancellationError() }
        return (url, "OK")
    }
    func tuningReport(for game: Game) -> String? { file(first).path }
}

@MainActor private final class GameModel {
    let backend: GameWorker? = GameWorker()
    var game: Game? = Game()
    var settingsShown = true
    var messages = [String: String]()
    var busy = Set<String>()
    var jobs = [Task<Void, Never>]()
}

@MainActor private extension GameHost {
    // Retain the job handle so the test can await delivery without sleeps.
    func Task(_ action: @escaping @MainActor () async -> Void) {
        model.jobs.append(_Concurrency.Task { await action() })
    }

    func deliver(_ url: URL?, during: @escaping () -> Void = {}) async {
        model.backend?.deliver = { during(); return url }
        backUp()
        backUp()
        check(model.jobs.count == 1, "one packing job for two taps")
        await model.jobs.removeFirst().value
        model.backend?.deliver = nil
        check(backupRequest == nil && model.busy.isEmpty, "request released")
    }
}

@MainActor private func checkGameSharing() async throws {
    for event in ["move", "leave", "close", "missing", "import", "report"] {
        let page = GameHost()
        let url = try SaveBackup.backup().url
        await page.deliver(url) {
            switch event {
            case "move": page.move()
            case "leave": page.leave()
            case "close": page.model.settingsShown = false
            case "missing": page.model.game = nil
            case "import": page.importing = true
            default: page.report()
            }
        }
        check(!fm.fileExists(atPath: url.path), "discard late result after " + event)
        if event == "report" {
            let report = page.sheet(page.sharing!) as! BCDGameShareSheet
            let controller = report.makeUIViewController(context: ())
            check(controller.text == file(first).path && controller.completionWithItemsHandler == nil,
                  "a report is always plain text, even if it names a real file")
            let dismiss = page.dismissal()
            page.sharing = nil
            dismiss()
            check(try Data(contentsOf: file(first)) == Data(first.utf8), "report cannot remove a save")
        } else {
            check(page.sharing == nil, "no presentation after " + event)
        }
    }

    let page = GameHost()
    await page.deliver(nil)
    check(page.sharing == nil, "failed backup does not share")
    let url = try SaveBackup.backup().url
    await page.deliver(url)
    let dismiss = page.dismissal()
    let sheet = page.sheet(page.sharing!) as! BCDShareSheet
    let controller = sheet.makeUIViewController(context: ())
    let owner = sheet.makeCoordinator()
    page.sharing = nil
    check(controller.items == [url] && owner != nil, "share only this game export")
    check(try SaveZipReader(url: url).entries.count == 3, "archive readable until dismissal")
    BCDShareSheet.dismantleUIViewController(controller, coordinator: owner)
    check(!fm.fileExists(atPath: url.path), "swipe without UIKit completion")

    let next = try SaveBackup.backup().url
    check(next == url, "minute name reused")
    await page.deliver(next)
    dismiss()
    BCDShareSheet.dismantleUIViewController(controller, coordinator: owner)
    check(try SaveZipReader(url: next).entries.count == 3, "old teardown cannot delete a new share")
    let close = page.dismissal()
    page.sharing = nil
    close()
    check(!fm.fileExists(atPath: next.path), "dismissal also releases the export")
}
