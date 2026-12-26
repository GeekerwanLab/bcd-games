// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import MachO
import CryptoKit

/// Optional metadata lookup before installing. Only read manifest entries in
/// memory. Neither a store launch path nor a guest file is opened on disk.
enum DeckMacProbe {
    enum Failure: Error { case unknown, stale, offline }
    typealias Chunk = DepotManifest.ChunkEntry
    typealias Fetch = (UInt32, Chunk) async throws -> Data

    #if canImport(UIKit)
    @MainActor static func available(_ game: SteamOwnedGame) -> Bool {
        let library = SteamOwnedLibrary.shared
        guard let offer = game.deckMacOffer, offer.cpu != .appleSilicon,
              let id = UInt32(exactly: game.id), let build = UInt32(exactly: game.buildID), build > 0,
              DeckMacInstall.observed(id, build: build) == nil, library.signedIn, library.downloads[game.id] == nil,
              library.branchToDownload(game.id) == SteamAppInfo.publicBranch,
              DeckMacInstall.pending(id, steamApps: library.steamApps(for: game.id)) == nil,
              !SteamGamesModel.shared.games.contains(where: { $0.id == game.id }) else { return false }
        return true
    }
    #endif

    private struct File {
        let depot: UInt32
        let entry: DepotManifest.FileEntry
        let index: DeckMacChunkIndex
    }

    private static func file(_ path: String, in manifests: [DepotManifest]) throws -> File {
        var candidate: File?
        for manifest in manifests {
            for entry in manifest.files where entry.filename.caseInsensitiveCompare(path) == .orderedSame {
                guard candidate == nil, !entry.isDirectory, entry.linkTarget == nil,
                      entry.flags & (0x200 | DepotManifest.customExecutableFlag) == 0,
                      entry.size <= 2 << 30, entry.chunks.count <= 8192,
                      let index = DeckMacChunkIndex(size: entry.size, spans: entry.chunks.map { ($0.offset, $0.uncompressedSize) })
                else { throw Failure.unknown }
                candidate = File(depot: manifest.depotID, entry: entry, index: index)
            }
        }
        guard let candidate else { throw Failure.unknown }
        return candidate
    }

