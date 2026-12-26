// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A reviewable, per-game mapping. Never guess a target from a chapter
/// number, store name or relative path inside a patch header.
struct DeckDeltaPackage: Sendable {
    struct Mapping: Identifiable, Sendable {
        let patch: DeckFileItem
        let header: DeckDeltaHeader
        var target: DeckFileItem?
        var expected = ""
        var id: String { patch.id }
        var digest: String? { header.original ?? DeckDeltaHeader.digest(expected) }
    }

    struct Asset: Identifiable, Sendable {
        let source: DeckFileItem
        let destination: DeckFilePath
        var id: String { source.id }
    }

    let folder: DeckFilePath
    let root: DeckFileRoot
    var mappings: [Mapping]
    var assets: [Asset]
    var includeAssets = false
    var ignored: Int
    var ready: Bool {
        !mappings.isEmpty && mappings.allSatisfy {
            $0.target != nil && ($0.expected.isEmpty || $0.digest != nil)
        }
    }

    /// A single selected patch may live alongside the game. Batch resources
    /// require a separate, user-selected patch directory. Executable content
    /// and likely saves can only be imported manually with the file manager.
    static func scan(_ root: DeckFileRoot, folder: DeckFilePath, single: DeckFileItem? = nil) throws -> Self {
        var mappings: [Mapping] = []
        var assets: [Asset] = []
        var ignored = 0
        var seen = 0
        func collect(_ path: DeckFilePath) throws {
            let listing = try root.list(path)
            ignored += listing.skipped
            for item in listing.items {
                try Task.checkCancellation()
                seen += 1
                guard seen <= DeckFileBatch.maxCount else { throw DeckFileError.limit }
                if let single, item.id != single.id { continue }
                if item.patch {
                    if let single, single.stamp != item.stamp { throw DeckFileError.changed }
                    guard mappings.count < 128 else { throw DeckFileError.limit }
                    let header = try DeckDeltaDecoder(item, in: root).header
                    mappings.append(.init(patch: item, header: header))
                } else if single == nil, !folder.isRoot {
                    if item.name.hasPrefix(".") || ["save","saves","saved","backup","backups","userdata","__macosx"]
                        .contains(item.name.lowercased()) {
                        ignored += 1
                    } else if item.folder { try collect(item.path) }
                    else if item.archive || ["exe","dll","ocx","com","bat","cmd","reg","msi","ps1","vbs","scr","lnk",
                                             "sav","save","bak","url","dylib","sh"].contains(item.ext) {
                        ignored += 1
                    } else {
                        let relative = item.path.parts.dropFirst(folder.parts.count).joined(separator: "/")
                        let target = try DeckFilePath(relative)
                        guard !folder.contains(target) else { throw DeckFileError.path }
                        try root.check(target, subtree: true)
                        assets.append(.init(source: item, destination: target))
                    }
                }
            }
        }
        try collect(folder)
        guard !mappings.isEmpty else { throw DeckFileError.message("没有找到可用的 xdelta 或 VCDIFF 补丁。") }
        let names = Set(mappings.compactMap { row in
            row.header.original != nil ? row.header.hint.map(DeckFilePath.fold) : nil
        })
        let hashes = Set(mappings.compactMap { $0.header.original })
        var matches = [String: [DeckFileItem]]()
        var candidates = 0, visited = 0, complete = true
        func search(_ path: DeckFilePath) throws {
            for item in try root.list(path).items {
                try Task.checkCancellation()
                visited += 1
                if !complete || visited > 100_000 { complete = false; return }
                if !folder.isRoot && folder.contains(item.path) { continue }
                if item.folder {
                    try search(item.path)
                } else if !item.patch, names.contains(DeckFilePath.fold(item.name)) {
                    if candidates >= 256 { complete = false; return }
                    candidates += 1
                    let digest = try root.sha256(item)
                    if hashes.contains(digest) { matches[digest,default:[]].append(item) }
                }
            }
        }
        if !names.isEmpty { try search(.root) }
        // A partial enumeration cannot prove that the matching copy is unique.
        for i in mappings.indices where complete {
            guard let expected = mappings[i].header.original,
                  let found = matches[expected], found.count == 1 else { continue }
            mappings[i].target = found[0]
        }
        return Self(folder: folder, root: root, mappings: mappings, assets: assets, ignored: ignored)
    }

    func apply(to batch: DeckFileBatch) throws {
        guard root.matches(batch.root), ready else { throw DeckFileError.changed }
        var paths = Set<String>()
        var total: Int64 = 0
        for row in mappings {
            try Task.checkCancellation()
            guard let target = row.target, !target.folder, !target.patch,
                  paths.insert(target.path.key).inserted else { throw DeckFileError.duplicate }
            let delta = try DeckDeltaDecoder(row.patch, in: root)
            guard delta.header.original == row.header.original, delta.header.result == row.header.result else {
                throw DeckFileError.changed
            }
            if let expected = row.digest, try root.sha256(target) != expected {
                throw DeckFileError.message("「\(target.path.string)」的 SHA-256 不符。请核对版本或先恢复原版文件。")
            }
            let input = try root.read(target)
            defer { try? input.close() }
            try batch.file(target.path, size: nil) { output in
                let report = try delta.apply(source: input, output: output) { batch.progress($0) }
                guard report.size <= DeckFileBatch.maxArchiveBytes - total else { throw DeckFileError.limit }
                total += report.size
                guard try DeckFileStamp.read(input.fileDescriptor) == target.stamp,
                      try root.stamp(target.path) == target.stamp else { throw DeckFileError.changed }
            }
        }
        if includeAssets {
            for file in assets {
                guard paths.insert(file.destination.key).inserted else { throw DeckFileError.duplicate }
                try batch.copy(file.source, to: file.destination)
            }
        }
    }
}
