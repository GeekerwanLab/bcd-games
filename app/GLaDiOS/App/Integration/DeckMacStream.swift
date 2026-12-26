// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import CryptoKit
import Darwin

/// A single game session. The pinned file descriptors stay open while the
/// guest is running. No access to a desktop or arbitrary download address.
final class DeckMacStream: @unchecked Sendable {
    typealias Read = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt64, UInt64) -> Int32
    typealias Bind = @convention(c) (UnsafeMutableRawPointer, Read, UnsafePointer<Int32>,
                                      UnsafePointer<Int64>, Int) -> Bool
    typealias Download = @Sendable (DepotManifest.ChunkEntry, Int) async throws -> Data

    private final class Archive {
        let fd: Int32
        let index: DeckMacChunkIndex
        let chunks: [DepotManifest.ChunkEntry]
        let initial: [Int]
        // Owned by one preparation task until bind, then protected by
        // readLock. Recheck every chunk after each process restart.
        var verified: [Bool]

        init(root: URL, file: DepotManifest.FileEntry, index: DeckMacChunkIndex) throws {
            let path = root.appendingPathComponent(file.filename)
            guard DeckMacBundle.isRegularFile(path, under: root) else { throw DeckMacStorage.invalid }
            let descriptor = open(path.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw DeckMacStorage.invalid }
            var status = stat()
            guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_nlink == 1,
                  status.st_size == Int64(index.size) else {
                close(descriptor)
                throw DeckMacStorage.invalid
            }
            fd = descriptor
            self.index = index
            chunks = file.chunks
            initial = file.chunks.indices.filter { part in
                let chunk = file.chunks[part]
                return DeckMacPacks.preload(file.filename, offset: chunk.offset, length: chunk.uncompressedSize)
            }
            verified = Array(repeating: false, count: chunks.count)
        }
        deinit { close(fd) }
    }
    private let archives: [Archive]
    private let download: Download
    private let readLock = NSLock()
    private let writeLock = NSLock()
    private let permits = DispatchSemaphore(value: 4)
    private var pending: [Request: Pending] = [:]
    private var fetched: UInt64 = 0
    private var lastError: Int32 = 0
    private var bound = false

    init(root: URL, manifest: DepotManifest, download: @escaping Download) throws {
        let indices = try DeckMacStorage.validate([manifest])
        let folder = root.standardizedFileURL.resolvingSymlinksInPath()
        archives = try manifest.files.compactMap { file in
            guard let index = indices[file.filename] else { return nil }
            return try Archive(root: folder, file: file, index: index)
        }
        self.download = download
    }

    /// Check the same selection as the installer *before* handing the UI
    /// thread to the game. Repair older installations and interrupted or
    /// corrupt cache entries using the current user's Steam session.
    struct Progress: Sendable {
        let checked: UInt64
        let total: UInt64
        let received: UInt64
    }

    private struct Request: Hashable, Sendable {
        let file: Int
        let part: Int
    }

    private final class Pending {
        let done = DispatchGroup()
        var error: Int32 = 0
        init() { done.enter() }
    }

    func prepare(report: @Sendable (Progress) async -> Void) async throws {
        guard !bound else { throw DeckMacStorage.invalid }
        var requests: [Request] = []
        var total: UInt64 = 0
        for (file, archive) in archives.enumerated() {
            for part in archive.initial where !archive.verified[part] {
                requests.append(Request(file: file, part: part))
                total += UInt64(archive.chunks[part].uncompressedSize)
            }
        }
        try Task.checkCancellation()
        await report(Progress(checked: 0, total: total, received: 0))
        typealias Result = (Request, Data?)
        try await withThrowingTaskGroup(of: Result.self) { group in
            var next = requests.makeIterator()
            var checked: UInt64 = 0
            let before = fetched
            var last = ProcessInfo.processInfo.systemUptime
            // Never queue the entire list of decompressed chunks. Only
            // the parent writes the pinned descriptors, even on cancellation.
            func enqueue(_ request: Request) {
                let archive = archives[request.file]
                let fd = archive.fd, chunk = archive.chunks[request.part]
                group.addTask { [download] in
                    try Task.checkCancellation()
                    if try Self.cached(fd, chunk) { return (request, nil) }
                    guard Self.space(fd, chunk) else { throw POSIXError(.ENOSPC) }
                    let data = try await download(chunk, request.part)
                    try Task.checkCancellation()
                    return (request, data)
                }
            }
            for _ in 0..<6 {
                if let request = next.next() { enqueue(request) }
            }
            while let (request, data) = try await group.next() {
                try Task.checkCancellation()
                let archive = archives[request.file], chunk = archive.chunks[request.part]
                if let data {
                    let error = store(data, in: archive.fd, chunk: chunk)
                    guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
                }
                archive.verified[request.part] = true
                checked += UInt64(chunk.uncompressedSize)
                if let request = next.next() { enqueue(request) }
                let now = ProcessInfo.processInfo.systemUptime
                if now - last >= 0.15 || checked == total {
                    await report(Progress(checked: checked, total: total, received: fetched - before))
                    last = now
                }
            }
        }
        try Task.checkCancellation()
    }

    func bind(_ callback: Bind) -> Bool {
        guard !bound else { return false }
        let owner = Unmanaged.passRetained(self)
        bound = callback(owner.toOpaque(), { context, file, offset, length in
            let session = Unmanaged<DeckMacStream>.fromOpaque(context).takeUnretainedValue()
            return session.supply(Int(file), offset: offset, length: length)
        }, archives.map(\.fd), archives.map { Int64($0.index.size) }, archives.count)
        // As with the JIT pool, guest threads can outlive main. Releasing
        // the FDs while those threads are reading could redirect an I/O.
        if !bound { owner.release() }
        return bound
    }

    private final class Reply: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var bytes: Data?
    }

    /// The guest is synchronous. CDN work never hops to the main actor.
    /// Only this caller may write the archive, even on a late completion.
    private func receive(_ chunk: DepotManifest.ChunkEntry, seed: Int, deadline: DispatchTime) throws -> Data {
        guard DispatchTime.now() < deadline else { throw POSIXError(.ETIMEDOUT) }
        let reply = Reply()
        let task = Task.detached(priority: .userInitiated) { [download] in
            reply.bytes = try? await download(chunk, seed)
            reply.done.signal()
        }
        guard reply.done.wait(timeout: deadline) == .success else {
            task.cancel()
            throw POSIXError(.ETIMEDOUT)
        }
        guard let data = reply.bytes else { throw POSIXError(.EIO) }
        return data
    }

    func supply(_ file: Int, offset: UInt64, length: UInt64,
                deadline: DispatchTime = Thread.isMainThread ? .now() + 16 : .distantFuture) -> Int32 {
        guard archives.indices.contains(file) else { return EINVAL }
        let archive = archives[file]
        guard let parts = archive.index.intersecting(offset: offset, length: length) else { return EINVAL }
        // One budget for the entire main-thread read, including queuing
        // behind other readers. Workers can take up to 35 s per chunk.
        for part in parts {
            let error = ensure(archive, file: file, part: part, deadline: min(deadline, .now() + 35))
            if error != 0 { return error }
        }
        return 0
    }

    // Many game workers read 64 KB slices of the same Steam chunk. Wait
    // for one verified write, but let unrelated positional reads proceed.
    private func ensure(_ archive: Archive, file: Int, part: Int, deadline: DispatchTime) -> Int32 {
        let key = Request(file: file, part: part)
        readLock.lock()
        if archive.verified[part] {
            readLock.unlock()
            return 0
        }
        if let previous = pending[key] {
            readLock.unlock()
            return previous.done.wait(timeout: deadline) == .success ? previous.error : ETIMEDOUT
        }
        let ticket = Pending()
        pending[key] = ticket
        readLock.unlock()

        let error: Int32
        if permits.wait(timeout: deadline) == .success {
            error = autoreleasepool { fill(archive.fd, chunk: archive.chunks[part], seed: part, deadline: deadline) }
            permits.signal()
        } else {
            error = ETIMEDOUT
        }

        readLock.lock()
        let report = error != 0 && error != lastError
        lastError = error
        if error == 0 { archive.verified[part] = true }
        ticket.error = error
        pending[key] = nil
        readLock.unlock()
        ticket.done.leave()
        if report { SteamLog.event("[ideck-packs] errno=\(error)") }
        return error
    }

    private static func matches(_ bytes: Data, _ chunk: DepotManifest.ChunkEntry) -> Bool {
        bytes.count == Int(chunk.uncompressedSize) && Insecure.SHA1.hash(data: bytes).elementsEqual(chunk.sha)
    }

    private static func cached(_ fd: Int32, _ chunk: DepotManifest.ChunkEntry) throws -> Bool {
        let length = Int(chunk.uncompressedSize), pos = off_t(chunk.offset)
        var local = Data(count: length)
        let count = local.withUnsafeMutableBytes { bytes in
            var result: Int
            repeat { result = pread(fd, bytes.baseAddress!, length, pos) } while result < 0 && errno == EINTR
            return result
        }
        guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return count == length && matches(local, chunk)
    }

    private static func space(_ fd: Int32, _ chunk: DepotManifest.ChunkEntry) -> Bool {
        var fs = statfs()
        return fstatfs(fd, &fs) == 0 &&
            DeckMacPacks.canStore(bytes: chunk.uncompressedSize, blockSize: fs.f_bsize,
                                  availableBlocks: UInt64(clamping: fs.f_bavail))
    }

    private func fill(_ fd: Int32, chunk: DepotManifest.ChunkEntry, seed: Int, deadline: DispatchTime) -> Int32 {
        do {
            if try Self.cached(fd, chunk) { return 0 }
            guard Self.space(fd, chunk) else { return ENOSPC }
            let data = try receive(chunk, seed: seed, deadline: deadline)
            return store(data, in: fd, chunk: chunk)
        } catch let error as POSIXError {
            return error.code.rawValue
        } catch { return EIO }
    }

    private func store(_ data: Data, in fd: Int32, chunk: DepotManifest.ChunkEntry) -> Int32 {
        guard Self.matches(data, chunk) else { return EIO }
        writeLock.lock()
        defer { writeLock.unlock() }
        guard Self.space(fd, chunk) else { return ENOSPC }
        let length = data.count, pos = off_t(chunk.offset)
        let status: Int32 = data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let n = pwrite(fd, bytes.baseAddress! + written, length - written, pos + off_t(written))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return n == 0 ? EIO : errno }
                written += n
            }
            return 0
        }
        if status == 0 {
            let previous = fetched
            fetched += UInt64(length)
            if previous == 0 || previous >> 26 != fetched >> 26 {
                SteamLog.event("[ideck-packs] received=\(fetched)")
            }
        }
        return status
    }
}
#endif
