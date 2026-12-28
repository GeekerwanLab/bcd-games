// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import CommonCrypto
import Foundation

// The test supplies local files, so no Mac runtime or Steam service is needed.
struct DeckMacFiles { init(_ data: [DepotManifest], in folder: URL) throws {} }
enum DeckMacInstall { static let marker = "storageMode" }
enum DeckMacPacks {
    static let files: [String: UInt64] = [:]
    static func preload(_ name: String, offset: UInt64, length: UInt32) -> Bool { false }
}
enum DeckMacStorage { static func validate(_ data: [DepotManifest]) throws {} }
enum SteamFileError: Error { case invalid(String) }
enum SteamError: Error { case chunkDownloadFailed(String) }
struct ContentHostHealth: Sendable {}
enum SteamLog {
    static func trace(_ s: String) {}
    static func event(_ s: String) {}
}

extension DepotDownloader {
    static func file(named filename: String, seed: UInt8) -> DepotManifest.FileEntry {
        let chunks: [DepotManifest.ChunkEntry] = (0..<4).map { n in
            let part = Data(repeating: seed + UInt8(n), count: 16)
            return .init(
                sha: ChunkDigestCheck.sha1(part), crc: 0, offset: UInt64(n * 16),
                compressedSize: 8, uncompressedSize: 16)
        }
        return .init(filename: filename, size: 64, flags: 0, chunks: chunks)
    }
    static func trial(_ mode: String, retries: Int, mac: Bool) async throws -> (Bool, Int, Bool) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(UUID().uuidString)
        let files = root.appendingPathComponent("common/Game")
        let journal = root.appendingPathComponent("downloading/42")
        defer { try? fm.removeItem(at: root) }
        for url in [files, journal] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let url = files.appendingPathComponent("a.bin")
        let survivor = files.appendingPathComponent("b.bin")
        let j = journal.appendingPathComponent("depot_42_7.journal")
        func bytes(_ seed: UInt8) -> Data {
            (0..<4).reduce(into: Data()) { $0.append(Data(repeating: seed + UInt8($1), count: 16)) }
        }
        let expected = bytes(32)
        let untouched = bytes(80)
        let manifest = DepotManifest(
            depotID: 42, manifestGID: 7, creationTime: 0, totalUncompressedSize: 128,
            totalCompressedSize: 64, files: [file(named: "a.bin", seed: 32), file(named: "b.bin", seed: 80)])
        let plan = DepotPlan(
            depotID: 42, manifestGID: 7, key: Data(), manifest: manifest, hosts: [],
            auth: [:], declaredSize: 128, health: .init())
        func checkpoint() throws -> Prepared {
            try prepare(plans: [plan], installURL: files, journalDir: journal, mac: mac)
        }
        let start = try checkpoint()
        precondition(start.doneBytes == 0 && start.pending[0].count == 8)
        try untouched.write(to: survivor)
        var part = expected.prefix(48)
        part.append(Data(count: 16))
        if mode == "torn" {
            part = expected
            part.replaceSubrange(16..<32, with: Data(count: 16))
        }
        try part.write(to: url)
        let writer = try JournalWriter(url: j)
        for x in 0..<4 { writer.append(WorkItem(file: 1, chunk: x).key) }
        for x in (mode == "torn" ? [0, 2, 3] : [0, 1, 2]) { writer.append(WorkItem(file: 0, chunk: x).key) }
        writer.close()
        switch mode {
        case "missing": try fm.removeItem(at: url)
        case "zero": try Data().write(to: url)
        case "partial": try expected.prefix(18).write(to: url)
        case "over": try (part + Data([1])).write(to: url)
        case "tie":
            // Emulate a stale same-size file in the same timestamp tick as the journal.
            try Data(repeating: 66, count: 64).write(to: url)
            var before = stat()
            precondition(stat(url.path, &before) == 0)
            let times = [before.st_ctimespec, before.st_ctimespec]
            precondition(utimensat(AT_FDCWD, j.path, times, 0) == 0)
            var ledger = stat()
            precondition(stat(j.path, &ledger) == 0)
            precondition(ledger.st_mtimespec.tv_sec == before.st_ctimespec.tv_sec &&
                         ledger.st_mtimespec.tv_nsec == before.st_ctimespec.tv_nsec)
        case "same":
            let past = Date(timeIntervalSince1970: 1_613_200_000)
            try fm.setAttributes([.modificationDate: past], ofItemAtPath: j.path)
            try Data(repeating: 66, count: 64).write(to: url, options: .atomic)
            try fm.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        case "torn":
            // A write of the second file's 100000003 record ended after its first digit.
            let f = try FileHandle(forWritingTo: j)
            try f.seekToEnd()
            try f.write(contentsOf: Data("1".utf8))
            try f.close()
        case "resume": break
        default: fatalError(mode)
        }
        for _ in 0..<retries {
            _ = try checkpoint()
            precondition(fm.fileExists(atPath: j.path))
            let attempt = try JournalWriter(url: j)
            attempt.append(WorkItem(file: 1, chunk: 3).key)
            attempt.close()
        }
        let prep = try checkpoint()
        var work = prep.pending
        var state = SteamDownloadProgress()
        state.totalBytes = prep.totalBytes
        state.doneBytes = prep.doneBytes
        try await DepotDownloader().checkExisting(
            plans: [plan], prepared: prep, work: &work, state: &state, report: { _ in })
        let requests = work[0].count
        for x in work[0] {
            let start = x.chunk * 16
            let f = try FileHandle(forWritingTo: x.file == 0 ? url : survivor)
            try f.seek(toOffset: UInt64(start))
            let source = x.file == 0 ? expected : untouched
            try f.write(contentsOf: source[start..<(start + 16)])
            try f.close()
            state.doneBytes += 8
        }
        let intact = try Data(contentsOf: survivor)
        let result = try Data(contentsOf: url)
        precondition(untouched == intact && state.doneBytes == state.totalBytes)
        return (result == expected, requests, prep.doneBytes == 56)
    }
}
@main struct TestJournal {
    static func main() async throws {
        for mode in ["resume", "missing", "zero", "partial", "over", "same", "tie", "torn"] {
            for retries in [0, 1, 2] {
                for mac in [false, true] {
                    let result = try await DepotDownloader.trial(mode, retries: retries, mac: mac)
                    let expected = ["resume": 1, "over": 1, "torn": 1, "partial": 3][mode] ?? 4
                    precondition(
                        result.0 && result.1 == expected,
                        "Invalid resume: \(mode) after \(retries) retries, mac=\(mac)")
                    if mode == "resume" { precondition(result.2) }
                }
            }
        }
        print("Steam resume: 48 cases passed")
    }
}
