// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Modified 2026-12-27 for GLaDiOS. Exercise one-sided conflicts and explicit recovery.
// Run with python3 tests/host/check-epic-cloud-folder.py --require-swift

// Modified 2026-12-27 for GLaDiOS. Match the encodable install record used by the controller.
import Compression
import CryptoKit
import Darwin
import Foundation
import zlib

enum LibraryModel {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        .resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    static let drive = root.appendingPathComponent("drive_c", isDirectory: true)
    static let shared = (current: Optional<Int>.none, entries: [LibraryEntry()])
}
struct LibraryEntry { let id = "entry" }
enum SteamCloudPaths { static var fixtureUser = "Absent" }
enum LibraryError: Error { case message(String) }
enum BCDFormat { static func fileStamp(_ date: Date, seconds: Bool) -> String { "fixture" } }
struct AutoTuneText {
    func deckText(_ zh: String, _ en: String) -> String { en }
}
struct LogStore {
    static let shared = LogStore()
    func log(_ message: String) {}
}
func wine_process_is_running() -> Int { 0 }
func wineserver_is_running() -> Int { 0 }
enum ExternalDrives { static func isConnected(_ drive: String) -> Bool { true } }
struct BCDContentQueue {
    static let shared = BCDContentQueue()
    func job(_ key: String) -> Int? { nil }
}
enum BCDEpicInstall { static func driveName(_ root: String) -> String? { nil } }
struct BCDEpicInstallRecord: Encodable {
    let entryID: String? = "entry"
    let root = "install", title = "Game", namespace = "space", catalogItemId = "item"
    let hostFolder: URL? = LibraryModel.drive.appendingPathComponent("install")
}
enum BCDEpicLog {
    static func app(_ name: String) -> String { name }
    static func write(_ text: String) {}
    static func reason(_ error: Error) -> String { String(describing: error) }
}
enum BCDEpicError: Error { case badReply(String) }
enum BCDEpicCatalog {
    static func validAppName(_ name: String) -> Bool {
        name == "Fixture" || (name.hasPrefix("Game") && Int(name.dropFirst(4)) != nil)
    }
    static func validNamespace(_ name: String) -> Bool { true }
    static func validCatalogID(_ id: String) -> Bool { true }
    static func accountKey(_ account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func bulkURL(namespace: String, ids: [String]) -> String { ids[0] }
}
@MainActor struct BCDEpic {
    static let shared = BCDEpic()
    static let folder = LibraryModel.root.appendingPathComponent("store")
    let signedIn = true, installs = ["Fixture": BCDEpicInstallRecord()]
    let api = API(), session = Session()
    func key(_ app: String) -> String { app }
    static func flag(_ name: String, entry: LibraryEntry, fallback: Bool) -> Bool {
        name == "BCD_EPIC_CLOUD" || Checks.automaticUpload
    }
    struct Session {
        let accountID: String? = "fixture"
        @MainActor func current() async -> Session? {
            Checks.sessions += 1
            await Checks.hit("session\(Checks.sessions)")
            return self
        }
    }
    struct API {
        struct Reply { let data: Data }
        @MainActor func get(_ item: String) async throws -> Reply {
            let attributes = ["CloudSaveFolder": ["value": Checks.rule]]
            return Reply(data: try JSONSerialization.data(withJSONObject: [item: ["customAttributes": attributes]]))
        }
    }
}

@MainActor struct BCDEpicCloudHTTP: EpicCloudTransport {
    let api: BCDEpic.API
    let accountID: String
    func list(app: String) async throws -> [EpicCloudObject] {
        Checks.lists += 1
        await Checks.hit("list")
        if Checks.rejectList { throw EpicContentError.httpStatus(503) }
        return Checks.files.keys.map { EpicCloudObject(path: $0) }
    }
    func read(_ object: EpicCloudObject) async throws -> Data {
        if object.path.hasSuffix(".chunk") { Checks.chunks += 1 }
        await Checks.hit(object.path.hasSuffix(".chunk") ? "chunk" : "manifest")
        return Checks.files[object.path]!
    }
    func writeTargets(app: String, paths: [String]) async throws -> [EpicCloudObject] {
        Checks.targets += 1
        await Checks.hit("targets")
        return paths.map { EpicCloudObject(path: $0) }
    }
    func write(_ object: EpicCloudObject, data: Data) async throws {
        Checks.files["memory/" + object.path] = data
        Checks.writes += 1
        await Checks.hit(object.path.hasSuffix(".chunk") ? "sentChunk" : "sentManifest")
    }
}

@main @MainActor enum Checks {
    static let app = "Fixture", fm = FileManager.default, drive = LibraryModel.drive
    static let alpha = drive.appendingPathComponent("users/Alpha")
    static let beta = drive.appendingPathComponent("users/Beta")
    static let slot = "Documents/Slot/save.dat"
    static var archive: URL!
    static var files: [String: Data] = [:]
    static var rule = "{UserDir}/Slot", event = ""
    static var sessions = 0, writes = 0, count = 0, lists = 0
    static var chunks = 0, targets = 0
    static var automaticUpload = true, rejectList = false

