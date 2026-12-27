// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Run with python3 tests/host/check-storage-model.py --require-swift

import Foundation
import Dispatch
import Combine

// Supply only temporary paths to the unmodified StorageModel.
enum GameLibrary {
    static let documents = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        .resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    static let driveC: URL? = documents.appendingPathComponent("drive_c", isDirectory: true)
}
enum FileManager { static let `default` = TestFiles() }
final class TestFiles: Foundation.FileManager, @unchecked Sendable {
    var denied: String?
    override func urls(for directory: SearchPathDirectory, in domainMask: SearchPathDomainMask) -> [URL] {
        [GameLibrary.documents]
    }
    override func removeItem(at url: URL) throws {
        precondition(url.path.hasPrefix(GameLibrary.documents.path + "/"))
        if url.lastPathComponent == denied { throw CocoaError(.fileWriteNoPermission) }
        try super.removeItem(at: url)
    }
}

// Pause a measurement after it has read all the rows but before it posts
// its result. A deletion can finish and post first. Main callbacks stay FIFO.
final class DispatchQueue {
    static let main = DispatchQueue(), worker = DispatchQueue()
    static func global(qos: DispatchQoS.QoSClass) -> DispatchQueue { worker }
    var jobs: [() -> Void] = []
    var beforePost: (() -> Void)?
    func async(_ job: @escaping () -> Void) {
        let hook = beforePost
        beforePost = nil
        hook?()
        jobs.append(job)
    }
    func run() { jobs.removeFirst()() }
}

@main struct StorageChecks {
    static func main() throws {
        let fm = FileManager.default, docs = GameLibrary.documents, drive = GameLibrary.driveC!
        func write(_ path: String, bytes: Int = 32768) throws {
            let url = docs.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 42, count: bytes).write(to: url)
        }
        try write("capture/frame.bin")
        try write("logs/test.log")
        try write("bcd-log.prev.txt")
        try write("drive_c/game.dat")
        try write("drive_c/users/test/AppData/Local/BCD/ShaderCache/blob")
        let model = StorageModel()
        let worker = DispatchQueue.worker, main = DispatchQueue.main
        func clear(_ key: String) { model.clear(StorageModel.items.first { $0.id == key }!) }
        func settle() {
            for _ in 0..<20 {
                if !main.jobs.isEmpty { main.run() }
                else if !worker.jobs.isEmpty { worker.run() }
                else { break }
            }
            precondition(main.jobs.isEmpty && worker.jobs.isEmpty && !model.busy)
        }
        func finishDuringScan(_ keys: String...) {
            precondition(model.busy && worker.jobs.count == 1)
            for key in keys { clear(key) }
            main.beforePost = { for _ in keys { worker.run() } }
            worker.run()
            for _ in keys { main.run() }
            main.run()
        }
        var failures = 0
        func check(_ pass: Bool, _ label: String) {
            print(pass ? "ok" : "FAIL", label)
            if !pass { failures += 1 }
        }
        model.refresh()
        for _ in 0..<5 { model.refresh() }
        check(worker.jobs.count == 1 && model.busy, "ordinary refreshes share a scan")
        worker.run(); main.run()
        check(worker.jobs.isEmpty && !model.busy, "no repeat without a clear")
        settle()
        let initial = model.sizes
        let prev = StorageModel.size(of: docs.appendingPathComponent("bcd-log.prev.txt"))
        precondition(initial["capture"]! > 0 && initial["logs"]! > prev && prev > 0 && initial["sc12"]! > 0)
        clear("drive")
        check(worker.jobs.isEmpty && fm.fileExists(atPath: drive.path), "protected drive ignored")

        // Re-enter Storage. The previous positive sizes still enable Clear.
        var states: [Bool] = [], reports = 0
        let state = model.$busy.dropFirst().sink { states.append($0) }
        let report = model.$sizes.dropFirst().sink { _ in reports += 1 }
        fm.denied = "bcd-log.prev.txt"
        model.refresh()
        finishDuringScan("capture", "logs")
        check(model.busy && worker.jobs.count == 1 && reports == 0 && states == [true],
              "two clears invalidate one old scan without publishing its sizes")
        settle()
        check(states == [true, false] && reports == 1, "stay busy until the current sizes arrive")
        check(model.sizes["capture"] == 0 && !fm.fileExists(atPath: docs.appendingPathComponent("capture").path),
              "successful clear is visible")
        check(model.sizes["logs"] == prev, "partial failure shows only the surviving file")
        state.cancel(); report.cancel()

        try write("bcd-log.prev.txt", bytes: 131072)
        clear("logs"); settle()
        let grown = StorageModel.size(of: docs.appendingPathComponent("bcd-log.prev.txt"))
        check(grown > prev && model.sizes["logs"] == grown, "failed deletion reports the current bytes")
        fm.denied = nil
        model.refresh()
        clear("logs")
        settle()
        check(model.sizes["logs"] == 0, "retry after measurement finishes first")

        try write("capture/again.bin")
        model.refresh(); settle()
        model.refresh()
        finishDuringScan("sc12")
        model.refresh() // Coalesce with the pending follow-up if one is running.
        finishDuringScan("capture")
        settle()
        check(model.sizes["sc12"] == 0 && model.sizes["drive"] == StorageModel.size(of: drive)
              && model.sizes["drive"]! > 0, "nested cache and whole drive remeasured")
        check(model.sizes["capture"] == 0, "another clear during the follow-up is retained")

        try write("shadercache/old.bin")
        model.refresh(); settle()
        model.refresh()
        finishDuringScan("sc11")
        try write("shadercache/rebuilt.bin")
        try write("shadercache/new.bin")
        settle()
        let rebuilt = StorageModel.size(of: docs.appendingPathComponent("shadercache"))
        check(rebuilt > 0 && model.sizes["sc11"] == rebuilt, "rebuilt cache is measured instead of assuming zero")
        if failures > 0 { exit(1) }
    }
}
