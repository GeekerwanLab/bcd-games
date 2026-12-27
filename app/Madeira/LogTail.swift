// Modified 2026-12-27 for GLaDiOS. Keep buffered lines and file cursors within a display generation.
import Foundation

/// Tails a file: opens it, seeks to the requested offset, watches for appends via DispatchSource,
/// reads new bytes on a background queue, splits into lines, and passes each
/// line to a callback. Callback runs on the tail's background queue, not main.
final class LogTail {
    private let path: String
    private let onLine: (String, UInt) -> Void
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?
    private var sourceSuspended = false
    private var timerSuspended = false
    private let queue = DispatchQueue(label: "com.madeira.logtail", qos: .utility)
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var lineBuffer: [UInt8] = []
    private var lineCursor = 0
    private var startOffset: off_t? = 0
    private var readScheduled = false
    private var generation: UInt = 0
    private var displayPaused = false
    private var running = false

    private func fileSize() -> off_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_size : nil
    }

    private func seekToStart() {
        // If the boundary was unavailable, skip to EOF rather than replay hidden bytes.
        lseek(fd, startOffset ?? 0, startOffset == nil ? SEEK_END : SEEK_SET)
    }

    private func resetCursor(_ offset: off_t?, generation: UInt) {
        self.generation = generation
        startOffset = offset
        lineBuffer.removeAll(keepingCapacity: true)
        lineCursor = 0
    }

    func setDisplayPaused(_ paused: Bool, generation: UInt) {
        // Snapshot the boundary now. The queue may still be draining an older read.
        let offset = paused ? 0 : fileSize()
        queue.async { [weak self] in
            guard let self, self.displayPaused != paused else { return }
            self.displayPaused = paused
            if paused {
                if let s = self.source, !self.sourceSuspended { s.suspend(); self.sourceSuspended = true }
                if let t = self.pollTimer, !self.timerSuspended { t.suspend(); self.timerSuspended = true }
            } else {
                self.resetCursor(offset, generation: generation)
                if self.fd >= 0 { self.seekToStart() }
                if let s = self.source, self.sourceSuspended { s.resume(); self.sourceSuspended = false }
                if let t = self.pollTimer, self.timerSuspended { t.resume(); self.timerSuspended = false }
                self.readAvailable()
            }
        }
    }

    init(path: String, onLine: @escaping (String, UInt) -> Void) {
        self.path = path
        self.onLine = onLine
    }

    deinit {
        if let s = source, sourceSuspended { s.resume() }
        if let t = pollTimer, timerSuspended { t.resume() }
        source?.cancel()
        pollTimer?.cancel()
    }

    func start() {
        queue.async { [weak self] in
            self?.running = true
            self?.openAndWatch()
        }
    }

    func reopen(generation: UInt, fromStart: Bool) {
        // A failed replacement must not replay the existing file.
        let offset = fromStart ? 0 : fileSize()
        queue.async { [weak self] in
            guard let self else { return }
            self.closeWatch()
            self.resetCursor(offset, generation: generation)
            self.openAndWatch()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.displayPaused = false
            self.running = false
            self.closeWatch()
        }
    }

    private func closeWatch() {
        if let s = source {
            if sourceSuspended { s.resume(); sourceSuspended = false }
            s.cancel()
            source = nil
        }
        if let t = pollTimer {
            if timerSuspended { t.resume(); timerSuspended = false }
            t.cancel()
            pollTimer = nil
        }
        // Cancel handler owns close(fdToClose) so deinit cannot leak and stop cannot double-close.
        fd = -1
    }

    private func openAndWatch() {
        // A delayed open retry may run after a stop or a successful reopen.
        guard running, fd < 0 else { return }
        // Open for reading; allow blocking but we'll read incrementally
        fd = open(path, O_RDONLY | O_NONBLOCK)
        if fd < 0 {
            // File may not exist yet — retry after delay
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.openAndWatch()
            }
            return
        }

        seekToStart()

        // Watch for size growth via DispatchSource (kqueue under the hood)
        let s = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: queue
        )
        s.setEventHandler { [weak self] in
            self?.readAvailable()
        }
        let fdToClose = fd
        s.setCancelHandler {
            close(fdToClose)
        }
        s.resume()
        source = s
        sourceSuspended = false
        if displayPaused { s.suspend(); sourceSuspended = true }

        // Initial drain
        readAvailable()

        // Also poll every 250ms as a backup — DispatchSource on iOS sometimes
        // misses appends across processes (Wine writes the file, we read it)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in
            self?.readAvailable()
        }
        t.resume()
        pollTimer = t
        timerSuspended = false
        if displayPaused { t.suspend(); timerSuspended = true }
    }

    private func readAvailable() {
        guard fd >= 0, !displayPaused else { return }
        let n = readBuffer.withUnsafeMutableBytes { ptr in
            read(fd, ptr.baseAddress, ptr.count)
        }
        guard n > 0 else { return }
        lineBuffer.append(contentsOf: readBuffer[0..<n])
        flushLines()
        // A continuous writer must not starve a queued pause or reopen.
        if n == readBuffer.count && !readScheduled {
            readScheduled = true
            queue.async { [weak self] in
                self?.readScheduled = false
                self?.readAvailable()
            }
        }
    }

    // Wave 8: cursor-based line slicing eliminates O(N^2) removeSubrange shifting.
    private func flushLines() {
        let count = lineBuffer.count
        while lineCursor < count, let nlIdx = lineBuffer[lineCursor..<count].firstIndex(of: 0x0A) {
            if nlIdx > lineCursor,
               let line = String(bytes: lineBuffer[lineCursor..<nlIdx], encoding: .utf8),
               !line.isEmpty {
                onLine(line, generation)
            }
            lineCursor = nlIdx + 1
        }
        if lineCursor >= count {
            lineBuffer.removeAll(keepingCapacity: true)
            lineCursor = 0
        } else if count - lineCursor > 1024 * 1024 {
            // Don't let the buffer grow unbounded if a single "line" is huge
            lineBuffer.removeAll(keepingCapacity: true)
            lineCursor = 0
        } else if lineCursor >= 64 * 1024 || lineCursor * 2 >= count {
            let tailCount = count - lineCursor
            lineBuffer.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                memmove(base, base + lineCursor, tailCount)
            }
            lineBuffer.removeLast(lineCursor)
            lineCursor = 0
        }
    }
}
