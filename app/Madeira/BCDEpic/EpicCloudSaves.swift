// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
//
// Clean-room Swift implementation of the Epic Games DataStorage cloud-save wire format
// (ChunkV4 v3 binary chunks, binary save manifests, Wine prefix path resolution, three-way
// sync decision planner, and atomic download/upload orchestration). Written from published
// protocol facts with no third-party GPL-without-exception code; avoids ICU DateFormatter
// and URLSession.shared.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import zlib

enum EpicContentError: LocalizedError {
    case invalid(String)
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalid(let reason):
            return reason
        case .httpStatus(let code):
            return "Epic download failed (HTTP \(code)). Try again."
        }
    }
}

// MARK: - Little-Endian Binary Buffer

/// Sequential little-endian encoder for Epic Games binary chunk and manifest frames.
struct EpicWriter {
    private(set) var bytes: [UInt8] = []

    var data: Data { Data(bytes) }

    mutating func u8(_ value: Int) {
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func u32(_ value: Int) {
        var le = UInt32(truncatingIfNeeded: value).littleEndian
        withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
    }

    mutating func i32(_ value: Int32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
    }

    mutating func u64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
    }

    mutating func raw(_ payload: Data) {
        bytes.append(contentsOf: payload)
    }

    /// Encodes an Unreal Engine FString:
    /// - empty: `0`
    /// - ASCII: positive length including NUL terminator + UTF-8 bytes + `0x00`
    /// - non-ASCII: negative UTF-16 code-unit count (including NUL) + UTF-16LE + `0x0000`
    mutating func string(_ text: String) {
        guard !text.isEmpty else {
            i32(0)
            return
        }
        if text.unicodeScalars.allSatisfy(\.isASCII) {
            i32(Int32(text.utf8.count + 1))
            bytes.append(contentsOf: text.utf8)
            bytes.append(0)
        } else {
            let units = Array(text.utf16)
            i32(-Int32(units.count + 1))
            for unit in units {
                bytes.append(UInt8(unit & 0xFF))
                bytes.append(UInt8(unit >> 8))
            }
            bytes.append(contentsOf: [0, 0])
        }
    }

    /// Reserves a 4-byte section length prefix and returns its offset for `close(_:)`.
    mutating func open() -> Int {
        let start = bytes.count
        u32(0)
        return start
    }

    /// Backfills the total byte count (inclusive of the 4-byte length field) for a section.
    mutating func close(_ start: Int) {
        let total = UInt32(bytes.count - start).littleEndian
        withUnsafeBytes(of: total) { raw in
            for idx in 0..<4 {
                bytes[start + idx] = raw[idx]
            }
        }
    }
}

// MARK: - Pure-Integer UTC Timestamp Codec ("yyyy.MM.dd-HH.mm.ss")

/// Formats and parses Epic save snapshot timestamps in UTC using proleptic Gregorian
/// arithmetic (Howard Hinnant's civil-from-days / days-from-civil formulas), avoiding
/// Foundation/ICU calendar and date formatter objects.
enum EpicBuildTime {
    static func format(_ date: Date) -> String {
        let epochSeconds = Int64(floor(date.timeIntervalSince1970))
        let dayCount = epochSeconds >= 0 ? epochSeconds / 86_400 : (epochSeconds - 86_399) / 86_400
        let secOfDay = epochSeconds - dayCount * 86_400
        let (y, m, d) = civil(dayCount)
        let hh = secOfDay / 3600
        let mm = (secOfDay % 3600) / 60
        let ss = secOfDay % 60
        return String(format: "%04lld.%02lld.%02lld-%02lld.%02lld.%02lld", y, m, d, hh, mm, ss)
    }

