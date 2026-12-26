// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Session defaults only. No persisted game edits, store IDs or title rules.
/// These names are scoped to the Wine launch environment, never to iOS.
enum DeckWindowsPolicy {
    static let gc = "DOTNET_GCRegionRange"
    static let gl = "MADEIRA_GL_BACKEND"
    static let gdi = "MADEIRA_GDI_SHARED_SECTION"
    static let renderers: Set<String> = ["gl-backend", "env." + gl, "vulkan", "env.MADEIRA_VULKAN"]
    static let otherAPIs: Set<String> = [
        "d3d8.dll", "d3d9.dll", "d3d10.dll", "d3d10_1.dll", "d3d11.dll", "d3d12.dll",
        "dxgi.dll", "vulkan-1.dll", "libegl.dll", "libglesv2.dll", "libcef.dll",
    ]

    struct Evidence: Equatable, Sendable {
        var imports = Set<String>()
        var godotGL = false
        var mixedBits = false
        var wantsDesktopGL: Bool {
            godotGL || (imports.contains("opengl32.dll") && imports.isDisjoint(with: otherAPIs))
        }
    }

    /// Microsoft .NET 7+ can request 256 GiB before its first window.
    /// .NET's environment values are hexadecimal bytes. This is virtual
    /// reservation, independent of the physical-memory limit or JIT size.
    static func gcRange(mapGiB: Int) -> String {
        mapGiB >= 500 ? "400000000" : "40000000"
    }

    static func canSelectGL(arguments: String, settings: [String: String]) -> Bool {
        guard renderers.isDisjoint(with: settings.keys) else { return false }
        let words = arguments.lowercased().split { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "=" }
        let choices: Set<Substring> = [
            "vulkan", "d3d12", "d3d11", "d3d10", "d3d9", "dx9", "dx10", "dx11", "dx12",
            "force-vulkan", "force-d3d11", "force-d3d12", "force-gles", "force-gles30",
            "rendering-driver", "rendering-method", "headless", "nullrhi",
        ]
        return !words.contains { word in
            word.hasPrefix("-") && choices.contains(word.drop(while: { $0 == "-" }))
        }
    }

    static func defaults(for evidence: Evidence, arguments: String, settings: [String: String],
                         mapGiB: Int) -> [String: String] {
        var env: [String: String] = [:]
        if settings["env." + gc] == nil && settings["env.COMPlus_GCRegionRange"] == nil {
            env[gc] = gcRange(mapGiB: mapGiB)
        }
        if evidence.wantsDesktopGL && canSelectGL(arguments: arguments, settings: settings) {
            env[gl] = "zink"
        }
        if evidence.mixedBits && settings["env." + gdi] == nil { env[gdi] = "1" }
        return env
    }
}

/// Read the renderer selected by a Godot 4 project, not arbitrary strings
/// in the engine or game assets. Aligned with Godot's PackSourcePCK and
/// ProjectSettings binary readers. Ignore encrypted, patched or sparse
/// packs and never open a path from a pack. All input lengths are bounded.
enum DeckGodotPack {
    private static let magic = Data("GDPC".utf8)
    private static let maxIndex = 4 << 20
    private static let maxConfig = 512 << 10

    private struct Cursor {
        let data: Data
        var offset = 0
        mutating func take(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - offset else { throw DeckFileError.format }
            defer { offset += count }
            return data.subdata(in: offset..<(offset + count))
        }
        mutating func word() throws -> Int {
            guard data.count - offset >= 4 else { throw DeckFileError.format }
            defer { offset += 4 }
            return data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        mutating func wide() throws -> Int {
            let low = try word(), high = try word()
            guard high < 0x8000_0000 else { throw DeckFileError.format }
            return low | (high << 32)
        }
        mutating func skip(_ count: Int) throws {
            guard count >= 0, count <= data.count - offset else { throw DeckFileError.format }
            offset += count
        }
    }

    private static func usesGL(_ config: Data) throws -> Bool {
        var c = Cursor(data: config)
        guard try c.take(4) == Data("ECFG".utf8) else { return false }
        let count = try c.word()
        guard (1...8192).contains(count) else { return false }
        var method: String?, windows: String?
        for _ in 0..<count {
            let length = try c.word()
            guard length <= 4096, let key = String(data: try c.take(length), encoding: .utf8) else { return false }
            let bytes = try c.word()
            if key == "rendering/renderer/rendering_method" || key == "rendering/renderer/rendering_method.windows" {
                var value = Cursor(data: try c.take(bytes))
                guard try value.word() == 4 else { return false } // Variant::STRING
                let size = try value.word()
                guard size <= 128, let name = String(data: try value.take(size), encoding: .utf8) else { return false }
                if key.hasSuffix(".windows") { windows = name } else { method = name }
            } else { try c.skip(bytes) }
        }
        return (windows ?? method) == "gl_compatibility"
    }

    static func usesDesktopGL(_ file: FileHandle, size: Int64, embedded: Bool) -> Bool {
        (try? inspect(file, length: Int(size), embedded: embedded)) == true
    }

