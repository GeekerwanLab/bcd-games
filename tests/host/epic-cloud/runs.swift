// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Host adapters for BCDEpicCloud. All files live under the test runner's temporary directory.
// Requests go straight to a dictionary. The real manifest, download, scan and record store are used.
// Modified 2026-12-27 for GLaDiOS. Match the encodable install record used by the controller.
import Foundation

func require(_ ok: Bool, _ context: String = #function, line: Int = #line) {
    if !ok {
        print("FAIL: \(context) (line \(line))")
        exit(1)
    }
}

struct LibraryEntry { var id = UUID(); var enabled = true }
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    static var drive: URL { BCDEpic.folder.appendingPathComponent("drive") }
    var entries = [LibraryEntry()]
    var current: Int?
}
struct BCDEpicInstallRecord: Encodable {
    var entryID: UUID?
    var title = "Fixture", namespace = "sample", catalogItemId = "item", root = "drive"
    var hostFolder: URL?
}
enum BCDEpicInstall { static func driveName(_ root: String) -> String? { nil } }
enum ExternalDrives { static func isConnected(_ name: String) -> Bool { true } }
struct SteamCloudPaths {
    var url: URL
    static func userFolder(drive: URL) -> Self? { Self(url: drive.appendingPathComponent("user")) }
}
final class BCDContentQueue {
    static let shared = BCDContentQueue()
    func job(_ app: String) -> Int? { nil }
}
func wine_process_is_running() -> Int { 0 }
func wineserver_is_running() -> Int { 0 }
enum BCDEpicError: Error { case badReply(String) }
enum BCDEpicLog {
    static func app(_ name: String) -> String { name }
    static func reason(_ error: Error) -> String { "fixture" }
    static func write(_ text: String) {}
}
enum BCDEpicCatalog {
    static func validAppName(_ name: String) -> Bool { name == "Sample" }
    static func validNamespace(_ name: String) -> Bool { name == "sample" }
    static func validCatalogID(_ id: String) -> Bool { id == "item" }
    static func bulkURL(namespace: String, ids: [String]) -> String { ids[0] }
    static func accountKey(_ id: String) -> String { "fixture-" + id }
}
@MainActor final class BCDEpic {
    static let shared = BCDEpic()
    // Resolve the existing scratch root once, as LibraryModel does for the drive.
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
    static func flag(_ name: String, entry: LibraryEntry, fallback: Bool) -> Bool {
        name == "BCD_EPIC_CLOUD" ? entry.enabled : false
    }
    let api = BCDEpicAPI()
    var installs = [String: BCDEpicInstallRecord]()
    var signedIn = true
    var session: BCDEpic { self }
    var accountID: String? = "player"
    func current() async -> BCDEpic? { self }
    func key(_ app: String) -> String { app }
}

final class BCDEpicAPI {
    var transport: BCDEpicAPI { self }
    var files = [String: Data]()
    var calls = [String]()
    var intercept: ((String) async throws -> Void)?
    @MainActor func hit(_ stage: String) async throws {
        calls.append(stage)
        try await intercept?(stage)
    }
    @MainActor func get(_ item: String) async throws -> (status: Int, data: Data) {
        try await hit("catalog")
        let rules = ["CloudSaveFolder": ["value": "{InstallDir}/Saves"]]
        return (200, try JSONSerialization.data(withJSONObject: [item: ["customAttributes": rules]]))
    }
    @MainActor func send(_ request: URLRequest) async throws -> (status: Int, data: Data) {
        if let url = request.url, url.host == "memory.invalid" {
            let key = String(url.path.dropFirst())
            try await hit(key.hasSuffix(".chunk") ? "chunk" : "manifest")
            return (200, files[key]!)
        }
        require(request.httpMethod == "GET", "Unexpected upload")
        try await hit("list")
        var objects = [String: [String: String]]()
        for key in files.keys { objects[key] = ["readLink": "https://memory.invalid/" + key] }
        return (200, try JSONSerialization.data(withJSONObject: ["files": objects]))
    }
}