    static func parse(_ text: String) -> Date? {
        let utf8 = Array(text.utf8)
        guard utf8.count == 19,
              utf8[4] == 46, utf8[7] == 46, utf8[10] == 45, utf8[13] == 46, utf8[16] == 46 else {
            return nil
        }
        func digits(_ range: Range<Int>) -> Int64? {
            var acc: Int64 = 0
            for idx in range {
                let b = utf8[idx]
                guard b >= 48 && b <= 57 else { return nil }
                acc = acc * 10 + Int64(b - 48)
            }
            return acc
        }
        guard let y = digits(0..<4), let m = digits(5..<7), let d = digits(8..<10),
              let hh = digits(11..<13), let mm = digits(14..<16), let ss = digits(17..<19),
              (1...12).contains(m), (1...31).contains(d),
              (0...23).contains(hh), (0...59).contains(mm), (0...59).contains(ss) else {
            return nil
        }
        let days = daysFromCivil(y, m, d)
        guard civil(days) == (y, m, d) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(days * 86_400 + hh * 3600 + mm * 60 + ss))
    }

    static func daysFromCivil(_ year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
        let adjYear = month <= 2 ? year - 1 : year
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civil(_ days: Int64) -> (Int64, Int64, Int64) {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}

// MARK: - Chunk & Manifest Serializer

enum EpicSaveWriter {
    static let chunkSize = 1024 * 1024
    static let featureLevel = 18

    private static let chunkMagic = 0xB1FE_3AA2
    private static let manifestMagic = 0x44BE_C00C
    private static let chunkHeaderBytes = 66
    private static let manifestHeaderBytes = 41

    /// Precomputed 256-entry table for the ECMA-182 64-bit polynomial (`0xC96C5795D7870F42`).
    private static let hashLookup: [UInt64] = {
        let poly: UInt64 = 0xC96C_5795_D787_0F42
        return (0..<256).map { seed in
            var v = UInt64(seed)
            for _ in 0..<8 {
                v = (v & 1) == 1 ? ((v >> 1) ^ poly) : (v >> 1)
            }
            return v
        }
    }()

    /// Computes Epic's 64-bit rotated-XOR rolling hash over `data`.
    static func rollingHash(_ data: Data) -> UInt64 {
        var state: UInt64 = 0
        for byte in data {
            let rotated = (state << 1) | (state >> 63)
            state = rotated ^ hashLookup[Int(byte)]
        }
        return state
    }

    /// Zlib-compresses `input` using standard RFC 1950 framing.
    static func deflate(_ input: Data) throws -> Data {
        var destCapacity = compressBound(uLong(input.count))
        var buffer = Data(count: Int(destCapacity))
        let rc: Int32 = buffer.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                compress(
                    outPtr.bindMemory(to: Bytef.self).baseAddress,
                    &destCapacity,
                    inPtr.bindMemory(to: Bytef.self).baseAddress,
                    uLong(input.count)
                )
            }
        }
        guard rc == Z_OK else {
            throw EpicContentError.invalid("Could not compress a save chunk.")
        }
        return buffer.prefix(Int(destCapacity))
    }

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { ptr in
            UInt32(zlib.crc32(0, ptr.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)))
        }
    }

    struct BuiltChunk {
        var guid: [UInt32]
        var hash: UInt64
        var sha: Data
        var group: Int
        var file: Data
        var path: String
    }

    /// Encodes a single v3 ChunkV4 file padded to 1 MiB before hashing and zlib compression.
    static func chunk(_ payload: Data, guid: [UInt32]) throws -> BuiltChunk {
        guard payload.count <= chunkSize else {
            throw EpicContentError.invalid("A save chunk is larger than 1 MiB.")
        }
        var block = Data(capacity: chunkSize)
        block.append(payload)
        if block.count < chunkSize {
            block.append(Data(count: chunkSize - block.count))
        }

        let rhash = rollingHash(block)
        let sha1 = EpicCodec.sha1(block)
        let compressed = try deflate(block)

        var frame = EpicWriter()
        frame.u32(chunkMagic)
        frame.u32(3)                      // chunk format version 3
        frame.u32(chunkHeaderBytes)       // fixed 66-byte header
        frame.u32(compressed.count)
        for word in guid { frame.u32(Int(word)) }
        frame.u64(rhash)
        frame.u8(1)                       // stored_as = zlib compressed
        frame.raw(sha1)
        frame.u8(3)                       // hash_type = rolling + SHA-1
        frame.u32(block.count)            // uncompressed byte size
        frame.raw(compressed)

        var rawGUID = Data(capacity: 16)
        for word in guid {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { rawGUID.append(contentsOf: $0) }
        }
        let group = Int(crc32(rawGUID) % 100)
        let hexGUID = guid.map { String(format: "%08X", $0) }.joined()
        let path = String(format: "ChunksV4/%02d/%016llX_%@.chunk", group, rhash, hexGUID)
        return BuiltChunk(guid: guid, hash: rhash, sha: sha1, group: group, file: frame.data, path: path)
    }

    static func randomGUID() -> [UInt32] {
        var rng = SystemRandomNumberGenerator()
        return (0..<4).map { _ in UInt32.random(in: 0...UInt32.max, using: &rng) }
    }

    struct SaveFile {
        var path: String
        var data: Data
    }

    struct Package {
        var manifestPath: String
        var buildVersion: String
        /// Chunks precede the manifest so every referenced chunk exists before the manifest lands.
        var uploads: [(path: String, data: Data)]
        var fileCount: Int
    }

    static func buildVersion(_ date: Date) -> String {
        EpicBuildTime.format(date)
    }

    /// Packs `files` (sorted case-insensitively) into contiguous 1 MiB ChunkV4 blobs plus
    /// a compressed binary save manifest referencing those chunks.
    static func package(
        files: [SaveFile],
        appName: String,
        accountID: String,
        saveFolder: String,
        date: Date,
        guid: () -> [UInt32] = randomGUID
    ) throws -> Package {
        struct SliceRef {
            var guid: [UInt32]
            var offset: Int
            var length: Int
        }
        struct PackedEntry {
            var path: String
            var sha1: Data
            var slices: [SliceRef]
        }

        let ordered = files.sorted { $0.path.lowercased() < $1.path.lowercased() }
        var entries: [PackedEntry] = []
        var chunks: [BuiltChunk] = []
        var activeGUID: [UInt32]?
        var staging = Data()

        func sealStaging() throws {
            guard let gid = activeGUID else { return }
            chunks.append(try chunk(staging, guid: gid))
            activeGUID = nil
            staging.removeAll(keepingCapacity: true)
        }

        for file in ordered {
            var slices: [SliceRef] = []
            var cursor = 0
            while cursor < file.data.count {
                if activeGUID == nil { activeGUID = guid() }
                let take = min(file.data.count - cursor, chunkSize - staging.count)
                slices.append(SliceRef(guid: activeGUID!, offset: staging.count, length: take))
                staging.append(file.data.subdata(in: cursor..<(cursor + take)))
                cursor += take
                if staging.count == chunkSize {
                    try sealStaging()
                }
            }
            entries.append(PackedEntry(path: file.path, sha1: EpicCodec.sha1(file.data), slices: slices))
        }
        try sealStaging()

        let version = buildVersion(date)
        var payload = EpicWriter()

        // 1. Metadata section
        let metaStart = payload.open()
        payload.u8(0)
        payload.u32(featureLevel)
        payload.u8(0)
        payload.u32(0)
        payload.string(appName + accountID)
        payload.string(version)
        payload.string("")
        payload.string("")
        payload.u32(0)
        payload.string("")
        payload.string("")
        payload.string("")
        payload.close(metaStart)

        // 2. ChunkDataList section (structure-of-arrays)
        let chunkStart = payload.open()
        payload.u8(0)
        payload.u32(chunks.count)
        for c in chunks { for w in c.guid { payload.u32(Int(w)) } }
        for c in chunks { payload.u64(c.hash) }
        for c in chunks { payload.raw(c.sha) }
        for c in chunks { payload.u8(c.group) }
        for _ in chunks { payload.u32(chunkSize) }
        for c in chunks { payload.u64(UInt64(c.file.count)) }
        payload.close(chunkStart)

        // 3. FileManifestList section (structure-of-arrays)
        let fileStart = payload.open()
        payload.u8(0)
        payload.u32(entries.count)
        for e in entries { payload.string(e.path) }
        for _ in entries { payload.string("") }
        for e in entries { payload.raw(e.sha1) }
        for _ in entries { payload.u8(0) }
        for _ in entries { payload.u32(0) }
        for e in entries {
            payload.u32(e.slices.count)
            for s in e.slices {
                payload.u32(28)
                for w in s.guid { payload.u32(Int(w)) }
                payload.u32(s.offset)
                payload.u32(s.length)
            }
        }
        payload.close(fileStart)

        // 4. CustomFields section
        let customStart = payload.open()
        payload.u8(0)
        payload.u32(1)
        payload.string("CloudSaveFolder")
        payload.string(saveFolder)
        payload.close(customStart)

        let rawBody = payload.data
        let compressedBody = try deflate(rawBody)

        var manifest = EpicWriter()
        manifest.u32(manifestMagic)
        manifest.u32(manifestHeaderBytes)
        manifest.u32(rawBody.count)
        manifest.u32(compressedBody.count)
        manifest.raw(EpicCodec.sha1(rawBody))
        manifest.u8(1)                    // stored_as = compressed
        manifest.u32(featureLevel)
        manifest.raw(compressedBody)

        let manifestPath = "manifests/\(version).manifest"
        var uploads = chunks.map { (path: $0.path, data: $0.file) }
        uploads.append((path: manifestPath, data: manifest.data))
        return Package(manifestPath: manifestPath, buildVersion: version, uploads: uploads, fileCount: entries.count)
    }
}

