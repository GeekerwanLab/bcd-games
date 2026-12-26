// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

/// A synchronous, single-worker staging area. It produces an immutable plan
/// that can wait for the user's overwrite confirmation on the main actor.
final class DeckFileBatch {
    typealias Progress = @Sendable (Int64) -> Void
    static let maxCount = 40_000
    static let maxArchiveBytes: Int64 = 32 << 30
    let root: DeckFileRoot
    let id = UUID()
    private let title: String
    private let slots: Int32
    private let report: Progress?
    private var changes = [DeckFilePlan.Change]()
    private var folders = [String: DeckFilePath]()
    private var created = Set<DeckFilePath>()
    private var files = Set<String>()
    private var names = [DeckFilePath: [String: String]]()
    private var bytes: Int64 = 0
    private var lastReport = ContinuousClock.now
    private var published = false

    func progress(_ partial: Int64 = 0) {
        let now = ContinuousClock.now
        if now - lastReport >= .milliseconds(120) {
            report?(bytes + partial)
            lastReport = now
        }
    }

    init(_ root: DeckFileRoot, title: String, progress: Progress? = nil) throws {
        guard try DeckFilePlan.latest(root)?.interrupted != true else { throw DeckFileError.recovery }
        self.root = root
        self.title = title
        self.report = progress
        let name = id.uuidString
        slots = try DeckFilePlan.withVault(root, create: true) { dir in
            guard mkdirat(dir, name, 0o700) == 0 else { throw DeckFileError.system }
            let fd = openat(dir, name, DeckFileRoot.directoryFlags)
            guard fd >= 0 else { throw DeckFileError.system }
            return fd
        }
    }

    deinit {
        if !published { plan.discard() }
        close(slots)
    }

    private var plan: DeckFilePlan {
        .init(id: id, root: root, record: .init(title: title, created: Date(), changes: changes), interrupted: false)
    }

    func finish() throws -> DeckFilePlan {
        guard !published, !changes.isEmpty else { throw DeckFileError.message("没有需要写入的文件。") }
        try Task.checkCancellation()
        published = true
        return plan
    }

    private func validate(_ path: DeckFilePath) throws {
        try Task.checkCancellation()
        guard !path.isRoot, !published else { throw DeckFileError.path }
        guard changes.count < Self.maxCount else { throw DeckFileError.limit }
        try root.check(path, subtree: true)
    }

    /// On a case-sensitive external disk we still must not create two aliases
    /// for the same Windows file. Preserve the actual spelling of existing paths.
    private func match(_ requested: DeckFilePath) throws -> DeckFilePath {
        let parent = requested.parent
        if created.contains(parent) { return requested }
        if names[parent] == nil {
            var entries = [String: String]()
            for name in try root.withFolder(parent, DeckFileRoot.names) {
                let key = DeckFilePath.fold(name)
                entries[key] = entries[key] == nil ? name : ""
            }
            names[parent] = entries
        }
        guard let found = names[parent]?[DeckFilePath.fold(requested.name)] else { return requested }
        guard !found.isEmpty else { throw DeckFileError.duplicate }
        return try parent.child(found)
    }

    private func original(_ path: DeckFilePath) throws -> DeckFileStamp? {
        if created.contains(path.parent) { return nil }
        return try root.stamp(path)
    }

    @discardableResult
    func directory(_ requested: DeckFilePath, requireNew: Bool = false) throws -> DeckFilePath {
        if requested.isRoot { return requested }
        if let existing = folders[requested.key] {
            guard !requireNew else { throw DeckFileError.duplicate }
            return existing
        }
        guard !files.contains(requested.key) else { throw DeckFileError.duplicate }
        let parent = try directory(requested.parent)
        let path = try match(parent.child(requested.name))
        try root.check(path)
        if let existing = try original(path) {
            guard existing.directory, !requireNew else { throw DeckFileError.duplicate }
        } else {
            try validate(path)
            let slot = "\(changes.count).in"
            guard mkdirat(slots, slot, 0o700) == 0, let stamp = try DeckFileRoot.stamp(slots, slot)
            else { throw DeckFileError.system }
            changes.append(.init(path: path.string, from: nil, before: nil, after: stamp))
            created.insert(path)
        }
        folders[requested.key] = path
        return path
    }

