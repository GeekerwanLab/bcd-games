// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin
import CryptoKit
import DeckCompression

/// RFC 3284 with the default table and xdelta3's secondary LZMA and
/// per-window Adler-32 extensions. A header filename is only a search hint.
/// Never create a path, launch a filter or select a target from it.
struct DeckDeltaHeader: Sendable {
    let original: String?
    let result: String?
    let hint: String?
    let compressed: Bool

    static func digest(_ value: String?) -> String? {
        guard let value, value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return value.lowercased()
    }

    init(application: Data, compressed: Bool) {
        self.compressed = compressed
        let text = String(data: application, encoding: .utf8) ?? ""
        let fields = text.components(separatedBy: "//")
        func field(_ value: String) -> (String?, String?) {
            // Ordinary xdelta headers have no hashes. Some patch builders
            // append #sha256 to each name. Discard the entire directory.
            let value = value.hasSuffix("/") ? String(value.dropLast()) : value
            let name = value.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
            let parts = name.split(separator: "#", omittingEmptySubsequences: false)
            let hash = parts.count == 2 ? Self.digest(String(parts[1])) : nil
            let safe = try? DeckFilePath.component(String(hash == nil ? name : parts[0]))
            return (safe, hash)
        }
        let output = field(fields.first ?? "")
        let input = fields.count == 2 ? field(fields[1]) : (nil, nil)
        result = output.1
        original = input.1
        hint = input.0 ?? output.0
    }
}

private let badDelta = DeckFileError.message("差分文件损坏、格式不支持或与目标文件不匹配。")
private let deltaLimit = 32 << 20
private let outputLimit = Int(DeckFileBatch.maxArchiveBytes)

private func number(max: Int = outputLimit, read: () throws -> UInt8) throws -> Int {
    var n = 0
    // VCDIFF uses big-endian base-128 integers. Reject excessive encodings
    // before doing the shift, including runs of continuation zeros.
    for _ in 0..<9 {
        let b = try read()
        guard n <= max >> 7 else { throw badDelta }
        n = (n << 7) | Int(b & 127)
        guard n <= max else { throw badDelta }
        if b < 128 { return n }
    }
    throw badDelta
}

private struct DeltaSection {
    let bytes: Data
    var offset = 0
    var remaining: Int { bytes.count - offset }
    mutating func byte() throws -> UInt8 {
        guard remaining > 0 else { throw badDelta }
        defer { offset += 1 }
        return bytes[offset]
    }
    mutating func integer() throws -> Int { try number { try byte() } }
}

private final class DeltaStream {
    var stream = ideck_xz_stream()
    deinit { lzma_end(&stream) }

    func decode(_ bytes: Data, compressed: Bool) throws -> DeltaSection {
        guard compressed else { return DeltaSection(bytes: bytes) }
        var part = DeltaSection(bytes: bytes)
        let length = try part.integer()
        guard (1...deltaLimit).contains(length), part.remaining > 0 else { throw badDelta }
        var decoded = Data(count: length)
        let ok = bytes.withUnsafeBytes { source in
            decoded.withUnsafeMutableBytes { target in
                ideck_delta_section(&stream, source.bindMemory(to: UInt8.self).baseAddress! + part.offset, part.remaining,
                                    target.bindMemory(to: UInt8.self).baseAddress, length)
            }
        }
        guard ok != 0 else { throw badDelta }
        return DeltaSection(bytes: decoded)
    }
}

private struct DeltaWindow {
    var data: DeltaSection
    var instructions: DeltaSection
    var addresses: DeltaSection
    let sourceSize: Int
    let sourceOffset: Int
    let size: Int
    var position = 0
    var near = [Int](repeating: 0, count: 4)
    var same = [Int](repeating: 0, count: 3 * 256)
    var slot = 0

    mutating func address(_ mode: Int) throws -> Int {
        let here = position + sourceSize
        let value: Int
        switch mode {
        case 0: value = try addresses.integer()
        case 1: value = try here - addresses.integer()
        case 2...5: value = try near[mode - 2] + addresses.integer()
        case 6...8: value = try same[256 * (mode - 6) + Int(addresses.byte())]
        default: throw badDelta
        }
        guard value >= 0, value < here else { throw badDelta }
        near[slot] = value
        slot = (slot + 1) % 4
        same[value % same.count] = value
        return value
    }