// MARK: - Save Folder Filter & Wine Prefix Resolution

struct EpicSaveConfig: Codable, Equatable, Sendable {
    var folder: String
    var include: [String]
    var exclude: [String]

    static func from(customAttributes: [String: Any]?) -> EpicSaveConfig? {
        func attr(_ key: String) -> String? {
            (customAttributes?[key] as? [String: Any])?["value"] as? String
        }
        guard let folder = attr("CloudSaveFolder"), !folder.isEmpty else { return nil }
        func splitList(_ raw: String?) -> [String] {
            guard let raw else { return [] }
            return raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return EpicSaveConfig(
            folder: folder,
            include: splitList(attr("CloudIncludeList")),
            exclude: splitList(attr("CloudExcludeList"))
        )
    }

    static func matches(_ name: String, _ patterns: [String]) -> Bool {
        for pattern in patterns {
            if pattern.hasSuffix("/"), name.hasPrefix(pattern) { return true }
            if name.hasSuffix(pattern) { return true }
            if fnmatch(pattern, name, 0) == 0 { return true }
        }
        return false
    }

    func includes(_ relative: String) -> Bool {
        if !include.isEmpty { return Self.matches(relative, include) }
        if !exclude.isEmpty { return !Self.matches(relative, exclude) }
        return true
    }
}

/// Resolves Epic catalog save-folder variables into a Wine prefix, confined strictly under `drive`.
struct EpicSavePaths {
    var drive: URL
    var userFolder: URL
    var installFolder: URL
    var accountID: String