    static func check(_ ok: Bool, _ detail: String = "", line: Int = #line) {
        if !ok {
            print("FAIL: Epic folder case \(count) at line \(line) \(detail)")
            exit(1)
        }
    }

    static func put(_ text: String, _ file: URL) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    static func hit(_ point: String) async {
        guard event == point else { return }
        event = ""
        let restored = try! await BCDGamePageLive().restoreSaves(from: archive)
        check(restored == 2)
    }

    static func prepare(_ point: String, user: String = "Absent", install: Bool = false, folder: String = "{UserDir}/Slot") throws {
        try? fm.removeItem(at: drive)
        try? fm.removeItem(at: BCDEpic.folder)
        let data = alpha.appendingPathComponent("AppData")
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_400_000_000)], ofItemAtPath: data.path)
        SteamCloudPaths.fixtureUser = user
        check(SteamCloudPaths.userFolder(drive: drive)?.url.lastPathComponent == "Alpha")
        rule = install ? "{InstallDir}/Slot" : folder
        let package = try EpicSaveWriter.package(files: [.init(path: "save.dat", data: Data("NET".utf8))],
                                                 appName: app, accountID: "fixture", saveFolder: rule,
                                                 date: Date(timeIntervalSince1970: 1_700_000_000))
        files = Dictionary(uniqueKeysWithValues: package.uploads.map { ("memory/" + $0.path, $0.data) })
        event = point
        sessions = 0
        writes = 0
        lists = 0
        chunks = 0
        targets = 0
        automaticUpload = true
        count += 1
    }

    static var record: BCDEpicCloudRecord? { BCDEpicCloudStore.load(BCDEpicCloud.storeURL)[app] }

    static func download(_ point: String, _ action: String, user: String = "Absent", install: Bool = false) async throws {
        try prepare(point, user: user, install: install)
        let cloud = BCDEpicCloud.open()
        switch action {
        case "auto": await cloud.check(app)
        case "sync": await cloud.syncNow(app)
        default: await cloud.resolve(app, useCloud: true)
        }
        let same = user == "Alpha" || install
        let original = install ? drive.appendingPathComponent("install/Slot/save.dat") : alpha.appendingPathComponent(slot)
        let contents = try? String(contentsOf: original, encoding: .utf8)
        let restored = try String(contentsOf: beta.appendingPathComponent(slot), encoding: .utf8)
        check(event.isEmpty && !cloud.isBusy && restored == "RESTORED")
        check(SteamCloudPaths.userFolder(drive: drive)?.url.lastPathComponent == (user == "Alpha" ? "Alpha" : "Beta"))
        check(contents == (same || point == "session4" ? "NET" : nil), "\(action) at \(point)")
        check(cloud.state(app).phase == (same ? .ready : .idle))
        check((record?.baseline != nil) == same)
        let retry = BCDEpicCloud.open()
        await retry.check(app)
        check(retry.state(app).verdict == (same ? .inSync : .conflict) && writes == 0)
    }

    static func previousSync(legacy: Bool) async throws {
        try prepare("")
        await BCDEpicCloud.open().check(app)
        let original = record!
        check(original.baseline != nil)
        if legacy {
            let old = BCDEpicCloudRecord(account: original.account, config: original.config, baseline: original.baseline)
            BCDEpicCloudStore.save([app: old], to: BCDEpicCloud.storeURL)
        }
        event = "list"
        await BCDEpicCloud.open().check(app)
        check(event.isEmpty)
        let retry = BCDEpicCloud.open()
        await retry.check(app)
        check(retry.state(app).verdict == .conflict && writes == 0)
        if !legacy { check(record == original) }
    }

    static func upload(_ point: String, expected: Int, user: String = "Absent") async throws {
        try prepare(point, user: user)
        try put("LOCAL", alpha.appendingPathComponent(slot))
        let cloud = BCDEpicCloud.open()
        await cloud.resolve(app, useCloud: false)
        check(event.isEmpty && !cloud.isBusy && writes == expected, point)
        check((record?.baseline != nil) == (user == "Alpha"))
        check(cloud.state(app).phase == (user == "Alpha" ? .ready : .idle))
    }

    static func localChange(legacy: Bool) async throws {
        try prepare("")
        let file = alpha.appendingPathComponent(slot)
        try put("NET", file)
        await BCDEpicCloud.open().check(app)
        let saved = record!
        check(saved.baseline != nil)
        if legacy {
            let old = BCDEpicCloudRecord(account: saved.account, config: saved.config, baseline: saved.baseline)
            BCDEpicCloudStore.save([app: old], to: BCDEpicCloud.storeURL)
        }
        try put("NEW", file)
        let cloud = BCDEpicCloud.open()
        await cloud.check(app)
        check(writes == 2 && cloud.state(app).verdict == .inSync)
        let json = try String(contentsOf: BCDEpicCloud.storeURL, encoding: .utf8)
        check(!json.contains("Alpha") && !json.contains("drive_c"))

        // The upload's record belongs to Alpha, even if the next run starts
        // after a restore, before it can observe the user change itself.
        sessions = 0
        event = "session1"
        let retry = BCDEpicCloud.open()
        await retry.check(app)
        check(event.isEmpty && writes == 2 && retry.state(app).verdict == .conflict)
    }

    static func sharedDirectory() async throws {
        try prepare("chunk")
        rule = "{UserProfile}/../Public/Slot"
        let shared = drive.appendingPathComponent("users/Public")
        let cloud = BCDEpicCloud.open()
        await cloud.check(app)
        let contents = try String(contentsOf: shared.appendingPathComponent("Slot/save.dat"), encoding: .utf8)
        check(event.isEmpty && contents == "NET" && cloud.state(app).verdict == .inSync)
        check(SteamCloudPaths.userFolder(drive: drive)?.url.lastPathComponent == "Beta")
        check(record?.baseline != nil && writes == 0)
    }

    // A real baseline in Alpha, followed by a ZIP restore selecting Beta.
    // Even when one side appears empty, neither a check nor Sync now may
    // turn a deletion into a new upload or a filtered file into a download.
    static func changedFolder(_ local: String?, _ remote: String?, automatic: Bool, filtered: Bool = false) async throws {
        try prepare("")
        automaticUpload = automatic
        try put("NET", alpha.appendingPathComponent(slot))
        let cloud = BCDEpicCloud.open()
        await cloud.check(app)
        if filtered {
            var saved = record!
            saved.config?.include = ["*.dat"]
            check(BCDEpicCloudStore.save([app: saved], to: BCDEpicCloud.storeURL))
        }
        let before = record!
        check(before.baselineFolder != nil && before.baseline != nil)
        event = "restore"
        await hit("restore")
        check(SteamCloudPaths.userFolder(drive: drive)?.url.lastPathComponent == "Beta")
        let target = beta.appendingPathComponent(slot)
        try fm.removeItem(at: target)
        let file = filtered ? target.deletingLastPathComponent().appendingPathComponent("SAVE.DAT") : target
        if let local { try put(local, file) }
        if let remote {
            let package = try EpicSaveWriter.package(files: [.init(path: "save.dat", data: Data(remote.utf8))],
                                                     appName: app, accountID: "fixture", saveFolder: rule,
                                                     date: Date(timeIntervalSince1970: remote == "NET" ? 1_700_000_000 : 1_700_003_600))
            files = Dictionary(uniqueKeysWithValues: package.uploads.map { ("memory/" + $0.path, $0.data) })
        } else {
            files = [:]
        }
        let service = files
        let visible = filtered ? nil : local
        let different = visible != remote
        let expected: EpicSaveVerdict = different ? .conflict : (remote == nil ? .empty : .inSync)
        func unchanged(_ controller: BCDEpicCloud) {
            let state = controller.state(app)
            check(state.phase == .ready && state.verdict == expected && !controller.isBusy)
            check(state.deviceFiles == (visible == nil ? 0 : 1) && state.cloudFiles == (remote == nil ? 0 : 1))
            check(files == service && writes == 0 && chunks == 0 && targets == 0)
            check((try? String(contentsOf: file, encoding: .utf8)) == local)
            if different { check(record == before && !state.differences.isEmpty) }
        }
        let first = BCDEpicCloud.open()
        await first.check(app, automatic: false)
        unchanged(first)
        await first.check(app)
        unchanged(first)
        let retry = BCDEpicCloud.open()
        await retry.syncNow(app)
        unchanged(retry)
        if different {
            // A stale action cannot transfer from an empty side.
            await retry.resolve(app, useCloud: remote == nil)
            unchanged(retry)
            await retry.resolve(app, useCloud: remote != nil)
            check(retry.state(app).verdict == .inSync && retry.state(app).phase == .ready)
            check(writes == (remote == nil ? 2 : 0) && chunks == (remote == nil ? 0 : 1))
            let value = try String(contentsOf: file, encoding: .utf8)
            check(value == (remote ?? local))
            check(retry.state(app).backedUp == (filtered ? 1 : 0))
            let latest = try await EpicCloudSaves.latest(app: app, transport: BCDEpicCloudHTTP(api: BCDEpic.shared.api, accountID: "fixture"))
            check(latest?.snapshot.files["save.dat"] == EpicSaveScan.hex(EpicCodec.sha1(Data(value.utf8))))
        }
        check(record?.baselineFolder != nil && record?.baselineFolder != before.baselineFolder)
        let alphaSave = try String(contentsOf: alpha.appendingPathComponent(slot), encoding: .utf8)
        check(alphaSave == "NET")
    }

    static func sameFolderDeletion() async throws {
        try prepare("")
        let cloud = BCDEpicCloud.open()
        await cloud.check(app)
        check(cloud.state(app).received == 1 && chunks == 1)
        files = [:]
        await cloud.syncNow(app)
        check(cloud.state(app).verdict == .inSync && writes == 0 && targets == 0)
        try put("NEW", alpha.appendingPathComponent(slot))
        automaticUpload = false
        await cloud.check(app)
        check(cloud.state(app).verdict == .upload && writes == 0)
        await cloud.syncNow(app)
        check(cloud.state(app).verdict == .inSync && writes == 2)
    }

    static func main() async throws {
        try fm.createDirectory(at: LibraryModel.root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: LibraryModel.root) }
        // Use a normal export from another prefix, including an AppData file
        // so Beta becomes the newest profile when neither Unix name matches.
        try put("RESTORED", beta.appendingPathComponent(slot))
        try put("OTHER", beta.appendingPathComponent("AppData/Local/Other/settings.bin"))
        archive = try SaveBackup.backup().url
        for stage in ["list", "manifest", "session2", "session3", "chunk", "session4"] {
            for action in ["auto", "sync", "resolve"] { try await download(stage, action) }
            try await download(stage, "auto", user: "Alpha")
            try await download(stage, "auto", install: true)
        }
        for legacy in [true, false] {
            try await previousSync(legacy: legacy)
            try await localChange(legacy: legacy)
        }
        try await sharedDirectory()
        for automatic in [true, false] {
            try await changedFolder("NET", nil, automatic: automatic)
            try await changedFolder("RESTORED", nil, automatic: automatic)
            try await changedFolder(nil, "CLOUD", automatic: automatic)
            try await changedFolder(nil, "NET", automatic: automatic)
        }
        try await changedFolder("RESTORED", "CLOUD", automatic: true, filtered: true)
        try await changedFolder("NET", "NET", automatic: true)
        try await changedFolder(nil, nil, automatic: true)
        try await sameFolderDeletion()
        try await upload("targets", expected: 0)
        try await upload("sentChunk", expected: 1)
        try await upload("sentManifest", expected: 2)
        try await upload("targets", expected: 2, user: "Alpha")
        for flag in [false, true] {
            try await upgrade(failList: flag)
            try await blockedStore(restore: flag)
        }
        for slack in [64, 63, 1, 0] { try await storeLimit(slack) }
        try await afterForget("Game101", restore: true)
        try await afterForget("Game101", restore: false)
        try await afterForget(app, restore: true)
        try await failedForget()
        for slack in [64, 63] { try await profileSpace(slack) }
        try rollbackLimit()
        print("PASS: \(count) Epic save folder checks")
    }
}
