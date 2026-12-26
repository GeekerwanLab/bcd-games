// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import Darwin

/// Called on the launch worker after game, store and installer overrides are
/// merged, before Wine starts. No game configuration file is edited here.
enum DeckWindowsSession {
    /// Keep the executable selected by Steam, including alternative launch
    /// options. A first Dock launch may not have a saved library profile.
    struct DockTarget: Sendable {
        let folder: String
        let executable: String?
        let arguments: String

        init(_ game: DockGame, selected: SteamLaunchOption?) {
            folder = game.library + "/common/" + game.installDir
            executable = selected?.executable
            arguments = selected?.arguments ?? ""
        }
    }

    private static func resolve(_ entry: LibraryEntry?, dock: DockTarget?) throws -> DeckWindowsProgram? {
        if let dock {
            let location = try DeckInstallLocation(entry: dock.folder, steam: true)
            let root = try location.open(drive: LibraryModel.drive, other: []) { try ExternalDrives.nativeURL($0) }
            let target: DeckFilePath?
            if let name = dock.executable {
                guard let relative = SteamDirectStart.relativePath(name),
                      let actual = SteamDirectStart.onDisk(relative, in: root.url, directory: false) else { return nil }
                target = try DeckFilePath(actual)
            } else {
                guard entry?.steamLaunchOption == nil else { return nil }
                target = nil
            }
            return try DeckWindowsProgram.resolve(root: root, target: target,
                                                  arguments: dock.arguments + " " + (entry?.arguments ?? ""))
        }
        guard let entry else { return nil }
        return try program(entry)
    }

    private static func program(_ entry: LibraryEntry) throws -> DeckWindowsProgram? {
        guard entry.desktop != true else { return nil }
        let steam = entry.steamAppID != nil
        let location = try DeckInstallLocation(entry: entry.relativePath, steam: steam)
        let root = try location.open(drive: LibraryModel.drive, other: []) { try ExternalDrives.nativeURL($0) }
        let target: DeckFilePath?
        if steam {
            // Dock may be starting an alternative launch option.
            guard entry.steamLaunchOption == nil || entry.startsSteamGameDirectly else { return nil }
            if let name = entry.steamProgram, !name.isEmpty {
                guard let relative = SteamDirectStart.relativePath(name) else { return nil }
                target = try DeckFilePath(relative)
            } else {
                target = nil
            }
        } else {
            let file = try DeckFilePath(entry.relativePath)
            guard location.path.contains(file) else { return nil }
            target = try DeckFilePath(file.parts.dropFirst(location.path.parts.count).joined(separator: "/"))
        }
        let args = steam ? [entry.steamProgramArguments ?? "", entry.arguments].joined(separator: " ") : entry.arguments
        return try DeckWindowsProgram.resolve(root: root, target: target, arguments: args)
    }

    static func apply(_ entry: LibraryEntry?, tool: DeckWindowsProgram?, dock: DockTarget?, installing: Bool) {
        typealias Policy = DeckWindowsPolicy
        var settings = MadeiraConfig.all()
        // Use the final merged profile. A user value suppresses automatic
        // selection even when the value specifically asks for "off".
        if let path = getenv("MADEIRA_CFG_GAME"), let url = String(validatingCString: path), !url.isEmpty {
            settings.merge(GameProfile.values(ofFile: URL(fileURLWithPath: url))) { _, game in game }
        }
        var low: UInt64 = 0, high: UInt64 = 0
        let mapGiB = jit_task_map_range(&low, &high) ? Int(high >> 30) : 0
        let target = tool ?? (installing ? nil : try? resolve(entry, dock: dock))
        let evidence = try? target?.evidence { BCDGraphicsScan.inspect($0)?.imports ?? [] }
        let env = Policy.defaults(for: evidence ?? .init(), arguments: target?.arguments ?? "",
                                  settings: settings, mapGiB: mapGiB)
        // Existing process environment (including the desktop and Steam
        // launcher's GDI choice) wins. The host runs one Wine session.
        for (name, value) in env where getenv(name) == nil {
            if name == Policy.gc && getenv("COMPlus_GCRegionRange") != nil { continue }
            if setenv(name, value, 0) == 0 {
                LogStore.shared.log("[windows-compat] " + name + "=" + value)
            }
        }
    }
}
#endif
