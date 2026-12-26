// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MachO
import MachO.dyld.utils

/// Inspect a Steam Mac bundle as data. Never use a config.launch path to
/// load a bundle or dylib into the iOS process.
enum DeckMacBundle {
    static func executable(in directory: URL, bundle: String) -> URL? {
        guard DeckMacGame.bundle(bundle) == bundle else { return nil }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let contents = root.appendingPathComponent(bundle).appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Info.plist")
        guard isRegularFile(plist, under: root),
              let size = try? plist.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1 << 20,
              let data = try? Data(contentsOf: plist),
              let name = executableName(data) else { return nil }
        let file = contents.appendingPathComponent("MacOS").appendingPathComponent(name)
        return isRegularFile(file, under: root) ? file : nil
    }

    static func executableName(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 1 << 20,
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = info["CFBundleExecutable"] as? String,
              !name.isEmpty, name.utf8.count <= 255, name != ".", name != "..",
              !name.contains(where: { "/\\:".contains($0) || $0.isNewline || $0 == "\0" }) else { return nil }
        return name
    }

    static func isRegularFile(_ file: URL, under root: URL) -> Bool {
        file.path.hasPrefix(root.path + "/") &&
        file.resolvingSymlinksInPath().path == file.path &&
        (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    enum Architecture: String, Equatable, Sendable {
        case apple, intel64, intel32, script, unknown

        var reason: String? {
            switch self {
            case .intel64: "Mac 启动程序只有 Intel 版（x86_64）。本机需要 Apple 芯片版（ARM64），修复文件无法改变架构。"
            case .intel32: "Mac 启动程序只有 32 位 Intel 版（i386）。本机需要 Apple 芯片版（ARM64），修复文件无法改变架构。"
            case .script: "Mac 版使用启动脚本。当前本机运行环境需要可直接加载的 ARM64 主程序，暂不执行桌面脚本。"
            case .apple, .unknown: nil
            }
        }
    }

    // For the background install scan only. Avoid guessing from the store
    // badge or inspecting an arbitrary helper in a multi-application folder.
    // Launch authorization always uses the current Steam manifests instead.
    static func installedArchitecture(in directory: URL) -> Architecture? {
        let root = directory.resolvingSymlinksInPath()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        let apps = names.filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".app") }
        if !apps.isEmpty {
            guard apps.count == 1, let file = executable(in: root, bundle: apps[0]) else { return nil }
            return architecture(of: file)
        }
        // A Steam Mac depot may put a Mach-O directly next to its libraries.
        // Inspect only a bounded set of top-level candidates, never recurse.
        let candidates = names.filter {
            !$0.hasPrefix(".") && ["", "bin", "sh"].contains(($0 as NSString).pathExtension.lowercased())
        }
        guard candidates.count <= 32 else { return nil }
        var result: Architecture?
        for name in candidates {
            let file = root.appendingPathComponent(name)
            guard isRegularFile(file, under: root) else { continue }
            let type = architecture(of: file)
            guard type != .unknown else { continue }
            guard result == nil else { return nil }
            result = type
        }
        return result
    }

    /// Ignore optional Intel-only plug-ins when planning a native run.
    /// This only classifies a file. Every selected image still has to pass
    /// the Steam digest check and the loader's own dependency checks.
    static func isArmMacLibrary(_ file: URL) -> Bool {
        var found = false
        let status = macho_for_each_slice(file.path) { header, _, size, stop in
            guard size >= MemoryLayout<mach_header_64>.size else { return }
            let value = header.pointee
            guard value.magic == MH_MAGIC_64, value.cputype == CPU_TYPE_ARM64,
                  value.filetype == MH_DYLIB || value.filetype == MH_BUNDLE,
                  isMacOS(UnsafeRawBufferPointer(start: header, count: size),
                          start: MemoryLayout<mach_header_64>.size, commands: Int(value.ncmds),
                          length: Int(value.sizeofcmds), legacy: false) else { return }
            found = true
            stop.pointee = true
        }
        return status == 0 && found
    }

    static func isArmMacExecutable(_ file: URL) -> Bool {
        architecture(of: file) == .apple
    }

    /// Let the system validate fat slices. An Intel slice in a universal
    /// app is no obstacle when it also contains a macOS ARM64 executable.
    static func architecture(of file: URL) -> Architecture {
        var arm = false, x64 = false, x86 = false, other = false
        let status = macho_for_each_slice(file.path) { header, _, size, stop in
            switch thin(UnsafeRawBufferPointer(start: header, count: size)) {
            case .apple: arm = true; stop.pointee = true
            case .intel64: x64 = true
            case .intel32: x86 = true
            default: other = true
            }
        }
        if status == 0 {
            if arm { return .apple }
            if !other && x64 { return .intel64 }
            if !other && x86 { return .intel32 }
        }
        if let stream = try? FileHandle(forReadingFrom: file) {
            defer { try? stream.close() }
            if (try? stream.read(upToCount: 2)) == Data([35, 33]) { return .script }
        }
        return .unknown
    }

    /// Shared by the on-device scan and the optional Steam header check.
    /// A header alone must contain the entire load command table for this
    /// slice. This classification never substitutes for verifying the file.
    static func thin(_ bytes: UnsafeRawBufferPointer, expecting cpu: Int32? = nil) -> Architecture {
        guard bytes.count >= MemoryLayout<mach_header>.size else { return .unknown }
        let header = bytes.loadUnaligned(as: mach_header.self)
        let wide = header.magic == MH_MAGIC_64
        let start = wide ? MemoryLayout<mach_header_64>.size : MemoryLayout<mach_header>.size
        guard wide || header.magic == MH_MAGIC, bytes.count >= start, header.filetype == MH_EXECUTE,
              cpu == nil || cpu == header.cputype,
              isMacOS(bytes, start: start, commands: Int(header.ncmds), length: Int(header.sizeofcmds),
                      legacy: header.cputype == CPU_TYPE_X86_64 || header.cputype == CPU_TYPE_I386)
        else { return .unknown }
        switch (header.cputype, wide) {
        case (CPU_TYPE_ARM64, true): return .apple
        case (CPU_TYPE_X86_64, true): return .intel64
        case (CPU_TYPE_I386, false): return .intel32
        default: return .unknown
        }
    }

    private static func isMacOS(_ bytes: UnsafeRawBufferPointer, start: Int, commands: Int,
                                length: Int, legacy: Bool) -> Bool {
        var offset = start
        let end = offset + length
        guard end <= bytes.count, commands <= length / MemoryLayout<load_command>.size else { return false }
        var mac = false
        for _ in 0..<commands {
            guard end - offset >= MemoryLayout<load_command>.size else { return false }
            let command = bytes.loadUnaligned(fromByteOffset: offset, as: load_command.self)
            let count = Int(command.cmdsize)
            guard count >= MemoryLayout<load_command>.size, count <= end - offset else { return false }
            if legacy && command.cmd == LC_VERSION_MIN_MACOSX && count >= MemoryLayout<version_min_command>.size {
                mac = true
            }
            if command.cmd == LC_BUILD_VERSION {
                guard count >= MemoryLayout<build_version_command>.size else { return false }
                let build = bytes.loadUnaligned(fromByteOffset: offset, as: build_version_command.self)
                guard build.platform == PLATFORM_MACOS else { return false }
                mac = true
            }
            offset += count
        }
        return mac && offset == end
    }
}
