// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// Valve's Windows installer writes the game directory in specific registry
/// views. A Steam-to-EA start can reach EA with the files present but without
/// these entries. Use only the two games' own path declarations, before Wine.
enum DeckEAInstallPath {
    private struct Product {
        let path: String
        let executable: String
        let bothViews: Bool

        init?(_ app: Int) {
            switch app {
            case 1262560:
                path = #"EA Games\Need for Speed(TM) Most Wanted"#
                executable = "NFS13.exe"
                bothViews = false
            case 1282690:
                path = #"Crytek\Crysis 3"#
                executable = #"Bin32\Crysis3.exe"#
                bothViews = true
            default: return nil
            }
        }

        func key(_ raw: String) -> (SteamInstallRun.Hive, String)? {
            let suffix = #"\Software\"# + path
            if raw.caseInsensitiveCompare("HKEY_LOCAL_MACHINE_WOW64_32" + suffix) == .orderedSame {
                return (.machine, #"Software\Wow6432Node\"# + path)
            }
            if bothViews, raw.caseInsensitiveCompare("HKEY_LOCAL_MACHINE_WOW64_64" + suffix) == .orderedSame {
                return (.machine, #"Software\"# + path)
            }
            return nil
        }
    }

    // Respect an explicit opt-out, including a line in the active game file.
    static func permitted(active: String?, global: String?, inherited: String?) -> Bool {
        guard let setting = active ?? global ?? inherited else { return true }
        return setting.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    static func prepare(_ game: DockGame, drive: URL, prefix: URL) throws -> Int {
        let name = "MADEIRA_DOCK_SCRIPT_REGISTRY"
        let source = getenv("MADEIRA_CFG_GAME").map { String(cString: $0) } ?? ""
        let active = source.isEmpty ? "" : try String(contentsOfFile: source, encoding: .utf8)
        guard permitted(active: MadeiraConfig.parse(active)["env." + name], global: MadeiraConfig.get("env." + name),
                        inherited: getenv(name).map { String(cString: $0) }) else { return 0 }

        return try register(game, drive: drive, prefix: prefix)
    }

    static func register(_ game: DockGame, drive: URL, prefix: URL) throws -> Int {
        guard game.installed, let product = Product(game.id) else { return 0 }
        let folder = game.windowsInstallPath
        guard !game.installDir.contains("/"), !game.installDir.contains("\\"),
              let exe = DockInstallers.resolve(folder + "\\" + product.executable, drive: drive),
              let script = DockInstallers.resolve(folder + #"\installScript.vdf"#, drive: drive),
              regular(exe), regular(script, limit: SteamInstallScripts.maxScriptBytes) else { return 0 }

        // Keep the literal token until after parsing. An arbitrary path,
        // another value under the same key, or any other registry key is ignored.
        let token = "%INSTALLDIR%"
        let parsed = SteamInstallRegistry.parse(script: try Data(contentsOf: script), installDir: token,
                                                language: "english", resolveHive: product.key)
        let paths = parsed.values.compactMap { value -> SteamInstallRegistryValue? in
            guard value.name.lowercased() == "install dir", case .string(let text) = value.payload,
                  text == token || text == token + "\\" else { return nil }
            var entry = value
            entry.payload = .string(folder + text.dropFirst(token.count))
            return entry
        }
        let registry = prefix.appendingPathComponent("system.reg")
        guard !paths.isEmpty, regular(registry, limit: 64 << 20) else { return 0 }
        let sourceText = try String(contentsOf: registry, encoding: .utf8)
        guard sourceText.hasPrefix("WINE REGISTRY Version 2\n") else { return 0 }
        let changes = SteamInstallRegistry.addMissing(paths, in: sourceText, now: Int(Date().timeIntervalSince1970),
                                                     exactViews: true)
        guard !changes.written.isEmpty else { return 0 }
        let backup = registry.appendingPathExtension("bcd-bak")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.copyItem(at: registry, to: backup)
        }
        try Data(changes.text.utf8).write(to: registry, options: .atomic)
        return changes.written.count
    }

    private static func regular(_ url: URL, limit: Int = .max) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              a[.type] as? FileAttributeType == .typeRegular, a[.referenceCount] as? Int == 1,
              let size = a[.size] as? Int else { return false }
        return size > 0 && size <= limit
    }
}
#endif
