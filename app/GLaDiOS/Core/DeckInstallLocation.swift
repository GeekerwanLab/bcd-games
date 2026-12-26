// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Resolve a library entry, never a user-entered host path. Only the mount
/// point itself may be an external bookmark. Its descendants must be real
/// directories on that volume.
struct DeckInstallLocation: Sendable {
    let path: DeckFilePath
    let mount: String?
    let relative: DeckFilePath

    init(entry: String, steam: Bool) throws {
        let program = try DeckFilePath(entry)
        var components = program.parts
        let external = DeckFilePath.fold(components[0]) == "external"
        let count = external ? 2 : 0
        guard components.count > count else { throw DeckFileError.path }
        mount = external ? components.prefix(2).joined(separator: "/") : nil
        if !steam {
            components.removeLast()
            // Only step over conventional game binary subdirectories, never a
            // shared library, publisher or system directory.
            while components.count > count + 1,
                  let name = components.last?.lowercased(),
                  ["bin","binaries","win32","win64","x64","x86","bin32","bin64"].contains(name),
                  Self.allowed(components.dropFirst(count).dropLast()) {
                components.removeLast()
            }
        }
        let subpath = components.dropFirst(count)
        guard Self.allowed(subpath) else { throw DeckFileError.path }
        if steam {
            guard subpath.count >= 3, subpath.dropLast().last?.lowercased() == "common",
                  subpath.dropLast(2).last?.lowercased() == "steamapps" else { throw DeckFileError.path }
        }
        path = try DeckFilePath(components.joined(separator: "/"))
        relative = try DeckFilePath(subpath.joined(separator: "/"))
    }

    private static func allowed(_ components: ArraySlice<String>) -> Bool {
        let parts = components.map(DeckFilePath.fold)
        guard let first = parts.first, let last = parts.last,
              !["windows","users","documents and settings","programdata","external",
                "bcd","bcd-games","bcd-launchers","$recycle.bin","system volume information"].contains(first),
              !["steam","steamapps","common","games","program files","program files (x86)",
                "steam library","steamlibrary","epic games","ea games","gog games","itch","battle.net",
                "madeira downloads","madeira-games","userdata","common files"].contains(last) else { return false }
        if let index = parts.firstIndex(of: "steamapps") {
            return parts.count >= index + 3 && parts[index+1] == "common"
        }
        if parts.contains("steam") { return false }
        if ["program files","program files (x86)"].contains(first),
           ["common files","windows nt","internet explorer","windows media player",
            "windows mail","windows defender"].contains(parts[1]) { return false }
        return true
    }

    func open(drive: URL, other: [DeckInstallLocation],
              external: (String) throws -> URL) throws -> DeckFileRoot {
        var excluded: [DeckFilePath] = []
        for game in other where path.contains(game.path) && game.path.key != path.key {
            let remainder = game.path.parts.dropFirst(path.parts.count).joined(separator: "/")
            excluded.append(try DeckFilePath(remainder))
        }
        return try DeckFileRoot(base: mount.map(external) ?? drive, relative: relative,
                                windows: "C:\\" + path.parts.joined(separator: "\\"), excluded: excluded)
    }
}
