// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin
import CryptoKit

enum DeckFileError: LocalizedError, Equatable {
    case path, changed, unsupported, duplicate, space, limit, archive, format, busy, recovery, storage
    case message(String)

    var errorDescription: String? {
        switch self {
        case .path: "文件名不符合 Windows 规则，或路径超出了当前游戏目录。"
        case .changed: "目录或文件已变化。请重新打开游戏文件，确认外置存储仍已连接。"
        case .unsupported: "请使用普通文件或文件夹。无法处理链接、共享硬链接或特殊文件。"
        case .duplicate: "存在同名文件、重复路径或文件与文件夹冲突。请先重命名。"
        case .space: "可用空间不足。请留出解压、写入和恢复原件所需的空间。"
        case .limit: "内容过大、目录过深或文件过多。请分批处理。"
        case .archive: "压缩包不完整、已加密或采用了不支持的格式。未安装其中的文件。"
        case .format: "请选择完整的 x86 或 x64 Windows EXE 文件，不能直接运行 DLL 或压缩包。"
        case .busy: "游戏或文件正忙。请等下载、更新和运行结束后再试。"
        case .recovery: "上次写入尚未完成，或文件已被其他程序更改。请先检查备份，勿覆盖新文件。"
        case .storage: "无法读写文件。请检查存储空间、访问权限和设备连接。"
        case .message(let text): text
        }
    }

    static var system: Self {
        switch errno {
        case ENOSPC, EDQUOT: .space
        case ENOENT, ENOTDIR, ESTALE: .changed
        case ELOOP: .unsupported
        case EEXIST, ENOTEMPTY: .duplicate
        default: .storage
        }
    }

    static func text(_ error: Error) -> String {
        if error is CancellationError { return "操作已取消。" }
        return (error as? Self)?.errorDescription ?? Self.storage.localizedDescription
    }
}

/// A Windows-compatible path relative to ONE library entry. Never pass an
/// archive name or a Windows path directly to Foundation's URL resolution.
struct DeckFilePath: Hashable, Sendable {
    static let vault = ".ideck-changes"
    static let root = Self()
    let parts: [String]
    var name: String { parts.last ?? "" }
    var string: String { parts.joined(separator: "/") }
    var key: String { Self.fold(string) }
    var parent: Self { Self(valid: Array(parts.dropLast())) }
    var isRoot: Bool { parts.isEmpty }

    private init(valid: [String] = []) { parts = valid }

    static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive],
                                                           locale: Locale(identifier: "en_US_POSIX"))
    }

    static func component(_ raw: String) throws -> String {
        let name = raw.precomposedStringWithCanonicalMapping
        let stem = fold(String(name.prefix { $0 != "." }).trimmingCharacters(in: .whitespaces))
        guard !name.isEmpty, name.utf8.count <= 255, name.utf16.count <= 255,
              !name.hasSuffix(" "), !name.hasSuffix("."), fold(name) != vault,
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 ||
                  (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value) ||
                  "\\/:*?\"<>|".unicodeScalars.contains($0) }),
              !["con","prn","nul","aux","conin$","conout$","clock$"].contains(stem),
              !((stem.hasPrefix("lpt") || stem.hasPrefix("com")) && stem.count == 4 &&
                "0123456789¹²³".contains(stem.last!)) else { throw DeckFileError.path }
        return name
    }

    init(_ raw: String) throws {
        let path = raw.replacingOccurrences(of: "\\", with: "/")
        guard !path.isEmpty, path.utf8.count <= 960 else { throw DeckFileError.path }
        let names = path.components(separatedBy: "/")
        guard names.count <= 48 else { throw DeckFileError.limit }
        self.init(valid: try names.map(Self.component))
    }

    func child(_ name: String) throws -> Self {
        let path = Self(valid: parts + [try Self.component(name)])
        guard path.parts.count <= 48, path.string.utf8.count <= 960 else { throw DeckFileError.limit }
        return path
    }

    func appending(_ other: Self) throws -> Self {
        try other.parts.reduce(self) { try $0.child($1) }
    }

    func contains(_ other: Self) -> Bool { isRoot || other.key == key || other.key.hasPrefix(key + "/") }
}

struct DeckFileStamp: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let directory: Bool
    let size: Int64
    let seconds: Int
    let nanos: Int

    init(_ status: stat) throws {
        let kind = status.st_mode & S_IFMT
        guard kind == S_IFDIR || (kind == S_IFREG && status.st_nlink == 1) else { throw DeckFileError.unsupported }
        device = status.st_dev
        inode = status.st_ino
        directory = kind == S_IFDIR
        size = directory ? 0 : status.st_size
        seconds = directory ? 0 : status.st_mtimespec.tv_sec
        nanos = directory ? 0 : status.st_mtimespec.tv_nsec
    }

    static func read(_ fd: Int32) throws -> Self {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw DeckFileError.system }
        return try Self(value)
    }
}

