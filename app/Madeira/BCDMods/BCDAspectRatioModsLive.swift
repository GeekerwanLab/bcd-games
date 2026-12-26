// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import CryptoKit
import Foundation

/// Engine-bound live backend for optional per-game aspect ratio mods.
/// Discovered dynamically via `NSClassFromString("BCDAspectRatioModsLive")` from `BCDAspectRatioSource`.
@objc(BCDAspectRatioModsLive)
@MainActor final class BCDAspectRatioModsLive: NSObject, BCDAspectRatioBackend {
    private static var cachedCatalog: BCDAspectRatioCatalog?
    private static var loadedCatalogOnce = false

    nonisolated override init() { super.init() }

    private static var support: URL {
        URL.applicationSupportDirectory.appendingPathComponent("BCD/AspectRatioMods", isDirectory: true)
    }

    private static func vault(for root: URL) -> URL {
        BCDAspectRatioInstaller.manifestFolder(root: root, documents: LibraryModel.documents, support: support)
    }

    private static func catalog() -> BCDAspectRatioCatalog? {
        if loadedCatalogOnce { return cachedCatalog }
        loadedCatalogOnce = true
        guard let url = Bundle.main.url(forResource: "aspect-ratio-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            LogStore.shared.log("[aspect-ratio] bundled aspect-ratio-catalog.json not found")
            return nil
        }
        do {
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == BCDAspectRatioCatalog.pinnedCatalogSHA256 else { return nil }
            let parsed = try BCDAspectRatioCatalog.parse(data)
            cachedCatalog = parsed
            return parsed
        } catch {
            LogStore.shared.log("[aspect-ratio] catalog parse failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Mirrors `BCDModsLive.root(_:)` so only verified local Steam installations on this device are eligible.
    private func verifiedSteamContext(_ game: BCDGame) -> (appID: Int, installed: DockGame, root: URL)? {
        guard game.store == .steam, game.state.isInstalled, game.place == .device,
              case .steam(let appID)? = BCDLiveID.parse(game.id) else { return nil }
        return Self.verifiedSteamInstall(appID)
    }

    private static func verifiedSteamInstall(_ appID: Int) -> (appID: Int, installed: DockGame, root: URL)? {
        guard let installed = SteamGamesModel.shared.games.first(where: { $0.id == appID && $0.installed }),
              installed.library == SteamInstallPaths.libraryRelative,
              (try? BCDModPackages.components(installed.installDir).count) == 1 else { return nil }
        let spelling = BCDModPackages.normalized(installed.installDir)
        let duplicates = SteamGamesModel.shared.games.contains { other in
            other.id != appID && other.installed && other.library == installed.library && BCDModPackages.normalized(other.installDir) == spelling
        }
        guard !duplicates else { return nil }
        let drive = LibraryModel.drive
        let documents = LibraryModel.documents.resolvingSymlinksInPath().standardizedFileURL.path
        guard drive.standardizedFileURL.path.hasPrefix(documents + "/"),
              let folder = try? ExternalStoragePath.native(installed.library + "/common/" + installed.installDir, root: drive) else {
            return nil
        }
        return (appID, installed, folder)
    }

    private func requireIdle() throws {
        let library = LibraryModel.shared
        guard library.current == nil, !library.launching, GameMover.shared.moving == nil,
              wine_process_is_running() == 0, wineserver_is_running() == 0,
              !SteamOwnedLibrary.shared.hasLocalModConflict else {
            throw BCDAspectRatioFailure("请关闭游戏和 Windows 版 Steam，等待 Steam 下载及文件操作结束。")
        }
    }

    private func libraryEntry(for installed: DockGame, title: String) -> LibraryEntry {
        LibraryModel.shared.steamEntry(installed, title: title)
    }

    private func targetResolution(for entry: LibraryEntry) -> (text: String, width: Int, height: Int)? {
        let session = BCDLocalFXLive.session(entry.matchingPanel())
        if let parsed = BCDAspectRatioINI.parseResolution(session.resolution) {
            return ("\(parsed.width)x\(parsed.height)", parsed.width, parsed.height)
        }
        let d = ResolutionChoices.defaultSize()
        return ("\(d.w)x\(d.h)", d.w, d.h)
    }

    private func makeDisplayInfo(
        mod: BCDAspectRatioModEntry,
        catalog: BCDAspectRatioCatalog,
        installer: BCDAspectRatioInstaller,
        entry: LibraryEntry
    ) -> BCDAspectRatioDisplayInfo {
        let target = targetResolution(for: entry)?.text
        let status = installer.checkedStatus(mod)
        return BCDAspectRatioDisplayInfo(
            modID: mod.id,
            name: mod.name,
            credits: catalog.credits(for: mod),
            displayTags: mod.displayTags ?? [],
            dllOverrides: mod.requiredNativeFirstDLLs,
            graphicsProxyDLLs: mod.graphicsProxyDLLs,
            isOfflineOnly: mod.isOfflineOnly,
            hasLauncherReplacement: mod.launcherReplacement != nil,
            replacesOriginalFiles: !mod.effectiveBackups.isEmpty,
            isManual: mod.isManual,
            isAuthorDownload: mod.isAuthorDownload,
            externalPageURL: BCDAspectRatioCatalog.repositoryPageURL(for: mod),
            supportsResolutionSync: mod.supportsResolutionSync,
            targetResolution: target,
            presence: status.presence,
            archiveName: archiveName(mod),
            followsMonitor: status.follows
        )
    }

    // MARK: - BCDAspectRatioBackend

    func info(for game: BCDGame) -> BCDAspectRatioDisplayInfo? {
        guard let ctx = verifiedSteamContext(game),
              let catalog = Self.catalog(),
              let mod = catalog.mod(forSteamAppID: ctx.appID) else { return nil }
        let installer = BCDAspectRatioInstaller(root: ctx.root, vault: Self.vault(for: ctx.root))
        let entry = libraryEntry(for: ctx.installed, title: game.title)
        return makeDisplayInfo(mod: mod, catalog: catalog, installer: installer, entry: entry)
    }

    func install(for game: BCDGame) async throws -> BCDAspectRatioDisplayInfo {
        try await install(for: game, archive: nil)
    }

    func install(for game: BCDGame, archive: URL?) async throws -> BCDAspectRatioDisplayInfo {
        try requireIdle()
        guard let ctx = verifiedSteamContext(game),
              let catalog = Self.catalog(),
              let mod = catalog.mod(forSteamAppID: ctx.appID) else {
            throw BCDAspectRatioFailure("这款已安装的 Steam 游戏暂无可用的宽高比模组。")
        }
        guard !mod.isManual, !mod.isAuthorDownload else {
            throw BCDAspectRatioFailure("请从作者的页面手动下载此模组。")
        }

        let entry = libraryEntry(for: ctx.installed, title: game.title)
        let profile = GameProfile(windowsPath: entry.windowsPath)
        let currentOverrides = profile.get(BCDDllComponents.overridesKey)
        // Check WINEDLLOVERRIDES conflicts before downloading anything.
        let plannedOverrides = try BCDAspectRatioOverrides.apply(dlls: mod.requiredNativeFirstDLLs, to: currentOverrides)
        let targetRes = targetResolution(for: entry)
        let resTuple = targetRes.map { ($0.width, $0.height) }

        let installer = BCDAspectRatioInstaller(root: ctx.root, vault: Self.vault(for: ctx.root))
        let downloadsRoot = Self.support.appendingPathComponent("Downloads/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: downloadsRoot) }

        if archive != nil, archiveName(mod) == nil {
            throw BCDAspectRatioFailure("此画幅修复不支持 ZIP 导入。")
        }
        switch mod.source.kind {
        case "archive":
            guard let repoPath = mod.source.path, let url = BCDAspectRatioCatalog.pinnedRawURL(for: repoPath) else {
                throw BCDAspectRatioFailure("「\(mod.id)」的目录压缩包地址无效。")
            }
            let localArchive = downloadsRoot.appendingPathComponent("mod.zip")
            if let archive {
                try await Task.detached(priority: .userInitiated) {
                    try BCDAspectRatioInstaller.stageArchive(archive, at: localArchive)
                }.value
            } else {
                LogStore.shared.log("[aspect-ratio] downloading \(mod.id) from pinned commit \(BCDAspectRatioCatalog.pinnedCommit.prefix(8))")
                try await Self.downloadFile(from: url, to: localArchive, maxBytes: BCDAspectRatioInstaller.maxArchiveBytes)
            }
            // Re-check idle right before modifying disk after async download.
            try requireIdle()
            _ = try await Task.detached(priority: .userInitiated) {
                try installer.installFromArchive(
                    mod: mod,
                    archiveURL: localArchive,
                    resolution: resTuple,
                    addedDllOverrides: plannedOverrides.added
                )
            }.value

        case "directory":
            let fileMap = try mod.sourceFileMap()
            var localFiles: [String: URL] = [:]
            LogStore.shared.log("[aspect-ratio] downloading \(fileMap.count) files for \(mod.id)")
            for (idx, rel) in mod.files.enumerated() {
                guard let repoPath = fileMap[rel], let url = BCDAspectRatioCatalog.pinnedRawURL(for: repoPath) else {
                    throw BCDAspectRatioFailure("「\(rel)」的目录文件地址无效。")
                }
                let dest = downloadsRoot.appendingPathComponent("file-\(idx)")
                try await Self.downloadFile(from: url, to: dest, maxBytes: BCDAspectRatioInstaller.maxFileBytes)
                localFiles[rel] = dest
            }
            try requireIdle()
            _ = try await Task.detached(priority: .userInitiated) {
                try installer.installFromDirectoryFiles(
                    mod: mod,
                    downloadedFiles: localFiles,
                    resolution: resTuple,
                    addedDllOverrides: plannedOverrides.added
                )
            }.value

        default:
            throw BCDAspectRatioFailure("不支持模组来源类型「\(mod.source.kind)」。")
        }

        // Apply only the newly added WINEDLLOVERRIDES entries after files are cleanly in place.
        if !plannedOverrides.added.isEmpty {
            let latestProfile = GameProfile(windowsPath: entry.windowsPath)
            let updated = try BCDAspectRatioOverrides.apply(dlls: plannedOverrides.added, to: latestProfile.get(BCDDllComponents.overridesKey))
            latestProfile.set(BCDDllComponents.overridesKey, updated.line.isEmpty ? nil : updated.line)
            if !LibraryModel.shared.entries.contains(where: { $0.id == entry.id }) {
                LibraryModel.shared.save(entry)
            }
        }

        LogStore.shared.log("[aspect-ratio] installed \(mod.id) (res=\(targetRes?.text ?? "none"), addedDLLs=\(plannedOverrides.added.joined(separator: ",")))")
        return makeDisplayInfo(mod: mod, catalog: catalog, installer: installer, entry: entry)
    }

    func syncResolution(for game: BCDGame) throws -> BCDAspectRatioDisplayInfo {
        try requireIdle()
        guard let ctx = verifiedSteamContext(game),
              let catalog = Self.catalog(),
              let mod = catalog.mod(forSteamAppID: ctx.appID) else {
            throw BCDAspectRatioFailure("这款游戏没有可用的宽高比模组。")
        }
        let entry = libraryEntry(for: ctx.installed, title: game.title)
        guard let target = targetResolution(for: entry) else {
            throw BCDAspectRatioFailure("无法读取这款游戏的显示分辨率。")
        }
        let installer = BCDAspectRatioInstaller(root: ctx.root, vault: Self.vault(for: ctx.root))
        _ = try installer.syncResolution(mod: mod, width: target.width, height: target.height)
        LogStore.shared.log("[aspect-ratio] synced \(mod.id) INI to \(target.text)")
        return makeDisplayInfo(mod: mod, catalog: catalog, installer: installer, entry: entry)
    }

    func remove(for game: BCDGame) throws -> BCDAspectRatioDisplayInfo {
        try requireIdle()
        guard let ctx = verifiedSteamContext(game),
              let catalog = Self.catalog(),
              let mod = catalog.mod(forSteamAppID: ctx.appID) else {
            throw BCDAspectRatioFailure("这款游戏没有可用的宽高比模组。")
        }
        let entry = libraryEntry(for: ctx.installed, title: game.title)
        let installer = BCDAspectRatioInstaller(root: ctx.root, vault: Self.vault(for: ctx.root))
        let added = try installer.remove(mod: mod)
        if !added.isEmpty {
            let profile = GameProfile(windowsPath: entry.windowsPath)
            let reverted = BCDAspectRatioOverrides.revert(added: added, from: profile.get(BCDDllComponents.overridesKey))
            profile.set(BCDDllComponents.overridesKey, reverted.isEmpty ? nil : reverted)
        }
        LogStore.shared.log("[aspect-ratio] removed \(mod.id) (revertedDLLs=\(added.joined(separator: ",")))")
        return makeDisplayInfo(mod: mod, catalog: catalog, installer: installer, entry: entry)
    }

    /// Mirrors `BCDModsLive.enabledModsPreventMove(_:)` so moving a game folder never strands a mod manifest.
    static func installedModsPreventMove(_ root: URL) throws {
        let installer = BCDAspectRatioInstaller(root: root, vault: vault(for: root))
        if installer.hasAnyInstalledMod() {
            throw BCDModFailure("请先移除宽高比模组，再移动游戏。")
        }
    }

    // MARK: - Bounded HTTPS Download

    private static func downloadFile(from url: URL, to destination: URL, maxBytes: UInt64) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("GLaDiOS", forHTTPHeaderField: "User-Agent")

        let (tempURL, response): (URL, URLResponse)
        do {
            (tempURL, response) = try await session.download(for: request)
        } catch {
            throw BCDAspectRatioFailure("下载失败。\(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw BCDAspectRatioFailure("模组服务器返回 HTTP \(code)。")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard size > 0, size <= maxBytes else {
            throw BCDAspectRatioFailure("下载的模组文件为空或超过大小限制。")
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }
}

// SPDX-License-Identifier: GPL-3.0-only
// Appended to the engine-bound BCDAspectRatioModsLive.swift.
extension BCDAspectRatioModsLive {
    func hasAspectFix(for game: BCDGame) -> Bool {
        guard game.store == .steam, game.state.isInstalled, game.place == .device,
              case .steam(let id)? = BCDLiveID.parse(game.id),
              Self.catalog()?.mod(forSteamAppID: id) != nil else { return false }
        return SteamGamesModel.shared.games.contains {
            $0.id == id && $0.installed && $0.library == SteamInstallPaths.libraryRelative
        }
    }

    static func followMonitor(_ entry: LibraryEntry) {
        guard let appID = entry.steamAppID, entry.desktop != true,
              FileManager.default.fileExists(atPath: support.path),
              let ctx = verifiedSteamInstall(appID),
              let resolution = BCDAspectRatioINI.parseResolution(entry.resolution) else { return }
        let installer = BCDAspectRatioInstaller(root: ctx.root, vault: vault(for: ctx.root))
        guard installer.hasAnyInstalledMod(), let mod = catalog()?.mod(forSteamAppID: appID),
              mod.supportsResolutionSync, LibraryModel.shared.current == nil,
              GameMover.shared.moving == nil, wine_process_is_running() == 0,
              wineserver_is_running() == 0, !SteamOwnedLibrary.shared.hasLocalModConflict else { return }
        do {
            if try installer.followMonitor(mod, width: resolution.width, height: resolution.height) {
                LogStore.shared.log("[aspect-ratio] synced \(mod.id) to \(resolution.width)x\(resolution.height)")
            }
        } catch {
            // A supplemental mod is optional. A missing or edited file should
            // not prevent the player from starting their original game.
            LogStore.shared.log("[aspect-ratio] skipped automatic sync for \(mod.id)")
        }
    }

    // A developer can put the *unmodified* archive in GLaDiOS's Files folder.
    // Merely copying a file here never installs it. The user chooses local
    // installation, and both routes validate the archive against the catalog.
    private func archiveName(_ mod: BCDAspectRatioModEntry) -> String? {
        guard mod.source.kind == "archive", !mod.isManual, !mod.isAuthorDownload,
              let source = mod.source.path, let digest = mod.source.sha256, digest.count == 64,
              let remote = BCDAspectRatioCatalog.pinnedRawURL(for: source),
              remote.pathExtension.lowercased() == "zip" else { return nil }
        return remote.lastPathComponent
    }
}
