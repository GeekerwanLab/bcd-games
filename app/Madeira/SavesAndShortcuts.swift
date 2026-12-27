// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Modified 2026-12-27 for GLaDiOS to preserve redirected save roots, report read errors and isolate exports.
// Modified 2026-12-27 for GLaDiOS to reject empty exports and preserve all 65,535 entries for Restore.
//
// Two things players of other Windows game launchers expect:
//
// * Save backups. A game's progress lives in the Wine prefix (C:\users\...),
//   which a prefix reset, an experiment or a reinstall under another bundle
//   id takes with it. Settings › Saves writes every Windows user's Documents,
//   Saved Games and AppData (caches, and Valve's client and web caches, left
//   out) into one zip to keep in Files or iCloud Drive, and puts one back.
// * Home Screen shortcuts. madeira://play?exe=<Windows path> starts that game
//   if it is in the library (after JIT, like Play on its details page). Game
//   details copies the link; the Shortcuts app turns it into a Home Screen icon.

import Foundation
import Darwin
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Compression
import zlib

// MARK: - Shortcut links

final class ShortcutRouter: ObservableObject {
    static let shared = ShortcutRouter()

    /// A Windows path waiting for the library to launch it.
    @Published var pendingExe: String?

    static func link(for windowsPath: String) -> String {
        var c = URLComponents()
        c.scheme = "bcd"
        c.host = "play"
        c.queryItems = [URLQueryItem(name: "exe", value: windowsPath)]
        return c.string ?? "bcd://play"
    }

    func handle(_ url: URL) {
        guard ["bcd", "madeira"].contains(url.scheme?.lowercased() ?? ""), url.host?.lowercased() == "play",
              let exe = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "exe" })?.value, !exe.isEmpty else { return }
        LogStore.shared.log("[shortcut] asked to start \(exe)")
        pendingExe = exe
    }
}

// MARK: - Zip writing (stored)

/// Uncompressed ZIP. The whole-drive backup keeps its size and file count
/// limits. Only the final entry count can require ZIP64 end records.
final class SaveZipWriter {
    static let maxEntries = 0xFFFF
    var isFull: Bool { count >= Self.maxEntries }
    private let handle: FileHandle
    private var central = Data()
    private(set) var count = 0
    private(set) var offset: UInt64 = 0

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    private static func le16(_ v: Int) -> Data { var x = UInt16(truncatingIfNeeded: v).littleEndian; return Data(bytes: &x, count: 2) }
    private static func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
    private static func le64(_ v: UInt64) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 8) }

    func add(name: String, data: Data) throws {
        guard !isFull else { throw CocoaError(.fileWriteUnknown) }
        let n = Data(name.utf8)
        let crc = data.withUnsafeBytes { raw -> UInt32 in
            UInt32(crc32(0, raw.bindMemory(to: Bytef.self).baseAddress, uInt(raw.count)))
        }
        let size = UInt32(data.count)
        // Version 2.0, UTF-8 names (bit 11), stored, 1980-01-01 00:00.
        var local = Data()
        local += Self.le32(0x0403_4b50); local += Self.le16(20); local += Self.le16(0x0800)
        local += Self.le16(0); local += Self.le16(0); local += Self.le16(0x21)
        local += Self.le32(crc); local += Self.le32(size); local += Self.le32(size)
        local += Self.le16(n.count); local += Self.le16(0); local += n
        var cd = Data()
        cd += Self.le32(0x0201_4b50); cd += Self.le16(20); cd += Self.le16(20); cd += Self.le16(0x0800)
        cd += Self.le16(0); cd += Self.le16(0); cd += Self.le16(0x21)
        cd += Self.le32(crc); cd += Self.le32(size); cd += Self.le32(size)
        cd += Self.le16(n.count); cd += Self.le16(0); cd += Self.le16(0)
        cd += Self.le16(0); cd += Self.le16(0); cd += Self.le32(0)
        cd += Self.le32(UInt32(offset)); cd += n
        try handle.write(contentsOf: local)
        try handle.write(contentsOf: data)
        offset += UInt64(local.count + data.count)
        central += cd
        count += 1
    }

    func finish() throws {
        var end = Data()
        if count == 0xFFFF {
            // Restore treats the classic 16-bit count as a ZIP64 marker here.
            // Single disk, version 4.5, no extensible data or per-file changes.
            end += Self.le32(0x0606_4b50); end += Self.le64(44)
            end += Self.le16(45); end += Self.le16(45)
            end += Self.le32(0); end += Self.le32(0)
            end += Self.le64(UInt64(count)); end += Self.le64(UInt64(count))
            end += Self.le64(UInt64(central.count)); end += Self.le64(offset)
            // The locator points just past the central directory.
            end += Self.le32(0x0706_4b50); end += Self.le32(0)
            end += Self.le64(offset + UInt64(central.count)); end += Self.le32(1)
        }
        end += Self.le32(0x0605_4b50); end += Self.le16(0); end += Self.le16(0)
        end += Self.le16(count); end += Self.le16(count)
        end += Self.le32(UInt32(central.count)); end += Self.le32(UInt32(offset)); end += Self.le16(0)
        try handle.write(contentsOf: central)
        try handle.write(contentsOf: end)
        try handle.close()
    }
}

