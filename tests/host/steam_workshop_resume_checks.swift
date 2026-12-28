// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Run with python3 tests/host/check-steam-workshop-resume.py --require-swift
import Combine
import Foundation

// Unused by Workshop downloads.
struct DeckMacFiles { init(_ m: [DepotManifest], in url: URL) throws { fatalError() } }
enum DeckMacInstall { static let marker = "unused" }
enum DeckMacStorage { static func validate(_ m: [DepotManifest]) throws { fatalError() } }
enum DeckMacPacks {
    static let files: [String: UInt64] = [:]
    static func preload(_ name: String, offset: UInt64, length: UInt32) -> Bool { fatalError() }
}
struct ContentHostHealth: Sendable { let rotates: Bool; func finish() {} }
enum SteamLog { static func event(_ t: String) {}; static func trace(_ t: String) {} }
enum SteamSignIn { static func message(_ error: Error) -> String { error.localizedDescription } }
enum Method { case workshopGetUserFiles, workshopGetDetails, workshopSubscribe, workshopUnsubscribe, workshopQueryFiles }
struct Game {
    let id = 42, installed = true, name = "Game", workshop: Bool? = true
    let library = UUID().uuidString
}
@MainActor final class SteamGamesModel {
    static let shared = SteamGamesModel()
    @Published var games = [Game()]
}

@MainActor final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    static let workshopEnabled = true
    static let drive = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    @Published var signedIn = true
    let workshopReady = true, workshopAccountID: UInt32 = 123
    static func reason(_ error: Error) -> String { "test" }
    func game(_ id: Int) -> Game? { SteamGamesModel.shared.games.first }
    func downloadWorkshopItem(appID: UInt32, itemID: UInt64, manifestGID: UInt64, into folder: URL, journalDir: URL,
                              progress: @escaping (SteamDownloadProgress) -> Void) async throws -> UInt64 {
        Fixture.payload = folder.appendingPathComponent("item.bin")
        let size = try await DepotDownloader().installWorkshopItem(appID: appID, itemID: itemID, manifestGID: manifestGID,
                                                                  into: folder, journalDir: journalDir, progress: progress)
        if Fixture.fault == .lateStop {
            Fixture.waiting = true
            try? await Task.sleep(nanoseconds: 20_000_000_000)  // A late successful response after Stop.
        }
        return size
    }

    func workshopCall(_ op: Method, body: (UInt64) -> Data) async throws -> (eresult: Int32, body: Data) {
        if op == .workshopGetDetails { return (1, Data()) }
        precondition(op == .workshopGetUserFiles)
        var page = ProtobufEncoder(), item = ProtobufEncoder()
        page.writeUInt32(fieldNumber: 1, value: 1)
        item.writeUInt32(fieldNumber: 1, value: 1)
        item.writeUInt64(fieldNumber: 2, value: 101)
        item.writeUInt32(fieldNumber: 5, value: 42)
        item.writeUInt64(fieldNumber: 14, value: Fixture.version)
        item.writeString(fieldNumber: 16, value: "Item")
        item.writeUInt32(fieldNumber: 20, value: 1)  // Same timestamp, different manifests.
        page.writeSubmessage(fieldNumber: 3, value: item.data)
        return (1, page.data)
    }
}

extension DepotDownloader {
    static var gentleChunks: (@Sendable (URL) async -> Int?)? { nil }
    var maxConcurrentChunks: Int { 1 }  // Journal the first chunk before interrupting the second.
    var attemptsPerChunk: Int { 1 }
    var rotatesContentServers: Bool { false }
    static func fetchChunk(_ chunk: DepotManifest.ChunkEntry, plan: DepotPlan, path: String, attempts: Int, seed: Int) async throws {
        let index = Int(chunk.offset / 4)
        Fixture.fetches.append(index)
        if index == 1 {
            switch Fixture.fault {
            case .timeout: throw SteamError.connectionTimeout
            case .stop:
                Fixture.waiting = true
                try await Task.sleep(nanoseconds: 20_000_000_000)
            default: break
            }
        }
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? file.close() }
        try file.seek(toOffset: chunk.offset)
        try file.write(contentsOf: Fixture.bytes(plan.manifestGID, index))
    }
}