    func resolve(_ template: String) -> URL? {
        let segments = template
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard let anchor = segments.first else { return nil }

        let anchorURL: URL
        switch anchor.lowercased() {
        case "{installdir}":
            anchorURL = installFolder
        case "{appdata}":
            anchorURL = userFolder.appendingPathComponent("AppData/Local", isDirectory: true)
        case "{userdir}":
            anchorURL = userFolder.appendingPathComponent("Documents", isDirectory: true)
        case "{userprofile}":
            anchorURL = userFolder
        case "{usersavedgames}":
            anchorURL = userFolder.appendingPathComponent("Saved Games", isDirectory: true)
        default:
            return nil
        }

        var components = anchorURL.standardizedFileURL.pathComponents
        for seg in segments.dropFirst() {
            switch seg.lowercased() {
            case ".":
                continue
            case "..":
                if components.count > 1 { components.removeLast() }
            case "{epicid}":
                components.append(accountID)
            default:
                if seg.hasPrefix("{") && seg.hasSuffix("}") { return nil }
                if seg.contains(":") || seg.utf8.count > 255 { return nil }
                components.append(seg)
            }
        }

        let driveComponents = drive.standardizedFileURL.pathComponents
        guard components.count > driveComponents.count,
              Array(components.prefix(driveComponents.count)) == driveComponents else {
            return nil
        }
        return Self.resolveCase(base: drive, parts: Array(components.dropFirst(driveComponents.count)))
    }