// MARK: - Zip reading (stored and deflate, zip64 aware)

/// Reads the backup back, or a zip of the same files made elsewhere (the
/// Files app's Compress writes deflate). The file is memory-mapped, not read.
struct SaveZipReader {
    struct Entry { let name: String; let method: Int; let compressedSize: Int; let size: Int; let localOffset: Int }

    private let data: Data
    let entries: [Entry]

    init(url: URL) throws {
        let b = try Data(contentsOf: url, options: .alwaysMapped)
        data = b
        func fail(_ m: String) -> Error { LibraryError.message(m) }
        func u16(_ o: Int) throws -> Int {
            guard o >= 0, o + 2 <= b.count else { throw fail("此 ZIP 文件不完整。") }
            return Int(b[b.startIndex + o]) | Int(b[b.startIndex + o + 1]) << 8
        }
        func u32(_ o: Int) throws -> Int { let lo = try u16(o), hi = try u16(o + 2); return lo | hi << 16 }
        func u64(_ o: Int) throws -> Int {
            let lo = try u32(o), hi = try u32(o + 4)
            guard hi < 0x10000 else { throw fail("压缩文件过大，无法读取。") }
            return lo | hi << 32
        }
        guard b.count >= 22 else { throw fail("This file isn't a zip archive.") }
        var eocd = -1
        var p = b.count - 22
        let lowest = max(0, b.count - 22 - 65_535)
        while p >= lowest {
            if try u32(p) == 0x0605_4b50 { eocd = p; break }
            p -= 1
        }
        guard eocd >= 0 else { throw fail("This file isn't a zip archive.") }
        var count = try u16(eocd + 10)
        var cdOffset = try u32(eocd + 16)
        if count == 0xFFFF || cdOffset == 0xFFFF_FFFF {
            let loc = eocd - 20
            guard try u32(loc) == 0x0706_4b50 else { throw fail("The zip64 record in this file is damaged.") }
            let z = try u64(loc + 8)
            guard try u32(z) == 0x0606_4b50 else { throw fail("The zip64 record in this file is damaged.") }
            count = try u64(z + 32)
            cdOffset = try u64(z + 48)
        }
        var list: [Entry] = []
        var q = cdOffset
        for _ in 0..<count {
            guard try u32(q) == 0x0201_4b50 else { throw fail("The zip's central directory is damaged.") }
            let method = try u16(q + 10)
            var csize = try u32(q + 20)
            var usize = try u32(q + 24)
            let nlen = try u16(q + 28), elen = try u16(q + 30), clen = try u16(q + 32)
            var loff = try u32(q + 42)
            guard q + 46 + nlen <= b.count else { throw fail("此 ZIP 文件不完整。") }
            let start = b.startIndex + q + 46
            let name = String(decoding: b[start..<(start + nlen)], as: UTF8.self)
            // zip64 extra field: the 0xFFFFFFFF fields, in this order.
            var x = q + 46 + nlen
            let xend = x + elen
            while x + 4 <= xend {
                let id = try u16(x), len = try u16(x + 2)
                if id == 0x0001 {
                    var f = x + 4
                    if usize == 0xFFFF_FFFF { usize = try u64(f); f += 8 }
                    if csize == 0xFFFF_FFFF { csize = try u64(f); f += 8 }
                    if loff == 0xFFFF_FFFF { loff = try u64(f) }
                }
                x += 4 + len
            }
            list.append(Entry(name: name, method: method, compressedSize: csize, size: usize, localOffset: loff))
            q += 46 + nlen + elen + clen
        }
        entries = list
    }

