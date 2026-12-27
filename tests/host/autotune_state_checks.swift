// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import Foundation
import Darwin

// Run another operation after the bytes are read or replaced, before the caller can publish.
enum Probe {
    static var afterRead: (() -> Void)?
    static var afterWrite: (() -> Void)?
    static var reads = 0

    static func read(_ url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        reads += 1
        let action = afterRead
        afterRead = nil
        action?()
        return data
    }

    static func write(_ data: Data, to url: URL, options: Data.WritingOptions) throws {
        try data.write(to: url, options: options)
        let action = afterWrite
        afterWrite = nil
        action?()
    }
}

@main enum StateChecks {
    static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        print(condition ? "ok   \(message)" : "FAIL \(message)")
        if !condition { failures += 1 }
    }

    static func disk(_ key: String) throws -> AutoTuneState {
        let data = try Data(contentsOf: AutoTune.stateURL(key)!)
        return try JSONDecoder().decode(AutoTuneState.self, from: data)
    }

    static func main() throws {
        let fm = FileManager.default
        let configs = GameProfile.directory!
        let found = AutoTuneState(status: "found")
        let stuck = AutoTuneState(status: "stuck")
        let ok = AutoTuneState(status: "ok")

        // The parent directory does not exist yet.
        AutoTune.save(found, "missing")
        precondition(!fm.fileExists(atPath: AutoTune.stateURL("missing")!.path))
        expect(AutoTune.state("missing") == AutoTuneState(), "a failed write cannot set the badge")
        try fm.createDirectory(at: configs, withIntermediateDirectories: false)

        // Create both inodes before renaming and give them the same nanosecond timestamp.
        func fixture(_ state: AutoTuneState, _ url: URL) throws -> stat {
            try JSONEncoder().encode(state).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
            var info = stat()
            precondition(stat(url.path, &info) == 0)
            return info
        }
        let path = AutoTune.stateURL("replace")!, next = configs.appendingPathComponent("next")
        let a = try fixture(found, path)
        let b = try fixture(stuck, next)
        precondition(a.st_ino != b.st_ino && a.st_size == b.st_size &&
                     a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec)
        precondition(AutoTune.state("replace") == found)
        precondition(rename(next.path, path.path) == 0)
        expect(AutoTune.state("replace") == stuck, "same-size, same-mtime replacement clears found")

        try JSONEncoder().encode(found).write(to: AutoTune.stateURL("read")!)
        Probe.afterRead = { AutoTune.save(ok, "read") }
        let observed = AutoTune.state("read")
        let saved = try disk("read")
        precondition(Probe.afterRead == nil && saved == ok)
        expect(observed == saved, "a replaced file is retried once")
        expect(AutoTune.state("read") == saved, "old bytes cannot be cached under the new stamp")

        Probe.afterWrite = { AutoTune.save(found, "write") }
        AutoTune.save(stuck, "write")
        let last = try disk("write")
        precondition(Probe.afterWrite == nil && last == found)
        expect(AutoTune.state("write") == last, "a late save cannot hide a newer found state")

        let reads = Probe.reads
        for _ in 0..<32 { _ = AutoTune.state("write") }
        expect(Probe.reads == reads, "unchanged state needs no more reads")
        AutoTune.reset("write")
        expect(AutoTune.state("write") == AutoTuneState(), "reset clears the state")
        if failures != 0 { exit(1) }
    }
}