    static func resolveCase(base: URL, parts: [String]) -> URL {
        var current = base
        let fm = FileManager.default
        for (idx, name) in parts.enumerated() {
            let isDir = idx + 1 < parts.count
            let entries = (try? fm.contentsOfDirectory(atPath: current.path)) ?? []
            if let existing = entries.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                current = current.appendingPathComponent(existing, isDirectory: isDir)
            } else {
                current = current.appendingPathComponent(name, isDirectory: isDir)
            }
        }
        return current
    }
}

// MARK: - Local Save Inventory

struct EpicDeviceSave: Equatable, Sendable {
    var path: String
    var size: UInt64
    var sha: String
    var modified: Date
    var url: URL
}

enum EpicSaveScan {
    static let maximumFiles = 2000
    static let maximumFileSize: UInt64 = 64 * 1024 * 1024
    static let maximumTotal: UInt64 = 128 * 1024 * 1024

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func scan(_ folder: URL, config: EpicSaveConfig) throws -> [EpicDeviceSave] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: keys) else { return [] }

        let rootPrefix = folder.standardizedFileURL.path + "/"
        var items: [EpicDeviceSave] = []
        var totalBytes: UInt64 = 0

        for case let fileURL as URL in enumerator {
            let meta = try fileURL.resourceValues(forKeys: Set(keys))
            guard meta.isSymbolicLink != true, meta.isRegularFile == true else { continue }
            let resolvedPath = fileURL.standardizedFileURL.path
            guard resolvedPath.hasPrefix(rootPrefix) else { continue }
            let relative = String(resolvedPath.dropFirst(rootPrefix.count))
            guard config.includes(relative) else { continue }

            let size = UInt64(meta.fileSize ?? 0)
            guard size <= maximumFileSize else {
                throw EpicContentError.invalid("A save file is larger than 64 MB.")
            }
            totalBytes += size
            guard items.count < maximumFiles, totalBytes <= maximumTotal else {
                throw EpicContentError.invalid("This game's saves are too large to sync (over 2000 files or 128 MB).")
            }

            let digest = hex(try EpicCodec.sha1(of: fileURL))
            let mtime = meta.contentModificationDate ?? Date(timeIntervalSince1970: 0)
            items.append(EpicDeviceSave(path: relative, size: size, sha: digest, modified: mtime, url: fileURL))
        }
        return items.sorted { $0.path.lowercased() < $1.path.lowercased() }
    }
}

// MARK: - Three-Way Sync Planner

struct EpicSaveBaseline: Codable, Equatable {
    var device: [String: String]
    var cloud: [String: String]
    var snapshot: String?
}

enum EpicSaveVerdict: Equatable {
    case empty
    case inSync
    case download
    case upload
    case conflict
}

enum EpicSavePlanner {
    static func decide(device: [String: String], cloud: [String: String]?, baseline: EpicSaveBaseline?) -> EpicSaveVerdict {
        let remote = cloud ?? [:]
        if device.isEmpty && remote.isEmpty { return .empty }
        if device == remote { return .inSync }
        guard let base = baseline else {
            if device.isEmpty { return .download }
            if remote.isEmpty { return .upload }
            return .conflict
        }
        let localDirty = device != base.device
        if remote.isEmpty {
            return localDirty ? .upload : .inSync
        }
        let remoteDirty = remote != base.cloud
        switch (localDirty, remoteDirty) {
        case (false, false): return .inSync
        case (false, true): return .download
        case (true, false): return .upload
        case (true, true): return .conflict
        }
    }
}

// MARK: - Cloud Transport & Snapshot Operations

struct EpicCloudObject: Equatable {
    var path: String
    var readLink: String?
    var writeLink: String?
}

