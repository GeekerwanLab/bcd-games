// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Darwin
import Foundation

/// EA can leave its sign-in window blank after the web page loses contact
/// with the desktop client. Only the in-game menu asks about this failure.
/// No account state, page content, file handles or log lines survive the check.
struct DeckEALoginWindow {
    private let prefix: URL
    private let device: dev_t
    private let inode: ino_t
    private let offset: off_t

    private static func openLog(_ prefix: URL) -> (Int32, stat)? {
        // Follow no guest links, including intermediate folders. Never open
        // a pipe for blocking I/O, or read a file shared through a hard link.
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var directory = open(prefix.path, flags | O_DIRECTORY)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for path in ["drive_c", "ProgramData", "EA Desktop", "Logs"] {
            let next = openat(directory, path, flags | O_DIRECTORY)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let fd = openat(directory, "EADesktop.log", flags)
        guard fd >= 0 else { return nil }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size >= 0 else {
            close(fd)
            return nil
        }
        return (fd, s)
    }

    // Mark the existing end before the selected Steam-to-EA launch. If the
    // client rotates the log, skip this hint rather than using a previous run.
    init?(prefix: URL) {
        guard let (fd, s) = Self.openLog(prefix) else { return nil }
        close(fd)
        self.prefix = prefix
        device = s.st_dev
        inode = s.st_ino
        offset = s.st_size
    }

    func missedCallback() -> Bool {
        guard let (fd, s) = Self.openLog(prefix) else { return false }
        defer { close(fd) }
        guard s.st_dev == device, s.st_ino == inode, s.st_size > offset else { return false }
        let count = Int(min(2048, s.st_size - offset))
        let start = s.st_size - off_t(count)
        var bytes = Data(count: count)
        let n = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, start) }
        var end = stat()
        guard n == count, fstat(fd, &end) == 0, end.st_nlink == 1, end.st_size == s.st_size,
              bytes.last == 10 else { return false }
        if start > offset {
            guard let newline = bytes.firstIndex(of: 10) else { return false }
            bytes.removeSubrange(...newline)
        }
        // Look for a consecutive pair of console errors. A network outage,
        // a login prompt, or a successfully loaded page alone means nothing.
        bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for i in raw.indices where (65...90).contains(raw[i]) { raw[i] += 32 }
        }
        // A periodic offline telemetry record can follow the two errors while
        // the empty window stays open. Any other activity retires this notice.
        var lines = bytes.split(separator: 10).suffix(3)
        if let last = lines.last, Self.matches(last, ["service", "telemetry", "offline"]) {
            lines = lines.dropLast()
        }
        guard lines.count >= 2, let channel = lines.dropLast().last, let page = lines.last else { return false }
        return Self.matches(channel, ["qrc:///webchannel/qwebchannel", ".js", "[error]", "could not connect", "webchannel"])
            && Self.matches(page, ["qrc:/html/login_success", ".html", "]", "typeerror:",
                                    "cannot read properties of undefined", "reading", "loginsuccess"])
    }

    private static func matches(_ line: Data, _ parts: [String]) -> Bool {
        var start = line.startIndex
        for part in parts {
            guard let match = line.range(of: Data(part.utf8), in: start..<line.endIndex) else { return false }
            start = match.upperBound
        }
        return true
    }
}
#endif