    func extract(_ e: Entry) throws -> Data {
        let b = data
        let o = e.localOffset
        guard o >= 0, o + 30 <= b.count,
              b[b.startIndex + o] == 0x50, b[b.startIndex + o + 1] == 0x4b,
              b[b.startIndex + o + 2] == 0x03, b[b.startIndex + o + 3] == 0x04 else {
            throw LibraryError.message("压缩包内的 \(e.name) 已损坏。")
        }
        let nlen = Int(b[b.startIndex + o + 26]) | Int(b[b.startIndex + o + 27]) << 8
        let elen = Int(b[b.startIndex + o + 28]) | Int(b[b.startIndex + o + 29]) << 8
        let start = o + 30 + nlen + elen
        guard e.compressedSize >= 0, start + e.compressedSize <= b.count else { throw LibraryError.message("此 ZIP 文件不完整。") }
        let src = b.subdata(in: (b.startIndex + start)..<(b.startIndex + start + e.compressedSize))
        switch e.method {
        case 0:
            return src
        case 8:
            if e.size == 0 { return Data() }
            var out = Data(count: e.size)
            let written: Int = out.withUnsafeMutableBytes { dst in
                src.withUnsafeBytes { s in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                          let sp = s.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, e.size, sp, s.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == e.size else { throw LibraryError.message("GLaDiOS 无法解压 \(e.name)。") }
            return out
        default:
            throw LibraryError.message("\(e.name) 使用了 GLaDiOS 不支持的 ZIP 压缩方法 \(e.method)。")
        }
    }
}

// MARK: - Save backups

enum SaveBackup {
    /// Folders under each C:\users\<name> that hold saves and settings.
    static let roots = ["Documents", "Saved Games", "AppData/Roaming", "AppData/LocalLow", "AppData/Local"]
    /// Folder names that are caches or Windows' own files, never saves.
    /// "steam" and "htmlcache": the Steam client Madeira Dock runs keeps its sign-in
    /// state (local.vdf) and web cookies under AppData\Local\Steam; never in a backup.
    static let skipped: Set<String> = ["madeira", "temp", "shadercache", "d3dscache", "nvidia", "microsoft",
                                       "cache", "caches", "crashdumps", "logs", "webcache", "steam", "htmlcache"]
    static let maxFile = 256 << 20
    static let maxTotal: UInt64 = 3_500 << 20

    struct BackupResult { let url: URL; let files: Int; let bytes: UInt64; let leftOut: Int }

    /// Writes the zip into the temporary directory; entries are named from
    /// drive_c ("users/<name>/Documents/..."), which is where restore puts them.
    static func backup() throws -> BackupResult {
        let fm = FileManager.default
        let drive = LibraryModel.drive.resolvingSymlinksInPath()
        // Windows profiles and their configured save roots may be redirected.
        // Only enter a real directory below this drive, on the same volume.
        func configuredDirectory(_ url: URL) throws -> URL? {
            let type: FileAttributeType?
            do {
                type = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
            guard type == .typeSymbolicLink else { return type == .typeDirectory ? url : nil }
            let target = url.resolvingSymlinksInPath()
            let info = [NSFilePathErrorKey: url.path]
            guard target.path != url.path else { throw CocoaError(.fileReadUnknown, userInfo: info) }
            guard target.path.hasPrefix(drive.path + "/"), !url.path.hasPrefix(target.path + "/") else {
                throw CocoaError(.fileReadNoPermission, userInfo: info)
            }
            let attributes = try fm.attributesOfItem(atPath: target.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileReadUnknown, userInfo: info)
            }
            guard let volume = attributes[.systemNumber] as? NSNumber,
                  volume == (try fm.attributesOfItem(atPath: drive.path)[.systemNumber] as? NSNumber) else {
                throw CocoaError(.fileReadNoPermission, userInfo: info)
            }
            return target
        }
        guard let users = try configuredDirectory(drive.appendingPathComponent("users", isDirectory: true))
        else { throw LibraryError.message("尚未设置 Windows 驱动器。") }
        let directory = fm.temporaryDirectory
        let stem = "GLaDiOS-saves-\(BCDFormat.fileStamp(Date(), seconds: false))"
        let partial = directory.appendingPathComponent(".partial-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: partial) }
        let zip = try SaveZipWriter(url: partial)
        var leftOut = 0
        func visit(_ dir: URL, base: String) throws {
            let path = dir.path
            for rel in try fm.contentsOfDirectory(atPath: path) {
                let attributes = try fm.attributesOfItem(atPath: path + "/" + rel)
                let type = attributes[.type] as? FileAttributeType
                if type == .typeDirectory {
                    if !skipped.contains(rel.lowercased()) {
                        try visit(dir.appendingPathComponent(rel, isDirectory: true), base: base + "/" + rel)
                    }
                } else if type == .typeRegular {
                    let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                    if size > maxFile || zip.offset + UInt64(size) > maxTotal || zip.isFull { leftOut += 1; continue }
                    let data = try Data(contentsOf: dir.appendingPathComponent(rel))
                    try zip.add(name: base + "/" + rel, data: data)
                }
            }
        }
        // Prefer the ordinary Windows path when a link aliases an existing
        // root. Independent redirects keep their logical users/... ZIP path.
        var covered = Set<String>()
        var selected: [(dir: URL, base: String, redirected: Bool)] = []
        for user in try fm.contentsOfDirectory(atPath: users.path) {
            let profile = users.appendingPathComponent(user, isDirectory: true)
            guard let home = try configuredDirectory(profile) else { continue }
            nextRoot: for root in roots {
                var dir = home
                for part in root.split(separator: "/") {
                    let child = dir.appendingPathComponent(String(part), isDirectory: true)
                    guard let folder = try configuredDirectory(child) else { continue nextRoot }
                    dir = folder
                }
                let base = "users/\(user)/\(root)"
                let redirected = dir.path != profile.appendingPathComponent(root, isDirectory: true).path
                if !redirected { covered.insert(dir.path) }
                selected.append((dir, base, redirected))
            }
        }
        for item in selected {
            if item.redirected && !covered.insert(item.dir.path).inserted { continue }
            try visit(item.dir, base: item.base)
        }
        guard zip.count > 0 else {
            let text = AutoTuneText()
            throw LibraryError.message(leftOut == 0
                ? text.deckText("没有可备份的存档。", "There are no save files to back up.")
                : text.deckText("所有存档都超过了备份大小限制。", "All save files exceed the backup size limit."))
        }
        try zip.finish()
        // Settings and game details can export simultaneously. Claim each
        // name atomically so neither share can replace the other's file.
        func publish(to url: URL) throws {
            guard renamex_np(partial.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        var out = directory.appendingPathComponent(stem + ".zip")
        do {
            try publish(to: out)
        } catch POSIXError.EEXIST {
            out = directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).zip")
            try publish(to: out)
        }
        LogStore.shared.log("[saves] backup: \(zip.count) files, \(zip.offset) bytes, \(leftOut) left out")
        return BackupResult(url: out, files: zip.count, bytes: zip.offset, leftOut: leftOut)
    }

    /// Puts a backup's files back (overwriting). Only entries under users/.
    static func restore(from url: URL) throws -> Int {
        let drive = LibraryModel.drive
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let zip = try SaveZipReader(url: url)
        let fm = FileManager.default
        var n = 0
        for e in zip.entries where !e.name.hasSuffix("/") {
            let parts = e.name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, parts[0].lowercased() == "users",
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
            let dst = parts.reduce(drive) { $0.appendingPathComponent($1) }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try zip.extract(e).write(to: dst, options: .atomic)
            n += 1
        }
        if n == 0 { throw LibraryError.message("压缩包中没有存档，缺少 users/ 文件夹。") }
        LogStore.shared.log("[saves] restored \(n) files from \(url.lastPathComponent)")
        return n
    }
}