protocol EpicCloudTransport {
    func list(app: String) async throws -> [EpicCloudObject]
    func read(_ object: EpicCloudObject) async throws -> Data
    func writeTargets(app: String, paths: [String]) async throws -> [EpicCloudObject]
    func write(_ object: EpicCloudObject, data: Data) async throws
}

struct EpicCloudSnapshot {
    var buildVersion: String
    var manifest: EpicManifest
    var prefix: String
    var files: [String: String]
    var sizes: [String: UInt64]
    var date: Date?
}

struct EpicDownloadResult {
    var files: Int
    var backedUp: Int
}

enum EpicCloudSaves {
    static func date(ofBuildVersion version: String) -> Date? {
        EpicBuildTime.parse(version)
    }

    static func manifestName(_ path: String) -> (prefix: String, version: String)? {
        let parts = path.split(separator: "/").map(String.init)
        guard let idx = parts.lastIndex(of: "manifests"),
              idx == parts.count - 2,
              parts[idx + 1].hasSuffix(".manifest") else {
            return nil
        }
        let prefix = parts[..<idx].joined(separator: "/")
        let version = String(parts[idx + 1].dropLast(".manifest".count))
        return (prefix, version)
    }

    static func latest(app: String, transport: EpicCloudTransport) async throws -> (snapshot: EpicCloudSnapshot, all: [EpicCloudObject])? {
        let objects = try await transport.list(app: app)
        let manifests = objects.compactMap { obj -> (EpicCloudObject, String, String)? in
            guard let parsed = manifestName(obj.path) else { return nil }
            return (obj, parsed.prefix, parsed.version)
        }.sorted { $0.2 < $1.2 }

        guard let newest = manifests.last else { return nil }
        let manifest = try EpicManifest.parse(try await transport.read(newest.0))

        var hashes: [String: String] = [:]
        var sizes: [String: UInt64] = [:]
        for entry in manifest.files {
            hashes[entry.name] = EpicSaveScan.hex(entry.sha1)
            sizes[entry.name] = UInt64(entry.size)
        }
        let snapshot = EpicCloudSnapshot(
            buildVersion: newest.2,
            manifest: manifest,
            prefix: newest.1,
            files: hashes,
            sizes: sizes,
            date: date(ofBuildVersion: newest.2)
        )
        return (snapshot, objects)
    }