struct DeckFileItem: Identifiable, Sendable {
    let path: DeckFilePath
    let stamp: DeckFileStamp
    var id: String { path.string }
    var name: String { path.name }
    var folder: Bool { stamp.directory }
    var ext: String { folder ? "" : (name as NSString).pathExtension.lowercased() }
    var archive: Bool { ["zip", "7z"].contains(ext) }
    var patch: Bool { ["xdelta", "xdelta3", "vcdiff"].contains(ext) }
    var font: Bool { ["ttf", "otf", "ttc"].contains(ext) }
}

struct DeckFileListing: Sendable {
    let items: [DeckFileItem]
    let skipped: Int
    let free: Int64?
}

/// Keep a handle on each parent while looking up its child. O_NOFOLLOW on
/// the final file alone does not protect against a replaced subdirectory.
struct DeckFileRoot: Sendable {
    let url: URL
    let windows: String
    let identity: DeckFileStamp
    private let excluded: [DeckFilePath]

    init(base: URL, relative: DeckFilePath, windows: String, excluded: [DeckFilePath] = []) throws {
        guard base.isFileURL, !relative.isRoot, windows.count >= 3, windows.dropFirst().hasPrefix(":\\"),
              let drive = windows.first, drive.isASCII, drive.isLetter else { throw DeckFileError.path }
        let folder = try DeckFilePath(String(windows.dropFirst(3)))
        self.windows = String(drive).uppercased() + ":\\" + folder.parts.joined(separator: "\\")
        self.excluded = excluded
        let anchor = base.resolvingSymlinksInPath().standardizedFileURL
        url = relative.parts.reduce(anchor) { $0.appendingPathComponent($1, isDirectory: true) }
        let fd = try Self.walk(anchor, relative.parts)
        defer { close(fd) }
        identity = try DeckFileStamp.read(fd)
    }

    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW

    func matches(_ other: Self) -> Bool {
        identity == other.identity && windows == other.windows && url.standardizedFileURL == other.url.standardizedFileURL
            && Set(excluded) == Set(other.excluded)
    }

    private static func walk(_ base: URL, _ parts: [String]) throws -> Int32 {
        var fd = Darwin.open(base.path, directoryFlags)
        guard fd >= 0 else { throw DeckFileError.system }
        for part in parts {
            let next = openat(fd, part, directoryFlags)
            if next < 0 {
                let error = DeckFileError.system
                close(fd)
                throw error
            }
            close(fd)
            fd = next
        }
        return fd
    }

    func check(_ path: DeckFilePath, subtree: Bool = false) throws {
        guard !excluded.contains(where: { $0.contains(path) || (subtree && path.contains($0)) })
        else { throw DeckFileError.path }
    }

    func withRoot<T>(_ body: (Int32) throws -> T) throws -> T {
        let fd = try Self.walk(url, [])
        defer { close(fd) }
        guard try DeckFileStamp.read(fd) == identity else { throw DeckFileError.changed }
        return try body(fd)
    }

    static func folder<T>(_ fd: Int32, _ name: String, create: Bool = false, _ body: (Int32) throws -> T) throws -> T {
        if create && mkdirat(fd, name, 0o700) != 0 && errno != EEXIST { throw DeckFileError.system }
        let next = openat(fd, name, directoryFlags)
        guard next >= 0 else { throw DeckFileError.system }
        defer { close(next) }
        return try body(next)
    }

    func withFolder<T>(_ path: DeckFilePath, _ body: (Int32) throws -> T) throws -> T {
        try check(path)
        return try withRoot { root in
            func descend(_ fd: Int32, _ parts: ArraySlice<String>) throws -> T {
                guard let part = parts.first else { return try body(fd) }
                return try Self.folder(fd, part) { try descend($0, parts.dropFirst()) }
            }
            return try descend(root, path.parts[...])
        }
    }

    static func stamp(_ dir: Int32, _ name: String) throws -> DeckFileStamp? {
        var s = stat()
        if fstatat(dir, name, &s, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw DeckFileError.system
        }
        return try DeckFileStamp(s)
    }

    func stamp(_ path: DeckFilePath) throws -> DeckFileStamp? {
        try check(path)
        if path.isRoot { return identity }
        return try withFolder(path.parent) { try Self.stamp($0, path.name) }
    }

    func windowsPath(_ path: DeckFilePath) -> String {
        ([windows] + path.parts).joined(separator: "\\")
    }