    mutating func length(_ implicit: Int) throws -> Int {
        let n = implicit == 0 ? try instructions.integer() : implicit
        guard n > 0, n <= size - position else { throw badDelta }
        return n
    }

    mutating func add(_ implicit: Int, _ output: UnsafeMutableRawPointer?) throws {
        let n = try length(implicit)
        guard n <= data.remaining else { throw badDelta }
        if let output {
            data.bytes.withUnsafeBytes { source in
                (output + position).copyMemory(from: source.baseAddress! + data.offset, byteCount: n)
            }
        }
        position += n
        data.offset += n
    }

    mutating func copy(_ implicit: Int, _ mode: Int, _ fd: Int32, _ output: UnsafeMutableRawPointer?) throws {
        let n = try length(implicit)
        let index = try address(mode)
        if index < sourceSize {
            guard n <= sourceSize - index else { throw badDelta }
            if let output {
                var done = 0
                while done < n {
                    try Task.checkCancellation()
                    let read = pread(fd, output + position + done, min(256 << 10, n - done),
                                     off_t(sourceOffset + index + done))
                    if read < 0, errno == EINTR { continue }
                    guard read > 0 else { throw badDelta }
                    done += read
                }
            }
        } else if let output {
            // A target COPY may overlap itself. Each iteration can reuse all
            // bytes produced so far, while each individual copy is disjoint.
            let start = index - sourceSize
            var filled = 0
            while filled < n {
                let count = min(position + filled - start, n - filled)
                (output + position + filled).copyMemory(from: output + start, byteCount: count)
                filled += count
            }
        }
        position += n
    }

    mutating func decode(source: Int32, into output: UnsafeMutableRawPointer?) throws {
        var operations = 0
        while instructions.remaining > 0 {
            if operations & 0xfff == 0 { try Task.checkCancellation() }
            operations += 1
            let code = Int(try instructions.byte())
            switch code {
            case 0:
                let n = try length(0), value = try data.byte()
                if let output { memset(output + position, Int32(value), n) }
                position += n
            case 1...18: try add(code - 1, output)
            case 19...162:
                let i = code - 19
                try copy(i % 16 == 0 ? 0 : i % 16 + 3, i / 16, source, output)
            case 163...234:
                let i = code - 163
                try add(i % 12 / 3 + 1, output)
                try copy(i % 3 + 4, i / 12, source, output)
            case 235...246:
                let i = code - 235
                try add(i % 4 + 1, output)
                try copy(4, i / 4 + 6, source, output)
            case 247...255:
                try copy(4, code - 247, source, output)
                try add(1, output)
            default: throw badDelta
            }
        }
        guard position == size, data.remaining == 0, addresses.remaining == 0 else { throw badDelta }
    }
}

final class DeckDeltaDecoder {
    let header: DeckDeltaHeader
    private let input: FileHandle
    private let patch: DeckFileItem
    private let streams = [DeltaStream(), DeltaStream(), DeltaStream()]
    private var used = false

    init(_ patch: DeckFileItem, in root: DeckFileRoot) throws {
        guard patch.patch, patch.stamp.size <= DeckFileBatch.maxArchiveBytes else { throw badDelta }
        let handle = try root.read(patch)
        input = handle
        self.patch = patch
        guard try handle.read(upToCount: 4) == Data([0xd6,0xc3,0xc4,0]) else { throw badDelta }
        let flags = try Self.byte(handle)
        guard flags & ~5 == 0 else { throw badDelta }
        let compressed = flags & 1 != 0
        if compressed { guard try Self.byte(handle) == 2 else { throw badDelta } }
        var application = Data()
        if flags & 4 != 0 {
            let count = try number(max: 64 << 10) { try Self.byte(handle) }
            if count != 0 {
                guard let bytes = try handle.read(upToCount: count), bytes.count == count else { throw badDelta }
                application = bytes
            }
        }
        header = .init(application: application, compressed: compressed)
    }

    deinit { try? input.close() }

