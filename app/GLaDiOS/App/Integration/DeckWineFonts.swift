// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import CoreText
import CryptoKit
import Darwin

/// Repair only the font tables while Wine is stopped. The 1023 template has
/// separate 32-bit and 64-bit Fonts keys. Its 32-bit FontLink key is a link
/// to the 64-bit one, which must be left intact.
enum DeckWineFonts {
    static let fonts = DeckLauncherFont.key
    static let wow = #"Software\Wow6432Node\Microsoft\Windows NT\CurrentVersion\Fonts"#
    static let legacy = #"Software\Microsoft\Windows\CurrentVersion\Fonts"#
    static let links = #"Software\Microsoft\Windows NT\CurrentVersion\FontLink\SystemLink"#
    static let aliases = #"Software\Microsoft\Windows NT\CurrentVersion\FontSubstitutes"#
    static let uniscribe = #"Software\Wine\Uniscribe\Fallback"#
    // MS_MAKE_TAG('h','a','n','i') as formatted by Wine's find_fallback_font.
    static let hanTag = "696e6168"
    static let family = "Noto Sans CJK SC"
    static let sample = "中文菜单文件夹补丁安装导入确定取消游戏设置退出日本語"
    static let maxFile = 64 << 20
    static let damaged = DeckFileError.message("无法安全更新 Windows 字体。请检查注册表和字体文件是否完整、可写。")
    static let invalid = DeckFileError.message("请选择有效的 TTF、OTF 或 TTC 字体，大小不超过 64 MiB。")

    struct Face {
        let name: String
        let chinese: Bool
    }