    func localURL(_ path: DeckFilePath) throws -> URL {
        guard try stamp(path) != nil else { throw DeckFileError.changed }
        return path.parts.reduce(url) { $0.appendingPathComponent($1) }
    }

    func read(_ item: DeckFileItem) throws -> FileHandle {
        guard !item.folder else { throw DeckFileError.unsupported }
        try check(item.path)
        return try withFolder(item.path.parent) { dir in
            let fd = openat(dir, item.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw DeckFileError.system }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard try DeckFileStamp.read(fd) == item.stamp else { throw DeckFileError.changed }
            return handle
        }
    }

    static func names(_ dir: Int32) throws -> [String] {
        try names(dir, limit: 100_000)
    }

    static func names(_ dir: Int32, limit: Int) throws -> [String] {
        let fd = openat(dir, ".", directoryFlags)
        guard fd >= 0 else { throw DeckFileError.system }
        guard let stream = fdopendir(fd) else { close(fd); throw DeckFileError.storage }
        defer { closedir(stream) }
        var names = [String]()
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw DeckFileError.system }
                break
            }
            let record = entry.pointee
            let name = withUnsafeBytes(of: record.d_name) { bytes in
                String(bytes: bytes.prefix(Int(record.d_namlen)), encoding: .utf8)
            }
            guard let name else { throw DeckFileError.unsupported }
            if name == "." || name == ".." { continue }
            guard names.count < limit else { throw DeckFileError.limit }
            names.append(name)
        }
        return names
    }

    func list(_ path: DeckFilePath) throws -> DeckFileListing {
        try withFolder(path) { dir in
            var items = [DeckFileItem]()
            var skipped = 0
            for name in try Self.names(dir) {
                try Task.checkCancellation()
                // A nested vault belongs to another installation. Keep it
                // hidden, but count it so recursive operations fail closed.
                if path.isRoot && DeckFilePath.fold(name) == DeckFilePath.vault { continue }
                guard let child = try? path.child(name), (try? check(child)) != nil,
                      let stamp = try? Self.stamp(dir, name) else { skipped += 1; continue }
                items.append(.init(path: child, stamp: stamp))
            }
            items.sort {
                if $0.folder != $1.folder { return $0.folder }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return DeckFileListing(items: items, skipped: skipped, free: Self.free(dir))
        }
    }

    /// Directories keep their inode when children change. Record the whole
    /// tree's metadata for a rename or a recoverable delete, including names.
    /// Use relative names so the same tree can be checked after a rename.
    func inventory(_ item: DeckFileItem) throws -> [String: DeckFileStamp]? {
        try check(item.path, subtree: true)
        guard try stamp(item.path) == item.stamp else { throw DeckFileError.changed }
        guard item.folder else { return nil }
        return try withFolder(item.path) { fd in
            guard try DeckFileStamp.read(fd) == item.stamp else { throw DeckFileError.changed }
            var tree = [String: DeckFileStamp]()
            try Self.walkFiles(fd, parent: .root) { _, path, stamp in
                guard tree.updateValue(stamp, forKey: path.string) == nil else { throw DeckFileError.duplicate }
            }
            return tree
        }
    }

    /// Postorder visitor, rooted at a held directory, with neither symlink nor
    /// mount traversal. Only actual directory entries are passed to the caller.
    static func walkFiles(_ folder: Int32, parent: DeckFilePath,
                          visit: (Int32, DeckFilePath, DeckFileStamp) throws -> Void) throws {
        var remaining = 39_999
        let device = try DeckFileStamp.read(folder).device
        func walk(_ fd: Int32, _ path: DeckFilePath) throws {
            let names = try Self.names(fd, limit: remaining)
            remaining -= names.count
            for name in names {
                try Task.checkCancellation()
                let child = try path.child(name)
                guard let item = try Self.stamp(fd, name), item.device == device else { throw DeckFileError.changed }
                if item.directory {
                    try Self.folder(fd, name) { next in
                        guard try DeckFileStamp.read(next) == item else { throw DeckFileError.changed }
                        try walk(next, child)
                    }
                }
                try visit(fd, child, item)
            }
        }
        try walk(folder, parent)
    }

    static func free(_ dir: Int32) -> Int64? {
        var info = statfs()
        guard fstatfs(dir, &info) == 0, info.f_bsize > 0 else { return nil }
        return Int64(clamping: info.f_bavail) * Int64(info.f_bsize)
    }

    func sha256(_ item: DeckFileItem) throws -> String {
        let handle = try read(item)
        defer { try? handle.close() }
        var digest = SHA256()
        while let bytes = try handle.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            digest.update(data: bytes)
        }
        guard try DeckFileStamp.read(handle.fileDescriptor) == item.stamp else { throw DeckFileError.changed }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
