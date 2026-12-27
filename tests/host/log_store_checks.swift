// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Run with python3 tests/host/check-log-store.py --require-swift

import Combine
import Foundation

enum MadeiraConfig {
    static func flag(_ key: String) -> Bool { key == "MADEIRA_UI_LOG_IDLE" }
}
enum BCDFormat {
    static func fileStamp(_ date: Date) -> String { fatalError("unexpected session") }
    static func logClock(_ date: Date) -> String { "12:34:56.000" }
}

extension LogTail {
    fileprivate func drain() { queue.sync { readAvailable() } }
}

extension LogStore {
    private func runInterleaving() {
        guard let work = onUnlock else { return }
        onUnlock = nil
        work()
    }

    fileprivate func checkTail() throws {
        guard let tail else { fatalError("missing reader") }
        tail.drain()
        defer { tail.stop(); tail.drain() }

        func append(_ text: String) throws {
            let writer = try FileHandle(forWritingTo: logFileURL)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(text.utf8))
        }

        for clearing in [false, true] {
            // Hold the reader inside the first callback with more bytes in its buffer.
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            onUnlock = {
                entered.signal()
                precondition(release.wait(timeout: .now() + 5) == .success)
            }
            try append("paused\nqueued #1\npartial")
            precondition(entered.wait(timeout: .now() + 5) == .success)
            if clearing {
                let old = try FileHandle(forWritingTo: logFileURL)
                try old.seekToEnd()
                clear()
                try old.write(contentsOf: Data("orphan\n".utf8))
                try old.close()
            } else {
                setDisplayActive(false)
                try append("hidden\nqueued #2\n")
                setDisplayActive(true)
            }
            // Write before the reader can process the queued resume or reopen.
            try append("queued #3\n")
            release.signal()
            tail.drain()
            flushPending()
            precondition(entries.count == 1 && entries[0].count == 1 && entries[0].lastRaw == "queued #3")
            let file = try String(contentsOf: logFileURL, encoding: .utf8)
            precondition(clearing ? file == "queued #3\n" : file.contains("queued #2\n"))
        }
    }

    fileprivate func checkBatches() throws {
        clear()
        var publications = 0
        let watch = $entries.dropFirst().sink { rows in
            precondition(self.stateLock.try(), "published under the producer lock")
            self.stateLock.unlock()
            precondition(rows.count <= 200)
            precondition(rows.allSatisfy { $0.signature == LogPattern.canonicalize($0.lastRaw).signature })
            publications += 1
        }
        defer { watch.cancel() }

        for line in ["", " \t", "[INFO] ", "trace:file:WriteFile #1"] { handleRawLine(line) }
        flushPending()
        precondition(publications == 0)
        for n in 1...5 { handleRawLine("job #\(n)") }
        flushPending()
        precondition(publications == 1 && entries.count == 1 && entries[0].count == 5 && entries[0].lastRaw == "job #5")
        let first = entries[0]
        for n in 6...105 { handleRawLine("job #\(n)") }
        flushPending()
        flushPending()
        precondition(publications == 2 && entries.count == 1 && entries[0].count == 105 && entries[0].lastRaw == "job #105")
        precondition(entries[0].id == first.id && entries[0].firstTimestamp == first.firstTimestamp)

        handleRawLine("job #106")
        handleRawLine("样例 #1")
        setDisplayActive(false)
        log("样例 #2")
        setDisplayActive(true)
        let file = try String(contentsOf: logFileURL, encoding: .utf8)
        precondition(file.contains("样例 #2"))
        for n in 3...5 { handleRawLine("样例 #\(n)"); flushPending() }
        precondition(entries.count == 2 && entries[0].count == 105 && entries[1].count == 3 && entries[1].lastRaw == "样例 #5")

        // The line passed the first visibility check before the display was reset.
        onUnlock = { self.setDisplayActive(false); self.setDisplayActive(true) }
        handleRawLine("样例 #6")
        flushPending()
        precondition(entries[1].count == 3)
        handleRawLine("queued")
        onUnlock = { self.clear() }
        handleRawLine("parsing")
        flushPending()
        let cleared = try Data(contentsOf: logFileURL)
        precondition(entries.isEmpty && cleared.isEmpty)

        // A producer arrives after the batch is detached, before its rows are published.
        handleRawLine("样例 #1")
        onUnlock = { self.handleRawLine("样例 #2") }
        flushPending()
        precondition(entries.count == 1 && entries[0].count == 1)
        flushPending()
        precondition(entries.count == 1 && entries[0].count == 2 && entries[0].lastRaw == "样例 #2")
        clear()
        handleRawLine("D 2a event #1")
        handleRawLine("E 2b event #2")
        flushPending()
        precondition(entries.count == 1 && entries[0].level == .debug && entries[0].lastRaw == "E 2b event #2")
        clear()
        for i in 0..<200 { handleRawLine("slot\(i)a #1") }
        flushPending()
        let survivor = entries[1].id
        handleRawLine("slot200a #1")
        onUnlock = { self.handleRawLine("slot1a #2") }
        flushPending()
        flushPending()
        precondition(entries.count == 200 && entries[0].id == survivor && entries[0].count == 2)
        precondition(entries[0].lastRaw == "slot1a #2" && entries[1].lastRaw == "slot2a #1")
        handleRawLine("slot0a #2")
        flushPending()
        precondition(entries[0].id == survivor && entries[1].lastRaw == "slot3a #1")
        precondition(entries.last?.lastRaw == "slot0a #2" && entries.last?.count == 1)
    }
}

@main enum Checks {
    static func main() throws {
        try LogStore.shared.checkTail()
        try LogStore.shared.checkBatches()
        print("PASS LogStore tail boundaries, batching, visibility, clear, eviction and Combine publications")
    }
}
