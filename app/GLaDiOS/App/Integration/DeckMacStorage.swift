// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// The per-game choice applies only to a *new* local installation. Pause,
/// repair and subsequent launches are governed by the journal and the ACF.
enum DeckMacStorage {
    private static let setting = "iDeck.Steam.onDemand.\(DeckMacPacks.build.appID)"
    static func preferOnDemand(_ value: Bool, defaults: UserDefaults = .standard) {
        if value { defaults.set(true, forKey: setting) } else { defaults.removeObject(forKey: setting) }
    }

    static func offered(_ game: SteamOwnedGame) -> Bool {
        let build = DeckMacPacks.build
        return game.id == Int(build.appID) && game.buildID == Int(build.buildID) && game.deckPort == build
    }

    static var invalid: SteamFileError {
        .invalid("按需安装与当前游戏版本或资源清单不匹配。请恢复已适配的公开版，或重新完整安装。")
    }

    /// Only consider the normal installer's Steam directory selection.
    /// The existing regional fallback can serve encrypted, digest-checked
    /// chunks on exact ATS exceptions. Never send an authorization query
    /// over HTTP. Manifests and the account exchange always use secure links.
    static func chunkHosts(_ selected: [String], auth: [String: String], regional: Set<String>) -> [String] {
        selected.filter { address in
            guard let url = URLComponents(string: address), let host = url.host, !host.isEmpty,
                  let scheme = url.scheme, address == "\(scheme)://\(host)" else { return false }
            if scheme == "https" { return true }
            return scheme == "http" && regional.contains(host) && auth[address] == ""
        }
    }

    /// An unexpected redirect is a failed attempt. Let Steam's own server
    /// selection try the next host with its own authorization.
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        static let shared = NoRedirect()
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func partial(_ journal: URL) throws -> Bool? {
        let marker = journal.appendingPathComponent(DeckMacInstall.marker)
        var file = stat()
        if lstat(marker.path, &file) != 0 {
            guard errno == ENOENT else { throw invalid }
            return nil
        }
        guard file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1, file.st_size <= 32 else { throw invalid }
        let data = try Data(contentsOf: marker)
        if data.isEmpty { return false }
        guard data == Data(DeckMacPacks.marker.utf8) else { throw invalid }
        return true
    }

    static func existing(_ record: SteamValue) throws -> Bool {
        guard let field = record[DeckMacPacks.field] else { return false }
        guard field.string == DeckMacPacks.marker else { throw invalid }
        return true
    }

    /// The ACF records the initial installation. Include cached resources
    /// on later scans without recursively walking the game or counting holes.
    static func allocated(_ record: SteamValue, apps: URL) -> Int64? {
        guard (try? existing(record)) == true,
              let folder = record["installdir"]?.string, !folder.isEmpty,
              ![".", ".."].contains(folder), !folder.contains("/"), !folder.contains("\\"),
              DeckMacInstall.installedBuild(record, folder: folder, supported: [DeckMacPacks.build]) != nil,
              let depots = record["InstalledDepots"]?.fields, depots.count <= 128 else { return nil }
        var total: Int64 = 0
        for depot in depots.values {
            guard let size = depot["size"]?.string.flatMap(Int64.init), size >= 0,
                  size <= Int64.max - total else { return nil }
            total += size
        }
        guard total >= Int64(DeckMacPacks.bytes) else { return nil }
        let root = apps.resolvingSymlinksInPath().appendingPathComponent("common/" + folder)
        for (name, size) in DeckMacPacks.files {
            let path = root.appendingPathComponent(name)
            var s = stat()
            guard DeckMacBundle.isRegularFile(path, under: root),
                  lstat(path.path, &s) == 0, s.st_size == Int64(size), s.st_blocks >= 0 else { return nil }
            total -= max(0, s.st_size - min(s.st_blocks, s.st_size) * 512)
        }
        return total
    }

    @MainActor static func choice(in apps: URL, defaults: UserDefaults = .standard) throws -> Bool {
        let id = DeckMacPacks.build.appID
        let pending = try partial(apps.appendingPathComponent("downloading/\(id)"))
        if let record = SteamInstallFiles.record(appID: Int(id), steamApps: apps) {
            let value = try existing(record)
            guard pending == nil || pending == value else { throw invalid }
            return value
        }
        return pending ?? defaults.bool(forKey: setting)
    }

    /// No archive may be supplied by a later DLC, a link, a differently
    /// sized file or a partial set of chunks. Validate *before* sizing.
    static func validate(_ manifests: [DepotManifest]) throws -> [String: DeckMacChunkIndex] {
        let build = DeckMacPacks.build
        var indices = [String: DeckMacChunkIndex]()
        for manifest in manifests {
            for file in manifest.files {
                guard let expected = DeckMacPacks.files[file.filename] else { continue }
                guard manifest.depotID == build.depotID, manifest.manifestGID == build.manifestID,
                      file.size == expected, !file.isDirectory, file.linkTarget == nil,
                      file.flags & (0x200 | 0x20 | DepotManifest.customExecutableFlag) == 0,
                      file.chunks.allSatisfy({ $0.sha.count == 20 && $0.compressedSize > 0 }),
                      let index = DeckMacChunkIndex(size: file.size,
                                                    spans: file.chunks.map { ($0.offset, $0.uncompressedSize) }),
                      indices.updateValue(index, forKey: file.filename) == nil else { throw invalid }
            }
        }
        guard indices.count == DeckMacPacks.files.count else { throw invalid }
        return indices
    }
}
#endif