    private static func inspect(_ file: FileHandle, length: Int, embedded: Bool) throws -> Bool {
        func read(_ start: Int, _ count: Int) throws -> Data {
            guard start >= 0, count > 0, count <= maxIndex, start <= length - count else { throw DeckFileError.format }
            try file.seek(toOffset: UInt64(start))
            guard let data = try file.read(upToCount: count), data.count == count else { throw DeckFileError.format }
            return data
        }
        guard length >= 100 else { return false }
        var base = 0, limit = length
        if embedded {
            var tail = Cursor(data: try read(length - 12, 12))
            let span = try tail.wide()
            guard try tail.take(4) == magic, span <= length - 12, span >= 100 else { return false }
            limit -= 12
            base = limit - span
        }
        var h = Cursor(data: try read(base, 40))
        guard try h.take(4) == magic else { return false }
        let version = try h.word()
        guard (2...4).contains(version), try h.word() == 4 else { return false }
        try h.skip(8)
        let flags = try h.word()
        guard flags & ~2 == 0 else { return false }
        let offset = try h.wide()
        let origin = (version >= 3 || flags & 2 != 0) ? base : 0
        guard offset <= limit - origin else { return false }
        let files = origin + offset
        let index = version == 2 ? 96 : try h.wide()
        guard index >= 40, index <= limit - base - 4 else { return false }
        let start = base + index
        let end = version == 2 && files > start ? files : limit
        var directory = Cursor(data: try read(start, min(maxIndex, end - start)))
        let count = try directory.word()
        guard (1...65_536).contains(count) else { return false }
        var selected: (start: Int, size: Int)?
        for _ in 0..<count {
            let length = try directory.word()
            guard (1...4096).contains(length) else { return false }
            let path = try directory.take(length)
            if !path.starts(with: "project.binary".utf8) && !path.starts(with: "res://project.binary".utf8) {
                try directory.skip(36)
                continue
            }
            let name = String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)
            guard (name == "project.binary" || name == "res://project.binary"),
                  path.dropFirst(name.utf8.count).allSatisfy({ $0 == 0 }) else { try directory.skip(36); continue }
            let relative = try directory.wide(), size = try directory.wide()
            try directory.skip(16)
            guard try directory.word() == 0, selected == nil, (8...maxConfig).contains(size),
                  relative <= limit - files, size <= limit - files - relative else { return false }
            selected = (files + relative, size)
        }
        guard let selected else { return false }
        return try usesGL(read(selected.start, selected.size))
    }
}

/// Only the selected EXE and its immediate surroundings are inspected. The
/// inspector is shared by local, store, and one-time program launches.
struct DeckWindowsProgram: Sendable {
    let root: DeckFileRoot
    let file: DeckFileItem
    let arguments: String

    static func resolve(root: DeckFileRoot, target: DeckFilePath?, arguments: String) throws -> Self? {
        let path: DeckFilePath
        if let target { path = target }
        else {
            // No launch metadata in a newly installed Steam game. Multiple
            // choices, including batch files, are deliberately ambiguous.
            let names = try root.withRoot { try DeckFileRoot.names($0, limit: 2048) }
            let candidates = names.filter { ["exe", "bat", "cmd"].contains(($0 as NSString).pathExtension.lowercased()) }
            guard candidates.count == 1 else { return nil }
            path = try DeckFilePath.root.child(candidates[0])
        }
        guard !path.isRoot, let stamp = try root.stamp(path), !stamp.directory else { return nil }
        let item = DeckFileItem(path: path, stamp: stamp)
        guard item.ext == "exe" else { return nil }
        return Self(root: root, file: item, arguments: arguments)
    }

    func evidence(imports: (FileHandle) -> Set<String>) throws -> DeckWindowsPolicy.Evidence {
        let bits = try DeckToolRun.check(root, file)
        let handle = try root.read(file)
        defer { try? handle.close() }
        var result = DeckWindowsPolicy.Evidence(imports: imports(handle))
        let parent = file.path.parent
        if let pack = try? parent.child((file.name as NSString).deletingPathExtension + ".pck"),
           let stamp = try? root.stamp(pack), !stamp.directory,
           let data = try? root.read(.init(path: pack, stamp: stamp)) {
            defer { try? data.close() }
            result.godotGL = DeckGodotPack.usesDesktopGL(data, size: stamp.size, embedded: false)
        } else {
            result.godotGL = DeckGodotPack.usesDesktopGL(handle, size: file.stamp.size, embedded: true)
        }
        if bits == 64 { result.mixedBits = hasX86Helper(parent) }
        guard try DeckFileStamp.read(handle.fileDescriptor) == file.stamp else { throw DeckFileError.changed }
        return result
    }

    private func hasX86Helper(_ parent: DeckFilePath) -> Bool {
        let helpers: Set<String> = ["bin", "bin32", "tools", "x86", "win32", "redist", "externals", "support", "installer"]
        var folders = [parent], budget = 2048, checked = 0
        var index = 0
        while index < folders.count && index < 8 && budget > 0 {
            let folder = folders[index]
            index += 1
            guard let names = try? root.withFolder(folder, { try DeckFileRoot.names($0, limit: budget) }) else { continue }
            budget -= names.count
            for name in names.sorted() where !name.hasPrefix(".") {
                let exe = name.lowercased().hasSuffix(".exe")
                guard exe || (folders.count < 8 && (folder == parent ? helpers.contains(name.lowercased()) :
                    folder.parts.count == parent.parts.count + 1)),
                      let path = try? folder.child(name), path != file.path,
                      let stamp = try? root.stamp(path) else { continue }
                if stamp.directory {
                    if !exe { folders.append(path) }
                } else if exe {
                    checked += 1
                    guard checked <= 24 else { return false }
                    if (try? DeckToolRun.check(root, .init(path: path, stamp: stamp))) == 32 { return true }
                }
            }
        }
        return false
    }
}
