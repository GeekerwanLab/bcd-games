// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

/// A transaction stays on the game's volume, including on removable media.
/// The only names in its private directory are UUIDs, receipts and numbered
/// slots. No archive gets to name a backup, and old EXEs are not discoverable
/// as alternate launch choices. Every rename is exclusive and descriptor-relative.
struct DeckFilePlan: Sendable, Identifiable {
    struct Change: Codable, Sendable {
        let path: String
        let from: String?
        let before: DeckFileStamp?
        let after: DeckFileStamp?
        var tree: [String: DeckFileStamp]? = nil
    }

    struct Record: Codable, Sendable {
        let title: String
        let created: Date
        let changes: [Change]
    }

    let id: UUID
    let root: DeckFileRoot
    let record: Record
    let interrupted: Bool
    var discarding = false
    var conflicts: [String] { record.changes.compactMap { $0.before != nil && $0.after != nil ? $0.path : nil } }
    var count: Int { record.changes.count }
    var savedBytes: Int64 {
        var total: Int64 = 0
        func add(_ size: Int64) {
            guard size >= 0 else { return }
            total += min(size, Int64.max - total)
        }
        for change in record.changes {
            guard let old = change.before else { continue }
            if old.directory { change.tree?.values.forEach { add($0.size) } }
            else { add(old.size) }
        }
        return total
    }

    static func withVault<T>(_ root: DeckFileRoot, create: Bool, _ body: (Int32) throws -> T) throws -> T {
        try root.withRoot { dir in
            try DeckFileRoot.folder(dir, DeckFilePath.vault, create: create) { vault in
                guard try DeckFileStamp.read(vault).device == root.identity.device else { throw DeckFileError.path }
                return try body(vault)
            }
        }
    }

    func withSlots<T>(_ body: (Int32) throws -> T) throws -> T {
        try Self.withVault(root, create: false) { try DeckFileRoot.folder($0, id.uuidString, body) }
    }

    private static func move(_ src: Int32, _ from: String, _ dest: Int32, _ to: String, _ stamp: DeckFileStamp) throws {
        guard try DeckFileRoot.stamp(src, from) == stamp else { throw DeckFileError.changed }
        guard renameatx_np(src, from, dest, to, UInt32(RENAME_EXCL)) == 0 else { throw DeckFileError.system }
    }

    private func transfer(_ path: DeckFilePath, from: String?, slots: Int32, slot: String,
                          stamp: DeckFileStamp, undo: Bool) throws {
        try root.withFolder(path.parent) { dir in
            func swap(_ other: Int32, _ name: String) throws {
                if undo {
                    if stamp.directory && from == nil {
                        let empty = try DeckFileRoot.folder(dir, path.name) { try DeckFileRoot.names($0).isEmpty }
                        guard empty else { throw DeckFileError.recovery }
                    }
                    try Self.move(dir, path.name, other, name, stamp)
                } else {
                    try Self.move(other, name, dir, path.name, stamp)
                }
            }
            if let from {
                let origin = try DeckFilePath(from)
                try root.check(origin, subtree: true)
                try root.withFolder(origin.parent) { try swap($0, origin.name) }
            } else {
                try swap(slots, slot)
            }
        }
    }

    private func rollback(_ slots: Int32, through count: Int) throws {
        for i in (0..<count).reversed() {
            let change = record.changes[i]
            let path = try DeckFilePath(change.path)
            try root.check(path, subtree: true)
            let original = try DeckFileRoot.stamp(slots, "\(i).old")
            // A missing backup means the old destination was never displaced
            // or has already been restored during a previous recovery.
            if change.before != nil && original == nil { continue }
            guard change.before == original else { throw DeckFileError.recovery }
            if let after = change.after {
                let source: DeckFileStamp?
                if let from = change.from {
                    source = try root.stamp(DeckFilePath(from))
                } else {
                    source = try DeckFileRoot.stamp(slots, "\(i).in")
                }
                if source == nil {
                    try transfer(path, from: change.from, slots: slots, slot: "\(i).in", stamp: after, undo: true)
                } else if source != after { throw DeckFileError.recovery }
            }
            if let original {
                try root.withFolder(path.parent) { try Self.move(slots, "\(i).old", $0, path.name, original) }
            }
        }
    }

    private func clean(_ slots: Int32) {
        for (i, change) in record.changes.enumerated() where change.from == nil {
            guard let s = change.after, (try? DeckFileRoot.stamp(slots, "\(i).in")) == s else { continue }
            _ = unlinkat(slots, "\(i).in", s.directory ? AT_REMOVEDIR : 0)
        }
    }