    static func download(
        _ snapshot: EpicCloudSnapshot,
        all: [EpicCloudObject],
        into folder: URL,
        backup: URL,
        transport: EpicCloudTransport,
        validate: @MainActor () throws -> Void = {}
    ) async throws -> EpicDownloadResult {
        let manifest = snapshot.manifest
        let indexByPath = Dictionary(all.map { ($0.path, $0) }, uniquingKeysWith: { _, latest in latest })

        var requiredChunks = Set<EpicGUID>()
        for entry in manifest.files {
            for part in entry.parts { requiredChunks.insert(part.guid) }
        }

        var decodedChunks: [EpicGUID: Data] = [:]
        for chunk in manifest.chunks.values where requiredChunks.contains(chunk.guid) {
            let remotePath = snapshot.prefix + "/" + EpicManifest.path(of: chunk, level: manifest.featureLevel)
            guard let remoteObj = indexByPath[remotePath] else {
                throw EpicContentError.invalid("A save chunk is missing in Epic's cloud; nothing was changed.")
            }
            let raw = try await transport.read(remoteObj)
            if let verified = try? EpicChunk.decode(raw, expected: chunk) {
                decodedChunks[chunk.guid] = verified
            } else {
                decodedChunks[chunk.guid] = try EpicChunk.decode(raw)
            }
        }

        var staged: [(entry: EpicFileEntry, bytes: Data)] = []
        var totalBytes = 0
        for entry in manifest.files {
            var content = Data()
            for part in entry.parts {
                let off = Int(part.offset)
                let len = Int(part.size)
                guard let chunkBytes = decodedChunks[part.guid],
                      off >= 0, len >= 0, off <= chunkBytes.count, len <= chunkBytes.count - off else {
                    throw EpicContentError.invalid("A save file refers to missing data; nothing was changed.")
                }
                content.append(chunkBytes.subdata(in: off..<(off + len)))
            }
            guard EpicCodec.sha1(content) == entry.sha1 else {
                throw EpicContentError.invalid("A downloaded save file failed its check; nothing was changed.")
            }
            totalBytes += content.count
            guard totalBytes <= EpicSaveScan.maximumTotal else {
                throw EpicContentError.invalid("The cloud save is too large to sync.")
            }
            staged.append((entry, content))
        }

        let fm = FileManager.default
        let baseComponents = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for item in staged {
            guard let parts = EpicManifest.components(item.entry.name) else {
                throw EpicContentError.invalid("The cloud save has an invalid file path; nothing was changed.")
            }
            var probe = folder
            for part in parts {
                probe = EpicSavePaths.resolveCase(base: probe, parts: [part])
                let kind = (try? fm.attributesOfItem(atPath: probe.path)[.type]) as? FileAttributeType
                if kind == .typeSymbolicLink {
                    throw EpicContentError.invalid("A cloud save path contains a symbolic link; nothing was changed.")
                }
            }
            let canonical = probe.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard canonical.count > baseComponents.count,
                  Array(canonical.prefix(baseComponents.count)) == baseComponents else {
                throw EpicContentError.invalid("A cloud save path leaves the save folder; nothing was changed.")
            }
        }

        try await validate()

        let stamp = snapshot.date ?? Date()
        var backedUpCount = 0
        for item in staged {
            let parts = item.entry.name
                .replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/")
                .map(String.init)
            guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." || $0.contains(":") }) else {
                throw EpicContentError.invalid("The cloud save names a file outside the save folder; nothing was changed.")
            }
            let destination = EpicSavePaths.resolveCase(base: folder, parts: parts)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

            if fm.fileExists(atPath: destination.path) {
                if (try? EpicCodec.sha1(of: destination)) == item.entry.sha1 {
                    continue
                }
                let backupURL = parts.reduce(backup) { $0.appendingPathComponent($1) }
                try fm.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: backupURL)
                try fm.copyItem(at: destination, to: backupURL)
                backedUpCount += 1
            }

            try item.bytes.write(to: destination, options: .atomic)
            try? fm.setAttributes([.modificationDate: stamp], ofItemAtPath: destination.path)
        }
        return EpicDownloadResult(files: staged.count, backedUp: backedUpCount)
    }

    static func upload(
        _ saves: [EpicDeviceSave],
        app: String,
        accountID: String,
        config: EpicSaveConfig,
        transport: EpicCloudTransport,
        date: Date = Date(),
        validate: @MainActor () throws -> Void = {}
    ) async throws -> (version: String, files: Int) {
        guard !saves.isEmpty else {
            throw EpicContentError.invalid("There are no saves to upload.")
        }

        var loaded: [EpicSaveWriter.SaveFile] = []
        for item in saves {
            let bytes = try Data(contentsOf: item.url)
            guard EpicSaveScan.hex(EpicCodec.sha1(bytes)) == item.sha else {
                throw EpicContentError.invalid("A save file changed while it was being read. Try again when the game is not writing.")
            }
            loaded.append(EpicSaveWriter.SaveFile(path: item.path, data: bytes))
        }

        let pkg = try EpicSaveWriter.package(
            files: loaded,
            appName: app,
            accountID: accountID,
            saveFolder: config.folder,
            date: date
        )
        let targets = try await transport.writeTargets(app: app, paths: pkg.uploads.map(\.path))
        let targetMap = Dictionary(targets.map { ($0.path, $0) }, uniquingKeysWith: { _, latest in latest })

        for upload in pkg.uploads where targetMap[upload.path] == nil {
            throw EpicContentError.invalid("Epic gave no upload target for \(upload.path).")
        }
        for upload in pkg.uploads {
            try await validate()
            try await transport.write(targetMap[upload.path]!, data: upload.data)
        }
        return (pkg.buildVersion, pkg.fileCount)
    }
}