    private static func byte(_ handle: FileHandle) throws -> UInt8 {
        guard let byte = try handle.read(upToCount: 1)?.first else { throw badDelta }
        return byte
    }
    private func byte() throws -> UInt8 { try Self.byte(input) }
    private func integer(_ cap: Int = outputLimit) throws -> Int { try number(max: cap) { try byte() } }

    struct Report {
        let size: Int64
        let windows: Int
        let digest: String?
    }

    /// With no source this validates every section and instruction boundary
    /// only. It cannot produce output or verify checksums in that mode.
    func inspect() throws -> Report { try process(source: nil, output: nil) }

    func apply(source: FileHandle, output: FileHandle, progress: (Int64) -> Void) throws -> Report {
        try process(source: source, output: output, progress: progress)
    }

    private func process(source: FileHandle?, output: FileHandle?,
                         progress: (Int64) -> Void = { _ in }) throws -> Report {
        guard !used else { throw badDelta }
        used = true
        let original = try source.map { Int(try DeckFileStamp.read($0.fileDescriptor).size) }
        var hash = SHA256()
        var total = 0, windows = 0
        while try input.offset() < UInt64(patch.stamp.size) {
            try Task.checkCancellation()
            windows += 1
            guard windows <= 65_536 else { throw DeckFileError.limit }
            let flags = try byte()
            guard flags & ~7 == 0, flags & 3 != 3 else { throw badDelta }
            let length = flags & 3 == 0 ? 0 : try integer()
            let offset = flags & 3 == 0 ? 0 : try integer()
            let prior = flags & 2 != 0
            let available = prior ? total : original ?? outputLimit
            guard length <= available, offset <= available - length else { throw badDelta }
            let encoded = try integer(2 * deltaLimit)
            let after = try input.offset() + UInt64(encoded)
            let size = try integer(deltaLimit)
            guard after <= UInt64(patch.stamp.size), size <= outputLimit - total else { throw badDelta }
            let modes = try byte()
            guard modes & ~7 == 0, header.compressed || modes == 0 else { throw badDelta }
            let lengths = try [integer(deltaLimit),integer(deltaLimit),integer(deltaLimit)]
            let checksum = flags & 4 != 0
            var adler: UInt32 = 0
            if checksum { for _ in 0..<4 { adler = try adler << 8 | UInt32(byte()) } }
            guard try input.offset() + UInt64(lengths.reduce(0,+)) == after else { throw badDelta }
            func section(_ i: Int) throws -> DeltaSection {
                let n = lengths[i]
                let bytes = n == 0 ? Data() : try input.read(upToCount: n)
                guard let bytes, bytes.count == n else { throw badDelta }
                return try streams[i].decode(bytes, compressed: modes & (1 << i) != 0)
            }
            var window = try DeltaWindow(data: section(0), instructions: section(1), addresses: section(2),
                                         sourceSize: length, sourceOffset: offset, size: size)
            if let source, let output {
                if let free = DeckFileRoot.free(output.fileDescriptor), Int64(size) > free - (16 << 20) {
                    throw DeckFileError.space
                }
                guard checksum || header.result != nil else {
                    throw DeckFileError.message("补丁缺少输出校验，无法确认是否适用。")
                }
                var bytes = Data(count: size)
                try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                    try window.decode(source: (prior ? output : source).fileDescriptor, into: buffer.baseAddress)
                    if checksum && ideck_delta_adler(buffer.bindMemory(to: UInt8.self).baseAddress, UInt32(size)) != adler {
                        throw DeckFileError.message("补丁校验未通过，请检查游戏版本和补丁文件。")
                    }
                }
                hash.update(data: bytes)
                try output.write(contentsOf: bytes)
                progress(Int64(total + size))
            } else {
                try window.decode(source: -1, into: nil)
            }
            total += size
        }
        guard windows > 0, total > 0, try DeckFileStamp.read(input.fileDescriptor) == patch.stamp else { throw badDelta }
        let digest = output == nil ? nil : hash.finalize().map { String(format: "%02x", $0) }.joined()
        if let expected = header.result, let digest, expected != digest {
            throw DeckFileError.message("补丁生成的文件与预期 SHA-256 不符。未覆盖原件。")
        }
        return Report(size: Int64(total), windows: windows, digest: digest)
    }
}