@main @MainActor enum Runs {
    static let app = "Sample"
    static let cloud = BCDEpicCloud.shared
    static let epic = BCDEpic.shared
    static let api = epic.api
    static var slot: URL { LibraryModel.drive.appendingPathComponent("sample/Saves/save.dat") }
    static var record: BCDEpicCloudRecord? { BCDEpicCloudStore.load(BCDEpicCloud.storeURL)[app] }

    static func reset() throws {
        require(!cloud.isBusy)
        cloud.forget(app)
        api.calls = []
        api.intercept = nil
        LibraryModel.shared.entries = [LibraryEntry()]
        let folder = slot.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: slot.path) { try FileManager.default.removeItem(at: slot) }
        epic.installs[app] = BCDEpicInstallRecord(entryID: LibraryModel.shared.entries[0].id, hostFolder: folder.deletingLastPathComponent())
    }

    // The replacement check runs while the first one still owns its suspended request.
    // Reuse even the entry ID and folder, as matching metadata cannot identify a run.
    static func reinstall(at point: String, fail: Bool) async throws {
        try reset()
        let local = Data("new install".utf8)
        var intercepted = false
        api.intercept = { stage in
            guard stage == point else { return }
            api.intercept = nil
            intercepted = true
            cloud.forget(app)
            try local.write(to: slot)
            await cloud.check(app)
            require(cloud.state(app).verdict == .conflict, "Replacement check skipped at \(point)")
            if fail { throw EpicContentError.httpStatus(503) }
        }
        await cloud.check(app)
        let after = try Data(contentsOf: slot)
        let state = cloud.state(app)
        require(intercepted && !cloud.isBusy && after == local, "Stale write at \(point)")
        require(state.phase == .ready && state.verdict == .conflict && !state.differences.isEmpty)
        require(record?.config != nil && record?.baseline == nil)
        require(!FileManager.default.fileExists(atPath: BCDEpicCloud.backupsRoot.path))
    }

    // Hold two list calls. Completing the old task must not release its replacement's busy flag.
    static func overlap() async throws {
        try reset()
        let (waiting, signal) = AsyncStream<Void>.makeStream()
        var held = [CheckedContinuation<Void, Never>]()
        api.intercept = { stage in
            guard stage == "list" else { return }
            await withCheckedContinuation { continuation in
                held.append(continuation)
                signal.yield()
            }
        }
        var next = waiting.makeAsyncIterator()
        let first = Task { await cloud.check(app) }
        _ = await next.next()
        cloud.forget(app)
        let replacement = Task { await cloud.check(app) }
        _ = await next.next()
        held[0].resume()
        await first.value
        require(cloud.isSyncing(app) && cloud.state(app).phase == .checking)
        held[1].resume()
        await replacement.value
        signal.finish()
        require(!cloud.isBusy && cloud.state(app).verdict == .inSync)
    }

    static func changeDirectory() async throws {
        try reset()
        api.intercept = { stage in
            if stage == "chunk" {
                epic.installs[app]?.hostFolder = LibraryModel.drive.appendingPathComponent("moved")
            }
        }
        await cloud.resolve(app, useCloud: true)
        require(api.calls.last == "chunk" && record?.baseline == nil && cloud.state(app).phase == .idle)
        require(!FileManager.default.fileExists(atPath: slot.path))
    }

    // Nothing about the account or installation changes. The player saves during the request.
    static func localEdits(_ cloudBytes: Data) async throws {
        try reset()
        let alternate = slot.deletingLastPathComponent().appendingPathComponent("SAVE.DAT")
        let first = Data("first".utf8), newer = Data("later".utf8)
        api.intercept = { if $0 == "list" { try first.write(to: alternate) } }
        await cloud.check(app)
        require((try? Data(contentsOf: alternate)) == first && record?.baseline == nil, "New save overwritten")
        api.intercept = nil
        await cloud.check(app, automatic: false)
        require(cloud.state(app).verdict == .conflict)

        api.intercept = { if $0 == "chunk" { try newer.write(to: alternate, options: .atomic) } }
        await cloud.resolve(app, useCloud: true)
        require((try? Data(contentsOf: alternate)) == newer && record?.baseline == nil, "Late edit overwritten")
        api.intercept = nil
        await cloud.check(app, automatic: false)
        api.intercept = { if $0 == "list" { try FileManager.default.removeItem(at: alternate) } }
        await cloud.resolve(app, useCloud: true)
        require(!FileManager.default.fileExists(atPath: slot.path) && !FileManager.default.fileExists(atPath: alternate.path))
        require(record?.baseline == nil && !cloud.isBusy && !FileManager.default.fileExists(atPath: BCDEpicCloud.backupsRoot.path))

        try newer.write(to: slot)
        api.intercept = nil
        await cloud.check(app, automatic: false)
        await cloud.resolve(app, useCloud: true)
        require((try? Data(contentsOf: slot)) == cloudBytes && record?.baseline?.device["save.dat"] != nil)
        require(cloud.state(app).backedUp == 1 && cloud.state(app).verdict == .inSync)
    }

    static func main() async throws {
        let bytes = Data("cloud".utf8)
        let package = try EpicSaveWriter.package(files: [.init(path: "save.dat", data: bytes)], appName: app,
                                                 accountID: "player", saveFolder: "{InstallDir}/Saves",
                                                 date: Date(timeIntervalSince1970: 1_700_000_000), guid: { [0, 0, 0, 1] })
        for item in package.uploads { api.files["memory/" + item.path] = item.data }
        for stage in ["catalog", "list", "manifest", "chunk"] {
            try await reinstall(at: stage, fail: false)
            try await reinstall(at: stage, fail: true)
        }
        print("PASS: reinstallation starts a new check and ignores stale success and failure")
        try await overlap()
        try await changeDirectory()
        print("PASS: only the current installation may finish a sync or clear its busy flag")

        try reset()
        api.intercept = { stage in
            if stage == "catalog" { cloud.accountChanged() }
        }
        await cloud.check(app)
        require(api.calls == ["catalog"] && record == nil && cloud.state(app).phase == .idle)
        print("PASS: account changes discard late catalog replies")

        try reset()
        LibraryModel.shared.entries[0].enabled = false
        await cloud.check(app)
        require(api.calls.isEmpty && record == nil && cloud.state(app).phase == .idle)
        LibraryModel.shared.entries[0].enabled = true
        api.intercept = { stage in
            if stage == "chunk" {
                LibraryModel.shared.entries[0].enabled = false
            }
        }
        await cloud.syncNow(app)
        require(api.calls.last == "chunk" && record?.baseline == nil && cloud.state(app).phase == .idle)
        require(!FileManager.default.fileExists(atPath: slot.path))
        print("PASS: disabled games do no work, stopping a transfer prevents its write")

        try reset()
        api.intercept = { stage in
            if stage == "chunk" { throw EpicContentError.httpStatus(503) }
        }
        await cloud.check(app)
        guard case .failed = cloud.state(app).phase else { require(false, "Missing failure"); return }
        require(record?.baseline == nil && !cloud.isSyncing(app))
        api.intercept = nil
        await cloud.syncNow(app)
        let restored = try Data(contentsOf: slot)
        require(restored == bytes && cloud.state(app).verdict == .inSync && cloud.state(app).received == 1)
        require(record?.baseline?.device["save.dat"] != nil && record?.baseline?.device == record?.baseline?.cloud)
        print("PASS: retry saves the correct bytes and common record")
        try await localEdits(bytes)
        print("PASS: local creates, edits and deletions interrupt stale downloads; a fresh choice still restores")
    }
}
