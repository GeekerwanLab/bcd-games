// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import CryptoKit
import Darwin
import Foundation

/// Safe, reversible multi-file installer for catalogued aspect ratio mods.
/// Stages and verifies every file (SHA-256, ZIP safety, symlink/traversal rejection, conflict detection)
/// before touching the game folder, backs up replaced files as `.bak`, rolls back completely on error,
/// and records a private manifest for clean removal and resolution sync.
struct BCDAspectRatioInstallRecord: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let modID: String
    let modName: String
    let catalogCommit: String
    let installedFiles: [String]
    let backups: [BCDAspectRatioBackupEntry]
    let launcherReplacement: BCDAspectRatioLauncherReplacement?
    let iniFiles: [String]
    let addedDllOverrides: [String]
    var appliedResolution: String?
    let installedAt: Date
    var iDeckManagedHash: String? = nil
}

struct BCDAspectRatioInstaller {
    static let maxArchiveBytes: UInt64 = 256 << 20
    static let maxFileBytes: UInt64 = 256 << 20
    static let maxTotalBytes: UInt64 = 512 << 20
    private static let maxEntries = 4_096
    private static let chunkSize = 1 << 20

    let root: URL
    let vault: URL

    init(root: URL, vault: URL) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        self.vault = vault.standardizedFileURL
    }

    // MARK: - Manifest & Status

    private func manifestURL(for modID: String) -> URL {
        let safe = modID.replacingOccurrences(of: "/", with: "_")
        return vault.appendingPathComponent(safe + ".json")
    }

    func record(for modID: String) -> BCDAspectRatioInstallRecord? {
        let url = manifestURL(for: modID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BCDAspectRatioInstallRecord.self, from: data)
    }

    func hasAnyInstalledMod() -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: vault.path) else { return false }
        return names.contains { $0.hasSuffix(".json") }
    }

    func presence(for mod: BCDAspectRatioModEntry) -> BCDAspectRatioPresence {
        guard let rec = record(for: mod.id) else { return .notInstalled }
        for rel in rec.installedFiles {
            guard let target = try? resolveInside(rel, requireFileIfExists: true),
                  regularFileExists(target) else {
                return .needsAttention("部分模组文件已在 GLaDiOS 外被移动或移除。请移除模组以清理残留，或重新安装。")
            }
        }
        for backup in rec.backups {
            guard let backupURL = try? resolveInside(backup.backup, requireFileIfExists: true),
                  regularFileExists(backupURL) else {
                return .needsAttention("原文件备份（\(backup.backup)）缺失。可在 Steam 验证游戏文件以还原。")
            }
        }
        if let launcher = rec.launcherReplacement {
            guard let targetURL = try? resolveInside(launcher.target, requireFileIfExists: true),
                  let backupURL = try? resolveInside(launcher.backup, requireFileIfExists: true),
                  regularFileExists(targetURL), regularFileExists(backupURL) else {
                return .needsAttention("启动器的替换文件已在 GLaDiOS 外被修改。请先在 Steam 验证游戏文件，再移除。")
            }
        }
        return .installed(appliedResolution: rec.appliedResolution)
    }

    // MARK: - SHA-256 & Archive Verification

    static func sha256Hex(of fileURL: URL, limit: UInt64 = maxArchiveBytes) throws -> String {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BCDAspectRatioFailure("无法打开已下载的文件。") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0,
              UInt64(info.st_size) <= limit else {
            throw BCDAspectRatioFailure("下载的文件无效或超过大小限制。")
        }
        let dupFD = dup(fd)
        guard dupFD >= 0 else { throw BCDAspectRatioFailure("无法读取下载的文件。") }
        let handle = FileHandle(fileDescriptor: dupFD, closeOnDealloc: true)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: UInt64 = 0
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            total += UInt64(chunk.count)
            guard total <= limit else { throw BCDAspectRatioFailure("下载的文件超过大小限制。") }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func validateArchive(_ archiveURL: URL, expectedSHA256: String) throws {
        let actual = try sha256Hex(of: archiveURL, limit: maxArchiveBytes)
        guard actual.lowercased() == expectedSHA256.lowercased() else {
            throw BCDAspectRatioFailure("模组压缩包校验失败，已拒绝此次下载。")
        }
        let entries: [DeckModArchive.Entry]
        do {
            entries = try DeckModArchive.entries(archiveURL)
        } catch let e as DeckModArchiveError {
            throw BCDAspectRatioFailure(e.localizedDescription)
        }
        guard (1...maxEntries).contains(entries.count) else {
            throw BCDAspectRatioFailure("模组压缩包内的文件数量不符合预期。")
        }
        var totalExpanded: UInt64 = 0
        var seen = Set<String>()
        for entry in entries {
            do {
                _ = try BCDModPackages.components(entry.name)
            } catch {
                throw BCDAspectRatioFailure("模组压缩包包含不安全的路径「\(entry.name)」。")
            }
            guard seen.insert(BCDModPackages.normalized(entry.name)).inserted else {
                throw BCDAspectRatioFailure("模组压缩包内有重复路径。")
            }
            if !entry.directory {
                guard entry.size <= maxFileBytes, totalExpanded + entry.size <= maxTotalBytes else {
                    throw BCDAspectRatioFailure("模组解压后的大小超过限制。")
                }
                totalExpanded += entry.size
            }
        }
        // Reject Unix special files (symlinks/FIFOs/devices/sockets) in central directory external attributes.
        try rejectSpecialZipEntries(at: archiveURL)
    }

    private static func rejectSpecialZipEntries(at url: URL) throws {
        let invalid = BCDAspectRatioFailure("无法验证模组压缩包的结构。")
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard length >= 22 else { throw invalid }
        let tailSize = Int(min(length, 65_557))
        try handle.seek(toOffset: length - UInt64(tailSize))
        let tail = try handle.read(upToCount: tailSize) ?? Data()
        func u16(_ d: Data, _ at: Int) -> UInt64 { UInt64(d[d.startIndex + at]) | UInt64(d[d.startIndex + at + 1]) << 8 }
        func u32(_ d: Data, _ at: Int) -> UInt64 { u16(d, at) | u16(d, at + 2) << 16 }
        func u64(_ d: Data, _ at: Int) -> UInt64 { u32(d, at) | u32(d, at + 4) << 32 }
        guard let eocd = stride(from: tailSize - 22, through: 0, by: -1).first(where: { u32(tail, $0) == 0x06054b50 }) else {
            throw invalid
        }
        var dirSize = u32(tail, eocd + 12)
        var dirOffset = u32(tail, eocd + 16)
        let eocdOffset = length - UInt64(tailSize) + UInt64(eocd)
        if dirSize == 0xffff_ffff || dirOffset == 0xffff_ffff, eocdOffset >= 20 {
            try handle.seek(toOffset: eocdOffset - 20)
            let locator = try handle.read(upToCount: 20) ?? Data()
            if locator.count == 20, u32(locator, 0) == 0x07064b50 {
                try handle.seek(toOffset: u64(locator, 8))
                let rec = try handle.read(upToCount: 56) ?? Data()
                if rec.count == 56, u32(rec, 0) == 0x06064b50 {
                    dirSize = u64(rec, 40)
                    dirOffset = u64(rec, 48)
                }
            }
        }
        guard dirSize <= 64 << 20, dirOffset + dirSize <= length else { throw invalid }
        try handle.seek(toOffset: dirOffset)
        let directory = try handle.read(upToCount: Int(dirSize)) ?? Data()
        var pos = 0
        while pos + 46 <= directory.count {
            guard u32(directory, pos) == 0x02014b50 else { throw invalid }
            let nameLen = Int(u16(directory, pos + 28))
            let extraLen = Int(u16(directory, pos + 30))
            let commentLen = Int(u16(directory, pos + 32))
            guard pos + 46 + nameLen <= directory.count else { throw invalid }
            let madeBy = u16(directory, pos + 4) >> 8
            let attrs = u32(directory, pos + 38)
            let nameData = directory.subdata(in: (pos + 46)..<(pos + 46 + nameLen))
            let rawName = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            let isDir = rawName.hasSuffix("/") || rawName.hasSuffix("\\")
            if madeBy == 3 {
                let kind = (attrs >> 16) & 0xf000
                guard kind == 0 || (isDir ? kind == 0x4000 : kind == 0x8000) else {
                    throw BCDAspectRatioFailure("模组压缩包包含符号链接或特殊文件。")
                }
            }
            pos += 46 + nameLen + extraLen + commentLen
        }
    }

    // MARK: - Install (Archive or Directory Files)

    /// Installs a verified archive mod into `root`, rewriting INI resolution and backing up replaced files.
    @discardableResult
    func installFromArchive(
        mod: BCDAspectRatioModEntry,
        archiveURL: URL,
        resolution: (width: Int, height: Int)?,
        addedDllOverrides: [String],
        catalogCommit: String = BCDAspectRatioCatalog.pinnedCommit
    ) throws -> BCDAspectRatioInstallRecord {
        guard mod.source.kind == "archive", let expectedSHA = mod.source.sha256, !expectedSHA.isEmpty else {
            throw BCDAspectRatioFailure("此模组缺少可验证的压缩包校验值。")
        }
        guard !mod.isManual, !mod.isAuthorDownload else {
            throw BCDAspectRatioFailure("此模组需要手动安装。")
        }
        guard record(for: mod.id) == nil else {
            throw BCDAspectRatioFailure("已安装此宽高比模组。")
        }
        try Self.validateArchive(archiveURL, expectedSHA256: expectedSHA)

        let fm = FileManager.default
        try fm.createDirectory(at: vault, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let scratch = vault.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }

        let extracted = scratch.appendingPathComponent("extracted", isDirectory: true)
        _ = try DeckModArchive.unpack(archiveURL, to: extracted)

        let sourceMap = try mod.sourceFileMap()
        var stagedSourceFiles: [String: URL] = [:]
        for (targetRel, archiveRel) in sourceMap {
            let memberURL = try resolveInsideRoot(archiveRel, base: extracted, requireFileIfExists: true)
            guard regularFileExists(memberURL) else {
                throw BCDAspectRatioFailure("模组压缩包缺少必需的文件「\(archiveRel)」。")
            }
            stagedSourceFiles[targetRel] = memberURL
        }

        return try commitStagedMod(
            mod: mod,
            primarySourceFiles: stagedSourceFiles,
            scratch: scratch,
            resolution: resolution,
            addedDllOverrides: addedDllOverrides,
            catalogCommit: catalogCommit
        )
    }

    /// Installs a verified directory-source mod from individually downloaded files (`relativeTargetPath -> localURL`).
    @discardableResult
    func installFromDirectoryFiles(
        mod: BCDAspectRatioModEntry,
        downloadedFiles: [String: URL],
        resolution: (width: Int, height: Int)?,
        addedDllOverrides: [String],
        catalogCommit: String = BCDAspectRatioCatalog.pinnedCommit
    ) throws -> BCDAspectRatioInstallRecord {
        guard mod.source.kind == "directory", let hashes = mod.source.fileHashes, !hashes.isEmpty else {
            throw BCDAspectRatioFailure("此目录模组没有可逐个文件验证的校验值。")
        }
        guard !mod.isManual, !mod.isAuthorDownload else {
            throw BCDAspectRatioFailure("此模组需要手动安装。")
        }
        guard record(for: mod.id) == nil else {
            throw BCDAspectRatioFailure("已安装此宽高比模组。")
        }

        var verified: [String: URL] = [:]
        var totalBytes: UInt64 = 0
        for rel in mod.files {
            guard let local = downloadedFiles[rel], let expected = hashes[rel], !expected.isEmpty else {
                throw BCDAspectRatioFailure("缺少「\(rel)」的下载文件或校验值。")
            }
            let actual = try Self.sha256Hex(of: local, limit: Self.maxFileBytes)
            guard actual.lowercased() == expected.lowercased() else {
                throw BCDAspectRatioFailure("「\(rel)」校验失败，已拒绝此次下载。")
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: local.path)
            let sz = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            totalBytes += sz
            guard totalBytes <= Self.maxTotalBytes else {
                throw BCDAspectRatioFailure("模组文件的总大小超过限制。")
            }
            verified[rel] = local
        }

        let fm = FileManager.default
        try fm.createDirectory(at: vault, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let scratch = vault.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }

        return try commitStagedMod(
            mod: mod,
            primarySourceFiles: verified,
            scratch: scratch,
            resolution: resolution,
            addedDllOverrides: addedDllOverrides,
            catalogCommit: catalogCommit
        )
    }

    private func commitStagedMod(
        mod: BCDAspectRatioModEntry,
        primarySourceFiles: [String: URL],
        scratch: URL,
        resolution: (width: Int, height: Int)?,
        addedDllOverrides: [String],
        catalogCommit: String
    ) throws -> BCDAspectRatioInstallRecord {
        let fm = FileManager.default
        guard directoryExistsNoFollow(root) else {
            throw BCDAspectRatioFailure("游戏安装文件夹不可用。")
        }

        // Resolve mirrored copies whose destination directory actually exists in this installation.
        var copies: [(entry: BCDAspectRatioModEntry, sourceFiles: [String: URL])] = [(mod, primarySourceFiles)]
        if let mirrors = mod.mirrorDestinations, let primaryDest = mod.source.destination, !primaryDest.isEmpty {
            let prefix = primaryDest + "/"
            for dest in mirrors {
                guard let destURL = try? resolveInside(dest, requireFileIfExists: false),
                      directoryExistsNoFollow(destURL),
                      let mirroredMod = mod.mirrored(to: dest) else { continue }
                var mirroredSources: [String: URL] = [:]
                for (origRel, srcURL) in primarySourceFiles where origRel.hasPrefix(prefix) {
                    let mirrorRel = dest + "/" + String(origRel.dropFirst(prefix.count))
                    mirroredSources[mirrorRel] = srcURL
                }
                copies.append((mirroredMod, mirroredSources))
            }
        }

        // Stage writable copies in scratch and apply INI resolution rewrites before touching gameRoot.
        let readyDir = scratch.appendingPathComponent("ready", isDirectory: true)
        try fm.createDirectory(at: readyDir, withIntermediateDirectories: true)

        var stagedTargets: [(relPath: String, targetURL: URL, stagedURL: URL)] = []
        var seenTargets = Set<String>()
        var iniRelPaths: [String] = []
        var syncedINI = 0

        for (copyIndex, pair) in copies.enumerated() {
            let copyEntry = pair.entry
            let rules = copyEntry.effectiveIniRules
            for relPath in copyEntry.files {
                let norm = BCDModPackages.normalized(relPath)
                guard seenTargets.insert(norm).inserted else { continue }
                guard let srcURL = pair.sourceFiles[relPath] else {
                    throw BCDAspectRatioFailure("缺少「\(relPath)」的暂存文件。")
                }
                let targetURL = try resolveInside(relPath, requireFileIfExists: true)
                let stagedURL = readyDir.appendingPathComponent("\(copyIndex)-\(stagedTargets.count)-\((relPath as NSString).lastPathComponent)")
                if let iniFile = copyEntry.iniFile,
                   BCDModPackages.normalized(iniFile) == norm {
                    iniRelPaths.append(relPath)
                    let raw = try Self.screenSettings(Data(contentsOf: srcURL), mod: copyEntry)
                    if let resolution, !rules.isEmpty {
                        let rewritten = try BCDAspectRatioINI.rewrite(raw, width: resolution.width, height: resolution.height, rules: rules)
                        try rewritten.data.write(to: stagedURL, options: .withoutOverwriting)
                        if rewritten.matched { syncedINI += 1 }
                    } else {
                        try raw.write(to: stagedURL, options: .withoutOverwriting)
                    }
                } else {
                    try fm.copyItem(at: srcURL, to: stagedURL)
                }
                stagedTargets.append((relPath, targetURL, stagedURL))
            }
        }

        // Resolve and verify backups.
        let backupEntries = mod.effectiveBackups
        var backupByNormTarget: [String: (entry: BCDAspectRatioBackupEntry, targetURL: URL, backupURL: URL)] = [:]
        for entry in backupEntries {
            let targetURL = try resolveInside(entry.target, requireFileIfExists: true)
            let backupURL = try resolveInside(entry.backup, requireFileIfExists: true)
            guard regularFileExists(targetURL) || regularFileExists(backupURL) else {
                throw BCDAspectRatioFailure("原游戏文件「\(entry.target)」和备份均已丢失。请先在 Steam 验证游戏文件。")
            }
            backupByNormTarget[BCDModPackages.normalized(entry.target)] = (entry, targetURL, backupURL)
        }

        // Resolve and verify launcher replacement if defined.
        var launcherPlan: (entry: BCDAspectRatioLauncherReplacement, stagedURL: URL, targetURL: URL, backupURL: URL)?
        if let lr = mod.launcherReplacement {
            let targetURL = try resolveInside(lr.target, requireFileIfExists: true)
            let backupURL = try resolveInside(lr.backup, requireFileIfExists: true)
            guard regularFileExists(targetURL) || regularFileExists(backupURL) else {
                throw BCDAspectRatioFailure("原启动器「\(lr.target)」和备份均已丢失。请先在 Steam 验证游戏文件。")
            }
            let srcNorm = BCDModPackages.normalized(lr.source)
            let sourceURL: URL
            if let fromMod = stagedTargets.first(where: { BCDModPackages.normalized($0.relPath) == srcNorm }) {
                sourceURL = fromMod.stagedURL
            } else {
                let existingSource = try resolveInside(lr.source, requireFileIfExists: true)
                guard regularFileExists(existingSource) else {
                    throw BCDAspectRatioFailure("此游戏文件夹中缺少用于替换启动器的文件「\(lr.source)」。")
                }
                sourceURL = existingSource
            }
            let stagedLauncher = readyDir.appendingPathComponent("launcher-replacement.bin")
            try fm.copyItem(at: sourceURL, to: stagedLauncher)
            if regularFileExists(targetURL), !regularFileExists(backupURL), filesEqual(targetURL, stagedLauncher) {
                throw BCDAspectRatioFailure("启动器「\(lr.target)」已被替换，且没有备份。请先在 Steam 验证游戏文件。")
            }
            launcherPlan = (lr, stagedLauncher, targetURL, backupURL)
        }

        // Refuse to silently clobber unknown pre-existing files that are NOT declared in backups.
        var conflicts: [String] = []
        for item in stagedTargets {
            let norm = BCDModPackages.normalized(item.relPath)
            if backupByNormTarget[norm] != nil { continue }
            if let lr = launcherPlan, BCDModPackages.normalized(lr.entry.target) == norm { continue }
            if pathExistsNoFollow(item.targetURL) {
                if !regularFileExists(item.targetURL) || !filesEqual(item.targetURL, item.stagedURL) {
                    conflicts.append(item.relPath)
                }
            }
        }
        guard conflicts.isEmpty else {
            let preview = conflicts.prefix(3).joined(separator: ", ")
            let suffix = conflicts.count > 3 ? " (and \(conflicts.count - 3) more)" : ""
            throw BCDAspectRatioFailure("游戏文件夹内有冲突文件「\(preview)\(suffix)」。请先移除或备份。")
        }

        // Commit changes with full rollback stack.
        var undoActions: [() -> Void] = []
        var committed = false
        defer {
            if !committed {
                for undo in undoActions.reversed() { undo() }
            }
        }

        var installedRelPaths: [String] = []
        for item in stagedTargets {
            let norm = BCDModPackages.normalized(item.relPath)
            let createdDirs = try ensureParentDirectories(for: item.targetURL)
            for dir in createdDirs {
                undoActions.append { try? fm.removeItem(at: dir) }
            }

            if let bk = backupByNormTarget[norm] {
                let backupDirs = try ensureParentDirectories(for: bk.backupURL)
                for dir in backupDirs {
                    undoActions.append { try? fm.removeItem(at: dir) }
                }
                var createdBackup = false
                if !regularFileExists(bk.backupURL), regularFileExists(bk.targetURL) {
                    guard renamex_np(bk.targetURL.path, bk.backupURL.path, UInt32(RENAME_EXCL)) == 0 else {
                        throw BCDAspectRatioFailure("无法备份原文件「\(item.relPath)」。")
                    }
                    createdBackup = true
                    undoActions.append {
                        _ = rename(bk.backupURL.path, bk.targetURL.path)
                    }
                }
                try installFileAtomically(from: item.stagedURL, to: item.targetURL)
                if !createdBackup {
                    undoActions.append { try? fm.removeItem(at: item.targetURL) }
                }
            } else {
                let existed = regularFileExists(item.targetURL)
                try installFileAtomically(from: item.stagedURL, to: item.targetURL)
                if !existed {
                    undoActions.append { try? fm.removeItem(at: item.targetURL) }
                }
            }
            installedRelPaths.append(item.relPath)
        }

        if let lr = launcherPlan {
            let backupDirs = try ensureParentDirectories(for: lr.backupURL)
            for dir in backupDirs { undoActions.append { try? fm.removeItem(at: dir) } }
            if !regularFileExists(lr.backupURL), regularFileExists(lr.targetURL) {
                guard renamex_np(lr.targetURL.path, lr.backupURL.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw BCDAspectRatioFailure("无法备份原启动器「\(lr.entry.target)」。")
                }
                undoActions.append { _ = rename(lr.backupURL.path, lr.targetURL.path) }
            }
            try installFileAtomically(from: lr.stagedURL, to: lr.targetURL)
        }

        let appliedRes: String? = (syncedINI > 0 && syncedINI == iniRelPaths.count && resolution != nil)
            ? "\(resolution!.width)x\(resolution!.height)"
            : nil
        var record = BCDAspectRatioInstallRecord(
            schemaVersion: 1,
            modID: mod.id,
            modName: mod.name,
            catalogCommit: catalogCommit,
            installedFiles: installedRelPaths,
            backups: backupEntries,
            launcherReplacement: mod.launcherReplacement,
            iniFiles: iniRelPaths,
            addedDllOverrides: addedDllOverrides,
            appliedResolution: appliedRes,
            installedAt: Date()
        )
        record.iDeckManagedHash = managedHash(mod, record)
        try writeManifest(record)
        committed = true
        return record
    }

    // MARK: - Sync Resolution

    @discardableResult
    func syncResolution(mod: BCDAspectRatioModEntry, width: Int, height: Int) throws -> BCDAspectRatioInstallRecord {
        guard let rec = record(for: mod.id) else {
            throw BCDAspectRatioFailure("尚未安装此画幅模组。")
        }
        return try syncINI(mod, rec, width: width, height: height)
    }

    // MARK: - Clean Removal

    /// Restores backups/launcher, deletes mod files and ASI logs, removes empty parents, deletes manifest,
    /// and returns the DLL overrides this mod had added so the caller can revert ONLY those.
    @discardableResult
    func remove(mod: BCDAspectRatioModEntry) throws -> [String] {
        guard let rec = record(for: mod.id) else { return [] }
        let fm = FileManager.default

        // Pre-flight check: never leave a replaced vanilla file missing if its backup is gone.
        var backupPairs: [(target: URL, backup: URL)] = []
        var backedUpTargets = Set<String>()
        for entry in rec.backups {
            let targetURL = try resolveInside(entry.target, requireFileIfExists: true)
            let backupURL = try resolveInside(entry.backup, requireFileIfExists: true)
            if regularFileExists(targetURL) && !regularFileExists(backupURL) {
                throw BCDAspectRatioFailure(
                    "「\(entry.target)」缺少备份「\(entry.backup)」，无法安全移除。请在 Steam 验证游戏文件以还原。"
                )
            }
            backupPairs.append((targetURL, backupURL))
            backedUpTargets.insert(BCDModPackages.normalized(entry.target))
        }

        var launcherPair: (sourceRel: String, targetRel: String, target: URL, backup: URL)?
        if let lr = rec.launcherReplacement {
            let targetURL = try resolveInside(lr.target, requireFileIfExists: true)
            let backupURL = try resolveInside(lr.backup, requireFileIfExists: true)
            if regularFileExists(targetURL) && !regularFileExists(backupURL) {
                if let sourceURL = try? resolveInside(lr.source, requireFileIfExists: true),
                   regularFileExists(sourceURL), filesEqual(sourceURL, targetURL) {
                    throw BCDAspectRatioFailure(
                        "「\(lr.target)」缺少备份「\(lr.backup)」，无法安全还原。请先在 Steam 验证游戏文件。"
                    )
                }
            }
            launcherPair = (lr.source, lr.target, targetURL, backupURL)
        }

        // 1. Restore replaced original files from `.bak`.
        for pair in backupPairs where regularFileExists(pair.backup) {
            try installFileAtomically(from: pair.backup, to: pair.target)
            try? fm.removeItem(at: pair.backup)
        }

        // 2. Restore original launcher before deleting any mod-shipped replacement launcher.
        if let lr = launcherPair, regularFileExists(lr.backup) {
            try installFileAtomically(from: lr.backup, to: lr.target)
            try? fm.removeItem(at: lr.backup)
        }

        // 3. Delete mod-installed files (except backed-up originals) and companion ASI `.log` files.
        var deletedURLs: [URL] = []
        let allToDelete = rec.installedFiles + BCDAspectRatioModEntry.asiLogNames(for: rec.installedFiles)
        var seen = Set<String>()
        for rel in allToDelete {
            let norm = BCDModPackages.normalized(rel)
            guard seen.insert(norm).inserted else { continue }
            if backedUpTargets.contains(norm) { continue }
            if let lr = launcherPair, BCDModPackages.normalized(lr.targetRel) == norm { continue }
            if let url = try? resolveInside(rel, requireFileIfExists: true), regularFileExists(url) {
                try? fm.removeItem(at: url)
                deletedURLs.append(url)
            }
        }

        // 4. Clean empty directories created strictly beneath gameRoot.
        removeEmptyParents(of: deletedURLs)

        // 5. Remove private manifest.
        try? fm.removeItem(at: manifestURL(for: mod.id))
        return rec.addedDllOverrides
    }

    // MARK: - Filesystem Helpers

    private func writeManifest(_ record: BCDAspectRatioInstallRecord) throws {
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = manifestURL(for: record.modID)
        let data = try JSONEncoder().encode(record)
        try data.write(to: url, options: .atomic)
        if let fh = try? FileHandle(forWritingTo: url) {
            defer { try? fh.close() }
            try? fh.synchronize()
        }
    }

    private func resolveInside(_ relativePath: String, requireFileIfExists: Bool) throws -> URL {
        try resolveInsideRoot(relativePath, base: root, requireFileIfExists: requireFileIfExists)
    }

    private func resolveInsideRoot(_ relativePath: String, base: URL, requireFileIfExists: Bool) throws -> URL {
        let parts: [String]
        do {
            parts = try BCDModPackages.components(relativePath)
        } catch {
            throw BCDAspectRatioFailure("游戏文件夹中的路径「\(relativePath)」不安全。")
        }
        var current = base
        for (idx, part) in parts.enumerated() {
            let isLeaf = idx == parts.count - 1
            current = current.appendingPathComponent(part)
            var info = stat()
            if lstat(current.path, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                if kind == S_IFLNK {
                    throw BCDAspectRatioFailure("模组路径中不允许包含符号链接（\(relativePath)）。")
                }
                if isLeaf {
                    if requireFileIfExists && kind != S_IFREG {
                        throw BCDAspectRatioFailure("模组的目标「\(relativePath)」不是普通文件。")
                    }
                } else if kind != S_IFDIR {
                    throw BCDAspectRatioFailure("「\(relativePath)」的上一级路径不是文件夹。")
                }
            }
        }
        let canonical = current.standardizedFileURL
        guard canonical.path.hasPrefix(base.path + "/") else {
            throw BCDAspectRatioFailure("解析后的路径「\(relativePath)」超出了游戏文件夹的范围。")
        }
        return canonical
    }

    private func pathExistsNoFollow(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private func regularFileExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private func directoryExistsNoFollow(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private func filesEqual(_ a: URL, _ b: URL) -> Bool {
        var ia = stat(), ib = stat()
        guard lstat(a.path, &ia) == 0, lstat(b.path, &ib) == 0,
              (ia.st_mode & S_IFMT) == S_IFREG, (ib.st_mode & S_IFMT) == S_IFREG,
              ia.st_size == ib.st_size else { return false }
        guard let ha = try? Self.sha256Hex(of: a, limit: Self.maxFileBytes),
              let hb = try? Self.sha256Hex(of: b, limit: Self.maxFileBytes) else { return false }
        return ha == hb
    }

    private func ensureParentDirectories(for fileURL: URL) throws -> [URL] {
        let fm = FileManager.default
        var missing: [URL] = []
        var dir = fileURL.deletingLastPathComponent().standardizedFileURL
        while dir.path.hasPrefix(root.path + "/") && !directoryExistsNoFollow(dir) {
            missing.append(dir)
            dir = dir.deletingLastPathComponent().standardizedFileURL
        }
        var created: [URL] = []
        for toCreate in missing.reversed() {
            try fm.createDirectory(at: toCreate, withIntermediateDirectories: false)
            created.append(toCreate)
        }
        return created
    }

    private func installFileAtomically(from staged: URL, to destination: URL) throws {
        let fm = FileManager.default
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".bcd-ar-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: staged, to: temp)
        guard rename(temp.path, destination.path) == 0 else {
            throw BCDAspectRatioFailure("无法将「\(destination.lastPathComponent)」放入游戏文件夹。")
        }
    }

    private func removeEmptyParents(of deletedFiles: [URL]) {
        let fm = FileManager.default
        for file in deletedFiles {
            var dir = file.deletingLastPathComponent().standardizedFileURL
            while dir.path.hasPrefix(root.path + "/") {
                guard let contents = try? fm.contentsOfDirectory(atPath: dir.path), contents.isEmpty else { break }
                guard (try? fm.removeItem(at: dir)) != nil else { break }
                dir = dir.deletingLastPathComponent().standardizedFileURL
            }
        }
    }
}

// SPDX-License-Identifier: GPL-3.0-only
// Appended to BCDAspectRatioInstaller.swift in the build tree. The host
// tests use exactly the same installer, including the normal uninstall path.
extension BCDAspectRatioInstaller {
    private static func fingerprint(_ file: Data) -> String {
        SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
    }

    // A screen fix must not quietly turn on the developer console or
    // change the user's postprocessing. Start with the verified 0.8.5 INI.
    static func screenSettings(_ data: Data, mod: BCDAspectRatioModEntry) throws -> Data {
        guard mod.id == "wukongtweak" else { return data }
        guard mod.numericAppID == 2358720, mod.iniFile == "b1/Binaries/Win64/WukongTweak.ini",
              mod.source.sha256 == "ec66494e9e7a4edf72bea0dca1cdd10db0c9e2847329627617c34a3eca6bd74d",
              data.count < 8192,
              fingerprint(data) == "f8bcace7d3e31cc30ac912bc27e9b6e77c32b790b39d8911c662163b7ca726ae",
              let text = String(data: data, encoding: .utf8) else {
            throw BCDAspectRatioFailure("画幅修复配置与已验证的版本不匹配，未安装。")
        }
        let changes = [
            "[Developer Console]": "Enabled = false",
            "[Adjust Sharpening]": "Strength = 3.66667",
            "[Chromatic Aberration]": "Enabled = true"
        ]
        var section = ""
        let lines = text.components(separatedBy: "\r\n").map { line -> String in
            if line.hasPrefix("[") { section = line }
            guard !line.hasPrefix(";"), line.contains("="), let setting = changes[section] else { return line }
            return setting
        }
        let configured = Data(lines.joined(separator: "\r\n").utf8)
        guard fingerprint(configured) == "7195cc997f1e34930605230d87600366f996ab016ab148c1a1848807ea456978" else {
            throw BCDAspectRatioFailure("无法验证画幅修复的默认设置，未安装。")
        }
        return configured
    }

    /// Only the existing, verified catalog installer may use a local archive.
    /// Copy to app-private staging before the usual digest and ZIP checks.
    static func stageArchive(_ source: URL, at destination: URL) throws {
        guard source.isFileURL, source.pathExtension.lowercased() == "zip" else {
            throw BCDAspectRatioFailure("请选择目录中指定版本的 ZIP 文件。")
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let count = values.fileSize, count > 0, UInt64(count) <= maxArchiveBytes else {
            throw BCDAspectRatioFailure("文件为空、不是普通文件或超过大小限制。")
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    /// Container paths can change after signing or installing the next build.
    /// Keep the existing key for external storage. Only migrate an exact old key.
    static func manifestFolder(root: URL, documents: URL, support: URL) -> URL {
        func directory(_ name: String) -> URL {
            support.appendingPathComponent(fingerprint(Data(name.utf8)), isDirectory: true)
        }
        let path = root.resolvingSymlinksInPath().standardizedFileURL.path
        let docs = documents.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let old = directory(path)
        guard path.hasPrefix(docs) else { return old }
        let stable = directory("Documents/" + path.dropFirst(docs.count))
        let fm = FileManager.default
        if !fm.fileExists(atPath: stable.path), fm.fileExists(atPath: old.path) {
            do { try fm.moveItem(at: old, to: stable) }
            catch { return old }
        }
        return stable
    }

    // A receipt opts in only at installation or explicit manual sync. Do not
    // infer consent from a legacy record or from an INI found in a game folder.
    private func managedINI(_ mod: BCDAspectRatioModEntry, _ record: BCDAspectRatioInstallRecord) -> String? {
        guard mod.supportsResolutionSync, !mod.isManual, !mod.isAuthorDownload,
              !mod.isOfflineOnly, !mod.isGraphicsProxy, mod.launcherReplacement == nil,
              mod.effectiveBackups.isEmpty, record.backups.isEmpty, record.launcherReplacement == nil,
              record.schemaVersion == 1, record.modID == mod.id,
              record.catalogCommit == BCDAspectRatioCatalog.pinnedCommit,
              let ini = mod.iniFile, record.iniFiles == [ini], record.installedFiles.contains(ini),
              record.appliedResolution != nil else { return nil }
        return ini
    }

    private func managedHash(_ mod: BCDAspectRatioModEntry, _ record: BCDAspectRatioInstallRecord) -> String? {
        guard let ini = managedINI(mod, record),
              let url = try? resolveInside(ini, requireFileIfExists: true), regularFileExists(url) else { return nil }
        return try? Self.sha256Hex(of: url, limit: UInt64(BCDAspectRatioINI.maxBytes))
    }

    private struct INIEdit {
        let path: String
        let original, updated: Data
    }

    // Preflight every copy, including any alternate game directory, before
    // writing even the first one. Zero changes is valid only for a full match.
    private func edits(_ mod: BCDAspectRatioModEntry, _ rec: BCDAspectRatioInstallRecord,
                       _ width: Int, _ height: Int) throws -> [INIEdit] {
        let allowed = Set(([mod] + (mod.mirrorDestinations ?? []).compactMap { mod.mirrored(to: $0) }).compactMap(\.iniFile))
        let files = Set(rec.iniFiles)
        guard mod.supportsResolutionSync, rec.modID == mod.id, rec.schemaVersion == 1,
              !files.isEmpty, files.count == rec.iniFiles.count, files.isSubset(of: allowed),
              files.isSubset(of: rec.installedFiles) else {
            throw BCDAspectRatioFailure("安装记录与画幅配置不匹配，未同步分辨率。")
        }
        return try rec.iniFiles.map { path in
            let url = try resolveInside(path, requireFileIfExists: true)
            guard regularFileExists(url), let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= BCDAspectRatioINI.maxBytes else {
                throw BCDAspectRatioFailure("画幅配置缺失或过大，未同步分辨率。")
            }
            let data = try Data(contentsOf: url)
            let next = try BCDAspectRatioINI.rewrite(data, width: width, height: height, rules: mod.effectiveIniRules)
            guard next.matched else {
                throw BCDAspectRatioFailure("分辨率字段缺失、重复或格式不符，已保留原配置。")
            }
            return INIEdit(path: path, original: data, updated: next.data)
        }
    }

    // Only the mod details page needs this check. A receipt from an older
    // build may claim success even when its INI was never recognized.
    func checkedStatus(_ mod: BCDAspectRatioModEntry) -> (presence: BCDAspectRatioPresence, follows: Bool) {
        let status = presence(for: mod)
        guard mod.supportsResolutionSync, case .installed(let applied?) = status else { return (status, false) }
        guard let rec = record(for: mod.id), let size = BCDAspectRatioINI.parseResolution(applied),
              let plan = try? edits(mod, rec, size.width, size.height),
              plan.allSatisfy({ $0.original == $0.updated }) else { return (.installed(appliedResolution: nil), false) }
        guard let hash = rec.iDeckManagedHash, managedINI(mod, rec) != nil else { return (status, false) }
        guard Self.fingerprint(plan[0].original) == hash else { return (.installed(appliedResolution: nil), false) }
        return (status, true)
    }

    private func syncINI(_ mod: BCDAspectRatioModEntry, _ record: BCDAspectRatioInstallRecord,
                         width: Int, height: Int, expected: String? = nil) throws -> BCDAspectRatioInstallRecord {
        let plan = try edits(mod, record, width, height)
        if let expected, Self.fingerprint(plan[0].original) != expected { return record }
        var written = [INIEdit]()
        do {
            for edit in plan {
                let url = try resolveInside(edit.path, requireFileIfExists: true)
                guard try Self.sha256Hex(of: url, limit: UInt64(BCDAspectRatioINI.maxBytes)) == Self.fingerprint(edit.original) else {
                    throw BCDAspectRatioFailure("画幅配置已被修改，已停止同步。")
                }
                if edit.original != edit.updated {
                    try edit.updated.write(to: url, options: .atomic)
                    written.append(edit)
                }
            }
            var updated = record
            updated.appliedResolution = "\(width)x\(height)"
            updated.iDeckManagedHash = managedINI(mod, updated) == nil ? nil : Self.fingerprint(plan[0].updated)
            try writeManifest(updated)
            return updated
        } catch {
            for edit in written.reversed() {
                guard let url = try? resolveInside(edit.path, requireFileIfExists: true),
                      (try? Self.sha256Hex(of: url, limit: UInt64(BCDAspectRatioINI.maxBytes))) == Self.fingerprint(edit.updated)
                else { continue }
                try? edit.original.write(to: url, options: .atomic)
            }
            throw error
        }
    }

    /// Called once before Wine receives this launch's effective monitor size.
    /// No network, installation, INI scans or timers during play.
    @discardableResult
    func followMonitor(_ mod: BCDAspectRatioModEntry, width: Int, height: Int) throws -> Bool {
        guard (320...4096).contains(width), (240...4096).contains(height),
              let rec = record(for: mod.id), let expected = rec.iDeckManagedHash,
              rec.appliedResolution != "\(width)x\(height)",
              case .installed = presence(for: mod),
              managedHash(mod, rec) == expected else { return false }
        return try syncINI(mod, rec, width: width, height: height, expected: expected) != rec
    }
}