    private func removeEmpty() {
        try? Self.withVault(root, create: false) { _ = unlinkat($0, id.uuidString, AT_REMOVEDIR) }
    }

    func discard() {
        try? withSlots { slots in
            guard try DeckFileRoot.stamp(slots, "pending") == nil, try DeckFileRoot.stamp(slots, "done") == nil else { return }
            clean(slots)
        }
        removeEmpty()
    }

    func commit(overwrite: Bool) throws {
        guard count > 0 else { throw DeckFileError.message("没有可写入的文件。") }
        guard overwrite || conflicts.isEmpty else { throw DeckFileError.duplicate }
        let data = try JSONEncoder().encode(record)
        guard data.count <= Self.maxRecord else { throw DeckFileError.limit }
        try Task.checkCancellation()
        try withSlots { slots in
            guard try DeckFileRoot.stamp(slots, "done") == nil else { throw DeckFileError.changed }
            let fd = openat(slots, "journal", O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw DeckFileError.system }
            let journal = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try journal.write(contentsOf: data)
                try journal.synchronize()
                let marker = try DeckFileStamp.read(fd)
                try journal.close()
                try Self.move(slots, "journal", slots, "pending", marker)
                var started = 0
                do {
                    for (index, change) in record.changes.enumerated() {
                        try Task.checkCancellation()
                        let path = try DeckFilePath(change.path)
                        try root.check(path, subtree: true)
                        guard try root.stamp(path) == change.before else { throw DeckFileError.changed }
                        if let expected = change.tree {
                            let source = try DeckFilePath(change.from ?? change.path)
                            guard let stamp = change.from == nil ? change.before : change.after,
                                  try root.inventory(.init(path: source, stamp: stamp)) == expected else {
                                throw DeckFileError.changed
                            }
                        }
                        if let before = change.before {
                            try root.withFolder(path.parent) { try Self.move($0, path.name, slots, "\(index).old", before) }
                        }
                        started = index + 1
                        if let after = change.after {
                            try transfer(path, from: change.from, slots: slots, slot: "\(index).in", stamp: after, undo: false)
                        }
                    }
                    try Self.move(slots, "pending", slots, "done", marker)
                } catch {
                    do {
                        try rollback(slots, through: started)
                        guard unlinkat(slots, "pending", 0) == 0 else { throw DeckFileError.recovery }
                    } catch { throw DeckFileError.recovery }
                    throw error
                }
            } catch {
                try? journal.close()
                _ = unlinkat(slots, "journal", 0)
                throw error
            }
        }
    }

    /// Check the entire change set before renaming even the first file.
    /// Otherwise a save created under a new folder could leave a partial
    /// undo when the final rename finds that the folder is no longer empty.
    private func checkUndo(_ slots: Int32) throws {
        var children = [DeckFilePath: Set<String>]()
        for (i, change) in record.changes.enumerated() {
            try Task.checkCancellation()
            let path = try DeckFilePath(change.path)
            try root.check(path, subtree: true)
            guard try root.stamp(path) == change.after,
                  try DeckFileRoot.stamp(slots, "\(i).old") == change.before else { throw DeckFileError.recovery }
            if let from = change.from {
                let origin = try DeckFilePath(from)
                try root.check(origin, subtree: true)
                guard try root.stamp(origin) == nil else { throw DeckFileError.recovery }
                if let after = change.after, after.directory {
                    guard try root.inventory(.init(path: path, stamp: after)) == change.tree else {
                        throw DeckFileError.recovery
                    }
                }
            } else if let after = change.after {
                if after.directory { children[path] = [] }
                children[path.parent]?.insert(path.name)
            }
        }
        for (folder, expected) in children {
            try Task.checkCancellation()
            let actual = try root.withFolder(folder, DeckFileRoot.names)
            guard actual.count == expected.count, Set(actual) == expected else { throw DeckFileError.recovery }
        }
    }

    /// Undo never overwrites a file changed by a later game session.
    func undo() throws {
        guard !discarding else { throw DeckFileError.recovery }
        try withSlots { slots in
            if !interrupted {
                guard let done = try DeckFileRoot.stamp(slots, "done") else { throw DeckFileError.changed }
                try checkUndo(slots)
                try Self.move(slots, "done", slots, "pending", done)
            } else if try DeckFileRoot.stamp(slots, "pending") == nil { throw DeckFileError.changed }
            do { try rollback(slots, through: count) } catch { throw DeckFileError.recovery }
            guard unlinkat(slots, "pending", 0) == 0 else { throw DeckFileError.recovery }
            clean(slots)
        }
        removeEmpty()
    }

    /// Only invoked after the player explicitly gives up this undo point.
    /// Never use a path from a receipt as a removal target. All deletions are
    /// inside the numbered backup slots and match the recorded identities.
    /// A disconnect during cleanup leaves a resumable marker, not a false undo.
    func discardBackup() throws {
        guard !interrupted || discarding, try Self.latest(root)?.id == id else { throw DeckFileError.changed }
        try withSlots { slots in
            let source = discarding ? "discarding" : "done"
            guard let marker = try DeckFileRoot.stamp(slots, source),
                  try DeckFileRoot.stamp(slots, "pending") == nil else { throw DeckFileError.recovery }
            func remove(_ fd: Int32, _ name: String, _ expected: DeckFileStamp) throws {
                guard try DeckFileRoot.stamp(fd, name) == expected else { throw DeckFileError.changed }
                guard unlinkat(fd, name, expected.directory ? AT_REMOVEDIR : 0) == 0 else { throw DeckFileError.system }
            }
            func inspect(_ clearing: Bool) throws {
                for (i, change) in record.changes.enumerated() {
                    try Task.checkCancellation()
                    let slot = "\(i).old"
                    guard let found = try DeckFileRoot.stamp(slots, slot) else {
                        if change.before != nil && !discarding { throw DeckFileError.changed }
                        continue
                    }
                    guard found == change.before else { throw DeckFileError.changed }
                    if found.directory {
                        guard let members = change.tree, change.after == nil else { throw DeckFileError.recovery }
                        try DeckFileRoot.folder(slots, slot) { parent in
                            guard try DeckFileStamp.read(parent) == found else { throw DeckFileError.changed }
                            var seen = 0
                            try DeckFileRoot.walkFiles(parent, parent: .root) { fd, path, stamp in
                                guard members[path.string] == stamp else { throw DeckFileError.changed }
                                seen += 1
                                if clearing { try remove(fd, path.name, stamp) }
                            }
                            if !discarding && seen != members.count { throw DeckFileError.changed }
                        }
                    }
                    if clearing { try remove(slots, slot, found) }
                }
            }
            try inspect(false)
            if !discarding { try Self.move(slots, "done", slots, "discarding", marker) }
            do {
                try inspect(true)
                try remove(slots, "discarding", marker)
            } catch { throw DeckFileError.recovery }
        }
        removeEmpty()
    }

    static let maxRecord = 16 * 1024 * 1024

    static func latest(_ root: DeckFileRoot) throws -> Self? {
        guard try root.withRoot({ try DeckFileRoot.stamp($0, DeckFilePath.vault) }) != nil else { return nil }
        return try withVault(root, create: false) { vault in
            var last: (id: UUID, date: Int, nanos: Int)?
            func load(_ id: UUID, _ marker: String) throws -> Self {
                try DeckFileRoot.folder(vault, id.uuidString) { slots in
                    let fd = openat(slots, marker, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    guard fd >= 0 else { throw DeckFileError.system }
                    let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    defer { try? h.close() }
                    let info = try DeckFileStamp.read(fd)
                    guard !info.directory, info.size <= Self.maxRecord, let data = try h.read(upToCount: Self.maxRecord),
                          let record = try? JSONDecoder().decode(Record.self, from: data),
                          !record.changes.isEmpty, record.changes.count <= DeckFileBatch.maxCount else { throw DeckFileError.recovery }
                    return Self(id: id, root: root, record: record, interrupted: marker != "done", discarding: marker == "discarding")
                }
            }
            for name in try DeckFileRoot.names(vault) {
                guard let id = UUID(uuidString: name), name == id.uuidString else { continue }
                let pending = try DeckFileRoot.folder(vault, name) { dir -> String? in
                    for marker in ["pending", "discarding"] where try DeckFileRoot.stamp(dir, marker) != nil {
                        return marker
                    }
                    if let stamp = try DeckFileRoot.stamp(dir, "done"),
                       last == nil || (stamp.seconds, stamp.nanos) > (last!.date, last!.nanos) {
                        last = (id, stamp.seconds, stamp.nanos)
                    }
                    return nil
                }
                if let pending { return try load(id, pending) }
            }
            return try last.map { try load($0.id, "done") }
        }
    }
}