@MainActor enum Fixture {
    enum Fault { case timeout, stop, lateStop, none }
    enum Change: CaseIterable { case intact, deleted, truncated, overwritten, newer }
    static var version: UInt64 = 2, fault = Fault.none, waiting = false
    static var payload: URL!
    static var fetches: [Int] = []
    static func bytes(_ v: UInt64, _ i: Int) -> Data { Data(repeating: UInt8(v * 16 + UInt64(i)), count: 4) }
    static func all(_ v: UInt64) -> Data { bytes(v, 0) + bytes(v, 1) }
    static func manifest(depot: UInt32, version: UInt64) -> DepotManifest {
        var m = DepotManifest(depotID: depot, manifestGID: version, creationTime: 0, totalUncompressedSize: 8, totalCompressedSize: 8)
        let chunks = (0...1).map {
            DepotManifest.ChunkEntry(sha: ChunkDigestCheck.sha1(bytes(version, $0)), crc: 0, offset: UInt64($0 * 4),
                                     compressedSize: 4, uncompressedSize: 4)
        }
        m.files = [.init(filename: "item.bin", size: 8, flags: 0, chunks: chunks)]
        return m
    }
}

@main @MainActor enum Tests {
    static func check(_ pass: Bool, line: Int = #line) {
        if !pass {
            print("FAIL: Workshop check at line \(line), manifest \(Fixture.version), fetched \(Fixture.fetches)")
            exit(1)
        }
    }

    static func main() async throws {
        var total = 0
        for installed in [true, false] {
            for fault in [Fixture.Fault.timeout, .stop, .lateStop] {
                for change in Fixture.Change.allCases {
                    try await exercise(installed, fault, change)
                    total += 1
                }
            }
        }
        print("PASS: \(total) Workshop interruptions, retries and per-item installation records")
    }

    static func exercise(_ installed: Bool, _ fault: Fixture.Fault, _ change: Fixture.Change) async throws {
        let client = BCDWorkshopLive(), model = SteamWorkshopModel.shared, fm = FileManager.default
        SteamGamesModel.shared.games = [Game()]
        let root = model.steamApps(42)!
        let folder = SteamWorkshopRecord.itemFolder(appID: 42, itemID: 101, steamApps: root)
        let bin = folder.appendingPathComponent("item.bin")
        let neighbor = SteamWorkshopRecord.itemFolder(appID: 42, itemID: 202, steamApps: root)
        let note = neighbor.appendingPathComponent("user.txt")
        try fm.createDirectory(at: neighbor, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: note)
        var r = SteamWorkshopRecord(appID: 42)
        r.entries[202] = .init(installed: true, size: 4, timeUpdated: 1, manifest: 9, timeTouched: 1, subscribedBy: 88)
        if installed {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Fixture.all(1).write(to: bin)
            r.entries[101] = .init(installed: true, size: 8, timeUpdated: 1, manifest: 1, timeTouched: 1, subscribedBy: 55)
        }
        try r.write(steamApps: root)
        let acf = SteamWorkshopRecord.url(appID: 42, steamApps: root)
        let saved = try Data(contentsOf: acf)
        Fixture.version = 2
        Fixture.fault = fault
        Fixture.waiting = false
        Fixture.fetches = []
        await model.refresh(42)
        let row = client.page(42).subscribed!.first!
        check(client.status(101, appID: 42).updateAvailable == installed)
        client.download(row, appID: 42)
        client.downloadAll(42)
        if fault != .timeout {
            while !Fixture.waiting { await Task.yield() }
            check(client.status(101, appID: 42).running)
            client.cancel(101)
        }
        await model.settled()
        let status = client.status(101, appID: 42)
        if fault == .timeout {
            guard case .failed = status.state else { print("FAIL: Missing failure status"); exit(1) }
        } else {
            check(status.installed == installed && !status.running)
        }
        check(Fixture.fetches == [0, 1] && client.page(42).pending == 1)
        check((try? Data(contentsOf: acf)) == saved)
        check((try? Data(contentsOf: bin)) == (installed ? Fixture.all(1) : nil))
        var expected = [0, 1]
        switch change {
        case .intact: expected = fault == .lateStop ? [] : [1]
        case .deleted: try fm.removeItem(at: Fixture.payload)
        case .truncated: try Data([1]).write(to: Fixture.payload)
        case .overwritten: try Data(repeating: 7, count: 8).write(to: Fixture.payload)
        case .newer:
            Fixture.version = 3
            await model.refresh(42)
        }
        Fixture.fault = .none
        Fixture.fetches = []
        client.downloadAll(42)
        await model.settled()
        let final = SteamWorkshopRecord.read(appID: 42, steamApps: root)
        check(Fixture.fetches == expected && (try? Data(contentsOf: bin)) == Fixture.all(Fixture.version))
        check(final.entries[101]?.manifest == Fixture.version && final.entries[101]?.subscribedBy == (installed ? 55 : 123))
        check(final.entries[202] == r.entries[202] && (try? Data(contentsOf: note)) == Data("keep".utf8))
        check(client.page(42).pending == 0 && client.status(101, appID: 42).state == .installed(bytes: 8, update: false))
    }
}
