// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// Shared Wine font. Keep the old EA filename and ownership marker for
/// upgrades in place. GDI discovers a file in Fonts on its
/// own. DirectWrite builds its collection from the Windows NT Fonts values.
/// Run on the launch worker, after prefix preparation and before wineserver.
enum DeckLauncherFont {
    enum Outcome: String { case absent, registered, retained, removed, occupied }
    static let key = #"Software\Microsoft\Windows NT\CurrentVersion\Fonts"#
    static let name = "GLaDiOS Noto Sans CJK SC (TrueType)"
    static let filename = "GLaDiOS-NotoSansCJKsc-Regular.otf"
    private static let previous = ("iDeck EA Noto Sans CJK SC (TrueType)", "iDeck-EA-NotoSansCJKsc-Regular.otf")
    static let suffix = "/Madeira.app/fonts-ea/NotoSansCJKsc-Regular.otf"

    /// A previous link may be dangling after an app update. Never register
    /// a second copy or assume that the current user owns the old link.
    static func registration(prefix: URL) -> (name: String, filename: String) {
        let fonts = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let fm = FileManager.default
        func present(_ leaf: String) -> Bool {
            (try? fm.attributesOfItem(atPath: fonts.appendingPathComponent(leaf).path)) != nil
        }
        if !present(filename), present(previous.1) { return previous }
        return (name, filename)
    }

    /// The link to our own bundle is the ownership marker. A regular file,
    /// another link or a changed registry value belongs to the player.
    static func prepare(prefix: URL, resource: URL?) throws -> Outcome {
        let fm = FileManager.default
        let fonts = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let (name, filename) = registration(prefix: prefix)
        let link = fonts.appendingPathComponent(filename)
        let registry = prefix.appendingPathComponent("system.reg")
        let old = try? fm.destinationOfSymbolicLink(atPath: link.path)
        if old == nil && resource == nil { return .absent }
        if let old, !old.hasPrefix("/") || !old.hasSuffix(suffix) { return .occupied }
        for folder in [prefix, prefix.appendingPathComponent("drive_c"), fonts.deletingLastPathComponent(), fonts] {
            let attrs = try fm.attributesOfItem(atPath: folder.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { return .occupied }
        }
        let matches = try fm.contentsOfDirectory(atPath: fonts.path)
            .filter { $0.caseInsensitiveCompare(filename) == .orderedSame }
        guard matches == (old == nil ? [] : [filename]) else { return .occupied }
        let attrs = try fm.attributesOfItem(atPath: registry.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              attrs[.referenceCount] as? Int == 1, let size = attrs[.size] as? Int,
              size > 0, size <= BCDRegistryEdit.maxFileBytes else { return .occupied }
        let original = try Data(contentsOf: registry)
        guard let text = String(data: original, encoding: .utf8),
              text.hasPrefix("WINE REGISTRY Version 2\n") else { return .occupied }
        var file = DockReset.RegText(text)
        guard file.sections().filter({ $0.path == key.lowercased() }).count == 1 else { return .occupied }
        let raw = BCDRegValue.string(filename).regText
        let current = file.rawValue(key: key, name: name)
        guard current == nil || (current == raw && (old != nil || resource != nil)) else { return .occupied }
        func save() throws {
            guard try Data(contentsOf: registry) == original else { throw CocoaError(.fileWriteUnknown) }
            try Data(file.text.utf8).write(to: registry, options: .atomic)
        }

        if let resource {
            guard resource.isFileURL, resource.path.hasSuffix(suffix),
                  try fm.attributesOfItem(atPath: resource.path)[.type] as? FileAttributeType == .typeRegular
            else { return .occupied }
            if old != resource.path {
                // An in-place upgrade changes the application container.
                // Replace a stale link only if it still points at our own font.
                if let old {
                    guard try fm.destinationOfSymbolicLink(atPath: link.path) == old else { return .occupied }
                    let part = fonts.appendingPathComponent(".gladios-" + UUID().uuidString)
                    try fm.createSymbolicLink(atPath: part.path, withDestinationPath: resource.path)
                    defer { try? fm.removeItem(at: part) }
                    guard rename(part.path, link.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                } else {
                    try fm.createSymbolicLink(atPath: link.path, withDestinationPath: resource.path)
                }
            }
            if current == raw { return .retained }
            file.setValue(key: key, name: name, raw: raw, now: Date())
            do { try save() }
            catch {
                if old == nil, (try? fm.destinationOfSymbolicLink(atPath: link.path)) == resource.path {
                    try? fm.removeItem(at: link)
                }
                throw error
            }
            return .registered
        }
        if current == raw {
            file.removeValue(key: key, name: name)
            try save()
        }
        if let old, try fm.destinationOfSymbolicLink(atPath: link.path) == old {
            try fm.removeItem(at: link)
        }
        return .removed
    }
}
#endif