    func file(_ requested: DeckFilePath, size: Int64?, write: (FileHandle) throws -> Void) throws {
        try validate(requested)
        guard files.insert(requested.key).inserted, folders[requested.key] == nil else { throw DeckFileError.duplicate }
        let parent = try directory(requested.parent)
        let path = try match(parent.child(requested.name))
        try validate(path)
        let before = try original(path)
        guard before?.directory != true else { throw DeckFileError.duplicate }
        if let size {
            guard size >= 0 else { throw DeckFileError.limit }
            if let free = DeckFileRoot.free(slots), size > free - (16 << 20) { throw DeckFileError.space }
        }
        let slot = "\(changes.count).in"
        let fd = openat(slots, slot, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DeckFileError.system }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try write(output)
            try Task.checkCancellation()
            let stamp = try DeckFileStamp.read(fd)
            guard size == nil || size == stamp.size else { throw DeckFileError.changed }
            try output.close()
            changes.append(.init(path: path.string, from: nil, before: before, after: stamp))
            bytes += stamp.size
            progress()
        } catch {
            try? output.close()
            _ = unlinkat(slots, slot, 0)
            throw error
        }
    }

    private func copy(_ input: FileHandle, stamp: DeckFileStamp, to target: DeckFilePath) throws {
        try file(target, size: stamp.size) { output in
            var copied: Int64 = 0
            while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                copied += Int64(chunk.count)
                guard copied <= stamp.size else { throw DeckFileError.changed }
                try output.write(contentsOf: chunk)
                progress(copied)
            }
            guard try DeckFileStamp.read(input.fileDescriptor) == stamp else { throw DeckFileError.changed }
        }
    }

    /// The caller owns any security-scoped access. Walk the selected directory
    /// by descriptor too, so a link in a dropped folder cannot import a secret.
    func add(_ url: URL, to parent: DeckFilePath, name: String? = nil) throws {
        guard url.isFileURL else { throw DeckFileError.path }
        let path = try parent.child(name ?? url.lastPathComponent)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw DeckFileError.system }
        try ingest(fd, path)
    }

    private func ingest(_ fd: Int32, _ path: DeckFilePath) throws {
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try validate(path)
        let source = try DeckFileStamp.read(fd)
        if !source.directory { try copy(handle, stamp: source, to: path); return }
        guard source != root.identity else { throw DeckFileError.path }
        try directory(path)
        for name in try DeckFileRoot.names(fd) {
            if name == ".DS_Store" { continue }
            let child = try path.child(name)
            let next = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard next >= 0 else { throw DeckFileError.system }
            try ingest(next, child)
        }
    }

    private func walk(_ item: DeckFileItem, to path: DeckFilePath, count: inout Int) throws {
        try Task.checkCancellation()
        count += 1
        guard count <= Self.maxCount else { throw DeckFileError.limit }
        guard try root.stamp(item.path) == item.stamp else { throw DeckFileError.changed }
        if item.folder {
            try directory(path)
            let listing = try root.list(item.path)
            guard listing.skipped == 0 else { throw DeckFileError.unsupported }
            for child in listing.items { try walk(child, to: path.child(child.name), count: &count) }
        } else {
            let input = try root.read(item)
            defer { try? input.close() }
            try copy(input, stamp: item.stamp, to: path)
        }
    }

    func copy(_ item: DeckFileItem, to path: DeckFilePath) throws {
        guard !item.path.contains(path), !path.contains(item.path) else { throw DeckFileError.path }
        try root.check(item.path, subtree: true)
        var count = 0
        try walk(item, to: path, count: &count)
    }

    /// An explicit delete is a recoverable move into the transaction.
    func relocate(_ item: DeckFileItem, to destination: DeckFilePath?) throws {
        guard changes.isEmpty else { throw DeckFileError.busy }
        try validate(item.path)
        let tree = try root.inventory(item)
        guard let destination else {
            changes.append(.init(path: item.path.string, from: nil, before: item.stamp, after: nil, tree: tree))
            return
        }
        guard !item.path.contains(destination), !destination.contains(item.path) else { throw DeckFileError.path }
        let target = try match(destination)
        try validate(target)
        let before = try root.stamp(target)
        if let before, before.directory || item.folder { throw DeckFileError.duplicate }
        changes.append(.init(path: target.string, from: item.path.string, before: before, after: item.stamp, tree: tree))
    }
}