    /// Fetch only chunks overlapping Info.plist, the fat table and one
    /// native Mach-O header. Bound decoded blocks independently of any
    /// compressed manifest size or network retries. Do not weaken the
    /// normal download integrity setting even for an optional lookup.
    static func inspect(_ entry: DeckMacGame.Entry, manifests: [DepotManifest],
                        fetch: Fetch) async throws -> DeckMacBundle.Architecture {
        guard (1...8).contains(manifests.count), Set(manifests.map(\.depotID)).count == manifests.count
        else { throw Failure.unknown }
        var cache: [Data: Data] = [:]
        var remaining = 6 << 20
        func read(_ file: File, at start: UInt64, count: Int) async throws -> Data {
            guard count > 0, count <= 1 << 20,
                  let range = file.index.intersecting(offset: start, length: UInt64(count))
            else { throw Failure.unknown }
            var result = Data()
            for position in range {
                try Task.checkCancellation()
                let chunk = file.entry.chunks[position]
                let size = Int(chunk.uncompressedSize)
                guard chunk.sha.count == 20, (1...(8 << 20)).contains(chunk.compressedSize)
                else { throw Failure.unknown }
                if cache[chunk.sha] == nil {
                    guard size <= remaining, cache.count < 12 else { throw Failure.unknown }
                    remaining -= size
                    let data = try await fetch(file.depot, chunk)
                    try Task.checkCancellation()
                    guard data.count == size, Data(Insecure.SHA1.hash(data: data)) == chunk.sha else { throw Failure.unknown }
                    cache[chunk.sha] = data
                }
                guard let block = cache[chunk.sha], block.count == size else { throw Failure.unknown }
                let lo = Int(max(start, chunk.offset) - chunk.offset)
                let hi = Int(min(start + UInt64(count) - chunk.offset, UInt64(size)))
                result.append(block[block.startIndex + lo ..< block.startIndex + hi])
            }
            guard result.count == count else { throw Failure.unknown }
            return result
        }
        let program: File
        switch entry {
        case .application(let name):
            guard DeckMacGame.bundle(name) == name else { throw Failure.unknown }
            let plist = try file(name + "/Contents/Info.plist", in: manifests)
            guard plist.entry.size <= 1 << 20 else { throw Failure.unknown }
            let bytes = try await read(plist, at: 0, count: Int(plist.entry.size))
            guard let main = DeckMacBundle.executableName(bytes) else { throw Failure.unknown }
            program = try file(name + "/Contents/MacOS/" + main, in: manifests)
        case .standalone(let name):
            guard DeckMacGame.Entry(name) == entry else { throw Failure.unknown }
            program = try file(name, in: manifests)
        }

        let size = program.entry.size
        let first = try await read(program, at: 0, count: Int(min(size, 4096)))
        if first.starts(with: [35,33]) { return .script }
        let slice = try preferredSlice(first, size: size)
        let head = try await read(program, at: slice.offset, count: MemoryLayout<mach_header>.size)
        let header = head.withUnsafeBytes { $0.loadUnaligned(as: mach_header.self) }
        let wide = header.magic == MH_MAGIC_64
        let length = (wide ? MemoryLayout<mach_header_64>.size : MemoryLayout<mach_header>.size) + Int(header.sizeofcmds)
        guard wide || header.magic == MH_MAGIC, length <= 256 << 10, length <= slice.size else { throw Failure.unknown }
        let data = try await read(program, at: slice.offset, count: length)
        let architecture = data.withUnsafeBytes { DeckMacBundle.thin($0, expecting: slice.cpu) }
        guard architecture != .unknown else { throw Failure.unknown }
        return architecture
    }

    private struct Slice {
        let cpu: Int32?
        let offset: UInt64
        let size: UInt64
    }

    /// Standard universal files store the architecture table in big-endian
    /// order, independently of each slice. Prefer ARM64 even when it is the
    /// last slice and lies hundreds of megabytes beyond the start of the file.
    private static func preferredSlice(_ data: Data, size: UInt64) throws -> Slice {
        guard data.count >= 8 else { throw Failure.unknown }
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Slice in
            func word(_ i: Int) -> UInt32 { UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            func quad(_ i: Int) -> UInt64 { UInt64(bigEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
            let wide = word(0) == FAT_MAGIC_64
            guard wide || word(0) == FAT_MAGIC else { return Slice(cpu: nil, offset: 0, size: size) }
            let count = Int(word(4)), stride = wide ? 32 : 20
            let end = 8 + count * stride
            guard (1...32).contains(count), end <= bytes.count else { throw Failure.unknown }
            var slices = [Slice]()
            for index in 0..<count {
                let i = 8 + index * stride
                let cpu = Int32(bitPattern: word(i))
                let offset = wide ? quad(i + 8) : UInt64(word(i + 8))
                let length = wide ? quad(i + 16) : UInt64(word(i + 12))
                guard offset >= UInt64(end), offset <= size, length >= MemoryLayout<mach_header>.size,
                      length <= size - offset,
                      !slices.contains(where: { $0.offset < offset + length && offset < $0.offset + $0.size })
                else { throw Failure.unknown }
                slices.append(Slice(cpu: cpu, offset: offset, size: length))
            }
            if let native = slices.first(where: { $0.cpu == CPU_TYPE_ARM64 }) { return native }
            guard slices.allSatisfy({ $0.cpu == CPU_TYPE_X86_64 || $0.cpu == CPU_TYPE_I386 }) else { throw Failure.unknown }
            return slices.first(where: { $0.cpu == CPU_TYPE_X86_64 }) ?? slices[0]
        }
    }
}
#endif
