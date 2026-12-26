import Foundation

/// Tails a file: opens it, seeks to end, watches for appends via DispatchSource,
/// reads new bytes on a background queue, splits into lines, and passes each
/// line to a callback. Callback runs on the tail's background queue, not main.
final class LogTail {
    private let path: String
    private let onLine: (String) -> Void
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?
    private var sourceSuspended = false
    private var timerSuspended = false
    private let queue = DispatchQueue(label: "com.madeira.logtail", qos: .utility)
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var lineBuffer: [UInt8] = []
    private var lineCursor = 0
    private var lastSize: off_t = 0
    private var displayPaused = false

    func setDisplayPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, self.displayPaused != paused else { return }
            self.displayPaused = paused
            if paused {
                if let s = self.source, !self.sourceSuspended { s.suspend(); self.sourceSuspended = true }
                if let t = self.pollTimer, !self.timerSuspended { t.suspend(); self.timerSuspended = true }
            } else {
                // Hidden lines remain in the file, but need not be parsed later.
                if self.fd >= 0 { lseek(self.fd, 0, SEEK_END) }
                self.lineBuffer.removeAll(keepingCapacity: true)
                self.lineCursor = 0
                if let s = self.source, self.sourceSuspended { s.resume(); self.sourceSuspended = false }
                if let t = self.pollTimer, self.timerSuspended { t.resume(); self.timerSuspended = false }
            }
        }
    }

    init(path: String, onLine: @escaping (String) -> Void) {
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
            self?.openAndWatch()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.displayPaused = false
            if let s = self.source {
                if self.sourceSuspended { s.resume(); self.sourceSuspended = false }
                s.cancel()
                self.source = nil
            }
            if let t = self.pollTimer {
                if self.timerSuspended { t.resume(); self.timerSuspended = false }
                t.cancel()
                self.pollTimer = nil
            }
            // Cancel handler owns close(fdToClose) so deinit cannot leak and stop cannot double-close.
            self.fd = -1
        }
    }

    private func openAndWatch() {
        // Open for reading; allow blocking but we'll read incrementally
        fd = open(path, O_RDONLY | O_NONBLOCK)
        if fd < 0 {
            // File may not exist yet — retry after delay
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.openAndWatch()
            }
            return
        }

        // Seek to start so we get the whole log (so the UI matches the file)
        lseek(fd, 0, SEEK_SET)
        lastSize = 0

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
        while true {
            let n = readBuffer.withUnsafeMutableBytes { ptr in
                read(fd, ptr.baseAddress, ptr.count)
            }
            if n <= 0 { break }
            lineBuffer.append(contentsOf: readBuffer[0..<n])
            flushLines()
        }
    }

    // Wave 8: cursor-based line slicing eliminates O(N^2) removeSubrange shifting.
    private func flushLines() {
        let count = lineBuffer.count
        while lineCursor < count, let nlIdx = lineBuffer[lineCursor..<count].firstIndex(of: 0x0A) {
            if nlIdx > lineCursor,
               let line = String(bytes: lineBuffer[lineCursor..<nlIdx], encoding: .utf8),
               !line.isEmpty {
                onLine(line)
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