    static func inspect(_ data: Data) throws -> Face {
        guard data.count > 12, data.count <= maxFile,
              [Data([0,1,0,0]),Data("OTTO".utf8),Data("ttcf".utf8),Data("true".utf8)].contains(data.prefix(4)),
              let fonts = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
              !fonts.isEmpty, fonts.count <= 64 else { throw invalid }
        let units = Array(sample.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        var first: Face?
        for descriptor in fonts {
            let font = CTFontCreateWithFontDescriptor(descriptor, 16, nil)
            let name = CTFontCopyFamilyName(font) as String
            guard !name.isEmpty, name.utf16.count < 256,
                  !name.unicodeScalars.contains(where: { $0.value < 32 }) else { throw invalid }
            let covers = CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
            let face = Face(name: name, chinese: covers && !glyphs.contains(0))
            if face.chinese { return face }
            if first == nil { first = face }
        }
        guard let first else { throw invalid }
        return first
    }

    private static func data(_ url: URL, limit: Int) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DeckFileError.system }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let info = try DeckFileStamp.read(fd)
        guard !info.directory, info.size > 0, info.size <= limit,
              let bytes = try file.read(upToCount: limit + 1), bytes.count == info.size,
              try DeckFileStamp.read(fd) == info else { throw invalid }
        return bytes
    }

    private static func folder(_ prefix: URL) throws -> URL {
        var url = prefix
        for part in ["", "drive_c", "windows", "Fonts"] {
            if !part.isEmpty { url.appendPathComponent(part, isDirectory: true) }
            guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
                else { throw damaged }
        }
        return url
    }

    /// Edit small sections in isolation instead of repeatedly parsing the full
    /// hive for each fallback name. Unknown value encodings are left untouched.
    static func edit(_ hive: inout DockReset.RegText, key: String,
                     action: (inout DockReset.RegText) throws -> Void) throws {
        let matches = hive.sections().filter { $0.path == key.lowercased() }
        guard matches.count <= 1 else { throw damaged }
        if let range = matches.first?.range {
            guard !hive.lines[range].contains("#link") else { return }
            var section = DockReset.RegText("")
            section.lines = Array(hive.lines[range])
            try action(&section)
            hive.lines.replaceSubrange(range, with: section.lines)
        } else {
            var section = DockReset.RegText("")
            try action(&section)
            if !section.text.isEmpty { hive.lines += section.lines }
        }
    }

    static func link(_ raw: String?, filename: String) -> String? {
        let opening = "str(7):\""
        let suffix = filename + "\\0\""
        guard let raw else { return opening + suffix }
        guard raw.hasPrefix(opening), raw.utf8.count < 1760,
              !raw.localizedCaseInsensitiveContains(filename) else { return nil }
        if raw == opening + "\"" || raw == opening + "\\0\"" { return opening + suffix }
        guard raw.hasSuffix("\\0\"") || raw.hasSuffix("\\x0000\"") else { return nil }
        return String(raw.dropLast()) + suffix
    }

    private static func merge(prefix: URL, filename: String, label: String, builtIn: Bool) throws {
        let url = prefix.appendingPathComponent("system.reg")
        let original = try data(url, limit: BCDRegistryEdit.maxFileBytes)
        guard let text = String(data: original, encoding: .utf8), text.hasPrefix("WINE REGISTRY Version 2\n")
            else { throw damaged }
        let now = Date()
        var hive = DockReset.RegText(text)
        guard hive.sectionRange(of: fonts) != nil else { throw damaged }
        for key in [fonts, wow, legacy] {
            try edit(&hive, key: key) { section in
                let value = BCDRegValue.string(filename).regText
                if let prior = section.rawValue(key: key, name: label) {
                    guard prior == value else { throw damaged }
                } else {
                    section.setValue(key: key, name: label, raw: value, now: now)
                }
            }
        }
        if builtIn {
            try edit(&hive, key: links) { section in
                for name in ["Tahoma","Tahoma Bold","Segoe UI","Segoe UI Bold","Microsoft Sans Serif",
                             "MS Sans Serif","MS Shell Dlg","MS Shell Dlg 2","Arial","Arial Bold",
                             "Times New Roman","Courier New","Verdana","Lucida Sans Unicode"] {
                    if let value = link(section.rawValue(key: links, name: name), filename: filename) {
                        section.setValue(key: links, name: name, raw: value, now: now)
                    }
                }
            }
            // Don't redirect western or Japanese fonts, an installed CJK
            // family, or an alias already chosen by the owner of the prefix.
            let contents = try FileManager.default.contentsOfDirectory(atPath: folder(prefix).path)
            let registered = [fonts,wow,legacy].compactMap { hive.sectionRange(of: $0) }
                .flatMap { Array(hive.lines[$0]) }.joined(separator: "\n").lowercased()
            try edit(&hive, key: aliases) { section in
                for (name, file) in [("SimSun","simsun"),("NSimSun","simsun"),("SimHei","simhei"),
                                     ("Microsoft YaHei","msyh"),("Microsoft YaHei UI","msyh")] {
                    guard !registered.contains("\"" + name.lowercased() + " "),
                          !contents.contains(where: { $0.lowercased().hasPrefix(file + ".") }),
                          section.rawValue(key: aliases, name: name) == nil else { continue }
                    section.setValue(key: aliases, name: name, raw: BCDRegValue.string(family).regText, now: now)
                }
            }
        }
        let result = Data(hive.text.utf8)
        if original != result {
            guard result.count <= BCDRegistryEdit.maxFileBytes,
                  try data(url, limit: BCDRegistryEdit.maxFileBytes) == original else { throw damaged }
            try result.write(to: url, options: .atomic)
        }
    }

    /// Wine's EDIT controls shape text via Uniscribe. They ask for a Han
    /// fallback directly, even when GDI SystemLink already draws labels.
    /// Preserve every user override and leave other scripts and locales alone.
    private static func prepareTextFields(_ prefix: URL) throws {
        let url = prefix.appendingPathComponent("user.reg")
        let original = try data(url, limit: BCDRegistryEdit.maxFileBytes)
        guard let text = String(data: original, encoding: .utf8), text.hasPrefix("WINE REGISTRY Version 2\n")
            else { throw damaged }
        var hive = DockReset.RegText(text)
        try edit(&hive, key: uniscribe) { section in
            guard section.rawValue(key: uniscribe, name: hanTag) == nil else { return }
            section.setValue(key: uniscribe, name: hanTag, raw: BCDRegValue.string(family).regText, now: Date())
        }
        let result = Data(hive.text.utf8)
        guard original != result else { return }
        guard result.count <= BCDRegistryEdit.maxFileBytes,
              try data(url, limit: BCDRegistryEdit.maxFileBytes) == original else { throw damaged }
        try result.write(to: url, options: .atomic)
    }

    static func prepare(prefix: URL, resource: URL) throws {
        let face = try inspect(data(resource, limit: maxFile))
        guard face.chinese, face.name == family else { throw invalid }
        let result = try DeckLauncherFont.prepare(prefix: prefix, resource: resource)
        guard result == .registered || result == .retained else { throw damaged }
        let faceID = DeckLauncherFont.registration(prefix: prefix)
        try merge(prefix: prefix, filename: faceID.filename, label: faceID.name, builtIn: true)
        try prepareTextFields(prefix)
    }

    /// Never install into the system, and never copy the file under a name
    /// supplied by the picker. Re-import of identical bytes is idempotent.
    static func add(prefix: URL, from source: URL) throws -> Face {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, ["ttf","ttc","otf"].contains(ext) else { throw invalid }
        let body = try data(source, limit: maxFile)
        let face = try inspect(body)
        let key = SHA256.hash(data: body).prefix(16).map { String(format: "%02x", $0) }.joined()
        let fonts = try folder(prefix)
        let names = try FileManager.default.contentsOfDirectory(atPath: fonts.path)
        let suffix = "-" + key + "." + ext
        let old = names.contains { $0.caseInsensitiveCompare("iDeck" + suffix) == .orderedSame }
        let brand = old ? "iDeck" : "GLaDiOS"
        let filename = brand + suffix
        let url = fonts.appendingPathComponent(filename)
        let exists = names.contains { $0.caseInsensitiveCompare(filename) == .orderedSame }
        if exists {
            guard try data(url, limit: maxFile) == body else { throw damaged }
        } else {
            try body.write(to: url, options: .withoutOverwriting)
        }
        do {
            try merge(prefix: prefix, filename: filename, label: "\(brand) \(key) (TrueType)", builtIn: false)
        } catch {
            if !exists, (try? data(url, limit: maxFile)) == body { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return face
    }
}
#endif
