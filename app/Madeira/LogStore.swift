// Modified 2026-12-27 for GLaDiOS. Batch by signature and invalidate stale tail reads on hide or clear.
import Foundation
import SwiftUI

final class LogStore: ObservableObject {
    static let shared = LogStore()

    /// One row per unique signature — semantically identical events bucket here.
    @Published var entries: [LogEntry] = []

    /// Readable so the UI can hand the file to a share sheet. Every device round
    /// so far ended with the log being hunted down in the Files app and uploaded
    /// by hand; one tap is cheaper, and these runs are expensive enough that the
    /// friction was costing us results.
    let logFileURL: URL

    /// The rotated previous run, when there is one. Worth offering alongside the
    /// current log: a crash often matters less than the run before it.
    var previousLogFileURL: URL? {
        let url = logFileURL.deletingLastPathComponent().appendingPathComponent("bcd-log.prev.txt")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Files worth exporting, newest first, skipping any that are empty.
    var exportableLogs: [URL] {
        [logFileURL, previousLogFileURL].compactMap { $0 }.filter { url in
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            return size > 0
        }
    }

    // Tail-file reader (background)
    private var tail: LogTail?
    // madeira-bcd: thermal transitions, logged whether or not the HUD is shown
    private var thermalObserver: NSObjectProtocol?
    private var pressureObserver: NSObjectProtocol?

    // Indices belong only to this batch. Producers never address the published rows.
    private struct PendingBatch {
        var rows: [LogEntry] = []
        var index: [String: Int] = [:]
    }

    private let stateLock = NSLock()
    private var pending = PendingBatch()
    private var displayGeneration: UInt = 0
    private var flushTimer: Timer?
    private var displaySuppressed = false

    func setDisplayActive(_ active: Bool) {
        let disabled = !MadeiraConfig.flag("MADEIRA_UI_LOG_IDLE")
        let suppress = !active && !disabled
        stateLock.lock()
        let changed = displaySuppressed != suppress
        displaySuppressed = suppress
        if changed && suppress {
            displayGeneration &+= 1
            pending = PendingBatch()
        }
        let generation = displayGeneration
        stateLock.unlock()
        if changed { tail?.setDisplayPaused(suppress, generation: generation) }
        rescheduleFlush()
        fputs("[ui-log-idle] display parsing suspended=\(suppress ? 1 : 0); file capture unchanged\n", stderr)
    }

    /// When true, UI flushes slowly (1.5s) instead of normally (200ms). Used
    /// during Wine runtime so SwiftUI list churn doesn't drag frame pacing.
    /// Tail reader keeps running either way — pending entries just batch up
    /// longer before reaching @Published. Setting this restarts the timer.
    var uiPaused = false {
        didSet { if oldValue != uiPaused { rescheduleFlush() } }
    }

    // Flush intervals (seconds)
    private let fastFlushInterval: TimeInterval = 0.2
    private let slowFlushInterval: TimeInterval = 1.5

    // Cap on distinct entries kept in memory
    private let maxEntries = 200

    struct LogEntry: Identifiable {
        let id = UUID()
        var firstTimestamp: Date
        var lastTimestamp: Date
        var signature: String
        var lastRaw: String
        var count: Int
        var level: Level

        mutating func record(_ raw: String, at timestamp: Date, occurrences: Int = 1) {
            count += occurrences
            lastTimestamp = timestamp
            lastRaw = raw
        }

        enum Level: String {
            case info = "INFO"
            case success = "OK"
            case error = "ERR"
            case debug = "DBG"
        }
    }

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        logFileURL = docs.appendingPathComponent("bcd-log.txt")

        // ml601: ROTATE, don't destroy.
        //
        // This used to truncate unconditionally, so relaunching the app before
        // pulling wiped the previous run. That cost us the first run in which
        // Steam's Library view actually rendered content (2026-08-09) — a result
        // we had never seen before and could not get back. Runs here are
        // expensive and often not reproducible on demand, so the previous log is
        // worth one file's worth of disk.
        //
        // Pull the previous run with the usual devicectl command, substituting
        // Documents/bcd-log.prev.txt for Documents/bcd-log.txt.
        let prevLogURL = docs.appendingPathComponent("bcd-log.prev.txt")
        if FileManager.default.fileExists(atPath: logFileURL.path) {
            try? FileManager.default.removeItem(at: prevLogURL)
            try? FileManager.default.moveItem(at: logFileURL, to: prevLogURL)
        }
        try? "".write(to: logFileURL, atomically: true, encoding: .utf8)

        // Start batch flush timer on main thread. Interval depends on uiPaused.
        DispatchQueue.main.async {
            self.rescheduleFlush()
        }

        // Tail the log file. Reads everything Wine + DXMT + FEX write via
        // dprintf(STDERR_FILENO, ...), wine_log_write, etc.
        tail = LogTail(path: logFileURL.path) { [weak self] line, generation in
            self?.handleRawLine(line, fromTail: generation)
        }
        tail?.start()

        // Also accept programmatic logs from Swift/ObjC code via existing
        // C callbacks (kept for compatibility with code that doesn't write
        // to the log file).
        wine_set_ui_log_callback { cStr in
            guard let cStr = cStr else { return }
            let message = String(cString: cStr)
            LogStore.shared.handleRawLine(message)
        }
        jit_set_log_callback { cStr in
            guard let cStr = cStr else { return }
            let message = String(cString: cStr)
            LogStore.shared.handleRawLine(message)
            // ml359: also persist — jit_log lines (incl. the [no-footprint]
            // verdict) previously reached only the UI view, which dies with
            // the app; pulled logs never contained them.
            LogStore.shared.appendToFile(message, level: .info)
        }

        // madeira-bcd: the HUD logged thermal transitions only while it was on
        // screen, so build 442's GTA V gameplay at ~34 fps with the P cores at
        // 1.5-1.7 GHz ([xp] GHz P=, 3.8-4.1 at the start) could not say whether
        // the phone was throttling. Log every transition, with the time.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            let process = ProcessInfo.processInfo
            LogStore.shared.log("[thermal] now \(DeviceLoadDiagnostics.thermalName(process.thermalState)) "
                                + "(low-power=\(process.isLowPowerModeEnabled ? 1 : 0))")
        }
        // Wave 8: react to process-wide memory pressure notifications from MemoryPool.m.
        pressureObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("MadeiraMemoryPressureDidChange"), object: nil, queue: .main
        ) { note in
            let lvl = (note.userInfo?["level"] as? NSNumber)?.intValue ?? 0
            if lvl >= 1 {
                BCDArt.shared.purge()
            }
        }
    }

    /// Keeps this session's log under the program's name as well:
    /// Documents/logs/<exe>-<yyyy-MM-dd_HH-mm-ss>.txt, e.g.
    /// Crysis64.exe-2026-09-26_12-05-00.txt, so a run can be found and sent
    /// without renaming bcd-log.txt by hand.
    ///
    /// A hard link, not a copy: Wine, wineserver and the app all append to
    /// bcd-log.txt through their own descriptors right up to a crash, and
    /// both names see every line. The next app launch rotates bcd-log.txt
    /// to a new file, which leaves this name holding the finished run. Keeps
    /// the newest `keep` runs. A Steam game started through Madeira Dock is
    /// named by ntdll instead (process_ios.c, madeira_steam_session_log).
    func startSessionLog(program: String, keep: Int = 40) {
        let fm = FileManager.default
        let dir = logFileURL.deletingLastPathComponent().appendingPathComponent("logs")
        try? fm.createDirectory(atPath: dir.path, withIntermediateDirectories: true, attributes: nil)
        let safe = program.map { "/\\:*?\"<>|".contains($0) ? "_" : $0 }
        let url = dir.appendingPathComponent(String(safe) + "-" + BCDFormat.fileStamp(Date()) + ".txt")
        do {
            try fm.linkItem(at: logFileURL, to: url)
            log("Session log: logs/\(url.lastPathComponent)")
        } catch {
            // Round 630 (agent T2 S2 extra; 416C0V): a second start of the same program in the same second finds the link the first one
            // made (the same file): nothing went wrong, and no ERR line is written for it.
            let existing = (try? fm.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber
            let ours = (try? fm.attributesOfItem(atPath: logFileURL.path))?[.systemFileNumber] as? NSNumber
            if existing == nil || existing != ours {
                log("Session log: could not link logs/\(url.lastPathComponent) (\(error.localizedDescription))", level: .error)
            }
        }
        let runs = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "txt" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
        for old in runs.dropFirst(keep) { try? fm.removeItem(at: old) }
    }

    /// Once Wine points stderr at bcd-log.txt, the app's own log lines are
    /// written through stderr too (appendToFile); 0 keeps a per-call file handle.
    private static let viaStderr = MadeiraConfig.flag("MADEIRA_LOG_VIA_STDERR")

    /// Is fd 2 the log file itself (same device and inode)?
    private static func stderrIsFile(_ path: String) -> Bool {
        var err = stat(), file = stat()
        guard fstat(STDERR_FILENO, &err) == 0, stat(path, &file) == 0 else { return false }
        return err.st_dev == file.st_dev && err.st_ino == file.st_ino
    }

    /// Public entry point for Swift-side logging (kept for ContentView calls)
    func log(_ message: String, level: LogEntry.Level = .info) {
        handleRawLine(message)
        // Also append to the file so it shows up in pulled logs alongside Wine output
        appendToFile(message, level: level)
    }

    /// Called from tail-file callback (background queue) or C callback.
    private func handleRawLine(_ raw: String, fromTail: UInt? = nil) {
        stateLock.lock()
        // Buffered lines still belong to the reader that fetched their bytes.
        let generation = fromTail ?? displayGeneration
        let suppressed = displaySuppressed || generation != displayGeneration
        stateLock.unlock()
        if suppressed { return }
        // Filter out lines we never want in UI (excessive byte spam, etc.)
        if shouldDropLine(raw) { return }

        let (sig, level) = LogPattern.canonicalize(raw)
        if sig.isEmpty { return }

        stateLock.lock()
        defer { stateLock.unlock() }
        // Hiding or clearing during parsing invalidates the line, even after reopening.
        guard !displaySuppressed, generation == displayGeneration else { return }
        let now = Date()
        if let i = pending.index[sig] {
            pending.rows[i].record(raw, at: now)
        } else {
            pending.index[sig] = pending.rows.count
            pending.rows.append(LogEntry(firstTimestamp: now, lastTimestamp: now, signature: sig,
                                         lastRaw: raw, count: 1, level: level))
        }
    }

    /// Filter rules for raw lines. Anything that returns true is dropped
    /// before signature canonicalization.
    private func shouldDropLine(_ raw: String) -> Bool {
        // Drop Wine's `trace:file:WriteFile` / `NtWriteFile` / `SysCall` chatter
        // — these are amplified by our own logging path (every dprintf is
        // dup2'd to the log fd, which then goes through Wine's file trace).
        // The signal lives in the original log lines, not these wrappers.
        if raw.contains("trace:file:WriteFile") { return true }
        if raw.contains("trace:file:NtWriteFile") { return true }
        if raw.contains("SysCall  NtWriteFile") { return true }
        if raw.contains("SysCall  NtQueryPerformanceCounter") { return true }
        if raw.contains("SysRet   NtWriteFile") { return true }
        if raw.contains("SysRet   NtQueryPerformanceCounter") { return true }
        // Drop verbose IR dispatch (already silenced in FEX, but defensive)
        if raw.contains("[iOS] Arm64JIT: Dispatching Op") { return true }
        if raw.contains("[iOS] Decoder:") { return true }
        return false
    }

    /// Reschedule flush timer with the appropriate interval for the current
    /// uiPaused state. Always runs on main RunLoop.
    private func rescheduleFlush() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.flushTimer?.invalidate()
            self.flushTimer = nil
            self.stateLock.lock()
            let suppressed = self.displaySuppressed
            self.stateLock.unlock()
            if suppressed { return }
            let interval = self.uiPaused ? self.slowFlushInterval : self.fastFlushInterval
            self.flushTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                self?.flushPending()
            }
        }
    }

    /// Apply pending changes to @Published entries (main thread).
    /// Runs on main thread, interval determined by uiPaused.
    private func flushPending() {
        stateLock.lock()
        let batch = pending.rows
        pending = PendingBatch()
        stateLock.unlock()

        guard !batch.isEmpty else { return }

        // Each signature occurs once in the batch. Match against the current snapshot
        // so an eviction in the previous flush cannot redirect an update to another row.
        var rows = entries
        let index = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].signature, $0) })
        for entry in batch {
            if let i = index[entry.signature] {
                rows[i].record(entry.lastRaw, at: entry.lastTimestamp, occurrences: entry.count)
            } else {
                rows.append(entry)
            }
        }

        if rows.count > maxEntries {
            // Evict least recently seen signatures, then restore insertion order.
            rows.sort { $0.lastTimestamp < $1.lastTimestamp }
            rows.removeFirst(rows.count - maxEntries)
            rows.sort { $0.firstTimestamp < $1.firstTimestamp }
        }
        entries = rows
    }

    /// Manual clear (used by UI button)
    func clear() {
        stateLock.lock()
        displayGeneration &+= 1
        let generation = displayGeneration
        pending = PendingBatch()
        stateLock.unlock()

        // Atomic replacement leaves existing descriptors on the previous file.
        let replaced = (try? "".write(to: logFileURL, atomically: true, encoding: .utf8)) != nil
        tail?.reopen(generation: generation, fromStart: replaced)
        entries.removeAll()
    }

    /// Write to file (called from `log()` for Swift-side messages so they
    /// land in the file alongside Wine/FEX output, picked up by the tail
    /// reader).
    private func appendToFile(_ message: String, level: LogEntry.Level = .info) {
        let line = "[\(BCDFormat.logClock(Date()))] [\(level.rawValue)] \(message)\n"
        // Once Wine has pointed stderr at this same file (O_APPEND,
        // WineProcessBridge), write through it. Device logs kept not
        // one line from here after Wine started, while every stderr line
        // arrived; the per-call handle below is the only difference, so the
        // one writer that demonstrably works is used. The tail reader already
        // shows stderr lines in the UI, exactly as it showed this file before.
        // MADEIRA_LOG_VIA_STDERR=0 keeps the per-call handle.
        if Self.viaStderr && Self.stderrIsFile(logFileURL.path) {
            fputs(line, stderr)
            return
        }
        if let data = line.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: logFileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            }
        }
    }
}
