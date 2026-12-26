// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Infer the super-resolution path for a fresh installation. This only
/// chooses a bridge for a session. A DLL on disk is not a GPU receipt.
enum DeckAutomaticFX {
    typealias FX = BCDLocalFX

    enum Component {
        case unreal, library, xess, unrealDual, libraryDual, standby
        var source: String { self == .xess || self == .standby ? "xess" : "ngx" }
        var dual: Bool { self == .unrealDual || self == .libraryDual }
        var backend: String { dual ? "dual" : source }
    }

    static func effective(_ values: [String:String], component: @autoclosure () -> Component?) -> [String:String] {
        let mode = values[FX.key]
        // The source stored with Auto was the result of an earlier probe.
        // A manual preset without a source can inherit one without changing
        // its factors. Old "Off" profiles may only retain input or factors.
        let automatic = mode == "auto" || FX.settings.isDisjoint(with:values.keys)
        let missingSource = values[FX.source] == nil &&
            (mode == "custom" || FX.presets.contains { $0.0 == mode })
        guard automatic || missingSource else { return values }
        var result = values
        if let detected = component() {
            if automatic { result[FX.key] = "auto" }
            result[FX.source] = detected.source
        } else if mode == "auto" {
            result[FX.key] = "off"
            result.removeValue(forKey:FX.source)
        }
        return result
    }

    // Global "fit" is the normal final spatial pass and is already covered
    // by the automatic plan. Explicit per-title scaling always wins.
    static func compatibleSettings(global: [String:String], local: [String:String]) -> [String:String] {
        var settings = global
        if settings["metalfx-upscale"] == "fit" { settings.removeValue(forKey:"metalfx-upscale") }
        return settings.merging(local) { _,new in new }
    }

    private static func flags(_ arguments: String) -> [String] {
        arguments.lowercased().split { $0.isWhitespace || $0 == "\"" || $0 == "'" }.compactMap {
            guard $0.first == "-" || $0.first == "/" else { return nil }
            return String($0.drop(while: { $0 == "-" || $0 == "/" }))
        }
    }

    static func permits(api: String?, arguments: String, settings: [String:String],
                        xess: Bool = false, knownDX12: Bool = false) -> Bool {
        let api = (api ?? "").lowercased().replacingOccurrences(of:" ",with:"")
        let dx12 = ["d3d12","direct3d12","directx12","dx12"].contains(where: api.contains)
        if !api.isEmpty && !dx12
            && ["d3d","directx","dx11","dx10","dx9","opengl","vulkan","metal"].contains(where: api.contains) {
            return false
        }
        var requestedDX12 = false
        for flag in flags(arguments) {
            let name = String(flag.prefix(while: { $0 != "=" }))
            if ["dx12","d3d12","force-d3d12"].contains(flag) { requestedDX12 = true }
            if xess {
                if ["noxess","xessdisable"].contains(name) || ["xessenable=0","xessenable=false"].contains(flag) { return false }
            } else if ["nodlss","nongx","ngxdisable","dlssdisable"].contains(name)
                || ["ngxenable=0","ngxenable=false","dlssenable=0","dlssenable=false"].contains(flag) { return false }
            if ["dx11","d3d11","force-d3d11","dx10","d3d10","dx9","d3d9","opengl","opengl4",
                "vulkan","force-vulkan","nullrhi","sm4"].contains(name) { return false }
        }
        if xess && !(dx12 || knownDX12 || requestedDX12) { return false }
        return !conflicts.contains { !(settings[$0] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }

    // Unreal reads the NGX switch at initialization. This does not select a
    // quality preset, modify GameUserSettings.ini, or turn on frame generation.
    static func requestNGX(_ component: Component?, arguments: String, api: String?) -> Bool {
        guard component == .unreal || component == .unrealDual, permits(api:api,arguments:arguments,settings:[:]) else { return false }
        return !flags(arguments).contains { $0 == "ngxenable" || $0.hasPrefix("ngxenable=") }
    }

    static let conflicts = ["gpu-card","metalfx-upscale","env.DXMT_ENABLE_NVEXT","env.MADEIRA_GPU_NAME",
                            "env.MADEIRA_GPU_VENDOR","env.MADEIRA_GPU_DEVICE","env.MADEIRA_GPU_DEVICE_ID",
                            "env.MADEIRA_GPU_VENDOR_ID","env.MADEIRA_NVAPI_DEVICE_ID","env.BCD_FX_PATH",
                            "bcd-fx-backend","bcd-fx-plan"]

    static func containsSR(in installed: URL) -> Bool { component(in:installed) != nil }

    static func component(in installed: URL, executable: URL? = nil, source: String? = nil,
                          allowXeSS: Bool = true) -> Component? {
        var probe = Probe(ngx:source == nil || source == "ngx",
                          xess:allowXeSS && (source == nil || source == "xess"))
        guard probe.ngx || probe.xess, let entry = location(for:installed) else { return nil }
        if let executable, executable != installed {
            let file = executable.resolvingSymlinksInPath()
            guard file.path.hasPrefix(entry.root.path+"/"), let target = location(for:file) else { return nil }
            probe.search(target.root,layout:layout)
        }
        probe.search(entry.root,layout:layout)
        if let parent = entry.shared {
            var shared = Layout()
            shared.children["engine"] = layout.children["engine"]
            probe.search(parent,layout:shared)
        }
        if let ngx = probe.foundNGX {
            if probe.foundXeSS { return ngx == .unreal ? .unrealDual : .libraryDual }
            return ngx
        }
        return probe.foundXeSS ? .xess : nil
    }

    // A direct UE executable is scoped to its project. The shared Engine
    // plugin directory may sit next to the project, never search its siblings.
    private static func location(for installed: URL) -> (root:URL, shared:URL?)? {
        var directory: ObjCBool = false
        guard installed.isFileURL, FileManager.default.fileExists(atPath:installed.path,isDirectory:&directory) else {
            return nil
        }
        let entry = installed.resolvingSymlinksInPath()
        let root: URL
        var shared: URL?
        if directory.boolValue {
            root = entry
        } else {
            let name = entry.lastPathComponent.lowercased()
            guard name.hasSuffix(".exe"),
                  !["setup","install","uninst","redist","crashreport","benchmarktoolsetup"].contains(where:name.contains) else {
                return nil
            }
            let folder = entry.deletingLastPathComponent()
            let bin = folder.deletingLastPathComponent()
            let suffix = [bin.lastPathComponent.lowercased(),folder.lastPathComponent.lowercased()]
            root = suffix == ["binaries","win64"] || suffix == ["platform","steam"]
                ? bin.deletingLastPathComponent() : folder
            let parent = root.deletingLastPathComponent()
            if suffix == ["binaries","win64"], parent.pathComponents.count > 2,
               !["steamapps","common"].contains(parent.lastPathComponent.lowercased()) {
                shared = parent
            }
        }
        guard root.pathComponents.count > 2, !["steamapps","common"].contains(root.lastPathComponent.lowercased()) else {
            return nil
        }
        return (root,shared)
    }

    // A finite tree of allowed paths. List each existing directory once,
    // matching Windows spelling even on a case-sensitive volume.
    private struct Layout: Sendable {
        var libraries = false
        var unreal = false
        var children: [String:Layout] = [:]

        mutating func add(_ path: String, unreal: Bool = false) {
            func insert(_ steps: ArraySlice<Substring>, into node: inout Layout) {
                if let step = steps.first {
                    insert(steps.dropFirst(),into:&node.children[String(step),default:Layout()])
                } else {
                    node.libraries = true
                    node.unreal = unreal
                }
            }
            insert(path.split(separator:"/")[...],into:&self)
        }
    }

    private static let project: Layout = {
        var tree = Layout()
        tree.add("binaries/win64")
        for prefix in ["", "runtime/", "marketplace/", "thirdparty/"] {
            for vendor in ["","nvidia/","intel/"] {
                for plugin in ["dlss","streamline","streamlinecore","xess","intelxess"] {
                    let base = "plugins/"+prefix+vendor+plugin+"/binaries/"
                    for suffix in ["thirdparty/win64","win64","thirdparty/win64/x64"] {
                        tree.add(base+suffix,unreal:plugin == "dlss")
                    }
                }
            }
        }
        return tree
    }()

    private static let layout: Layout = {
        var tree = project
        tree.children["engine"] = project
        for folder in ["","bin/","bin/x64/","bin/win64/","x64/","win64/","binaries/win64/"] {
            for suffix in ["","streamline","ngx","xess"] { tree.add(folder+suffix) }
        }
        for folder in ["plugins","plugins/x86_64","plugins/x64","bin/pc","bin/x86_64","bin/dx12","platform/steam",
                       "binaries/thirdparty/win64","engine/binaries/thirdparty/nvidia/ngx/win64",
                       "engine/binaries/thirdparty/intel/xess/win64"] { tree.add(folder) }
        var unity = Layout()
        unity.add("plugins/x86_64")
        unity.add("plugins/x64")
        tree.children["*_data"] = unity
        tree.children["*"] = project
        return tree
    }()

    private struct Probe {
        let ngx, xess: Bool
        var foundNGX: Component?
        var foundXeSS = false
        var remaining = 4096
        var visited = Set<String>()

        mutating func search(_ folder: URL, layout: Layout) {
            guard (ngx && foundNGX != .unreal) || (xess && !foundXeSS),
                  remaining > 0, visited.count < 96, visited.insert(folder.path).inserted,
                  let items = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],
                                                            options:[.skipsSubdirectoryDescendants,.skipsHiddenFiles]) else { return }
            var paths: [(URL,Layout)] = []
            var projects: [URL] = []
            for _ in 0..<min(remaining,512) {
                guard let file = items.nextObject() as? URL else { break }
                remaining -= 1
                let name = file.lastPathComponent.lowercased()
                if layout.children["*"] == nil && layout.children[name] == nil &&
                    !(layout.libraries && (name == "libxess.dll" || name == "nvngx_dlss.dll" || name == "sl.dlss.dll")) {
                    continue
                }
                guard let attrs = try? file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
                      attrs.isSymbolicLink != true else { continue }
                if attrs.isDirectory == true {
                    if let child = layout.children[name] ?? (name.hasSuffix("_data") ? layout.children["*_data"] : nil) {
                        paths.append((file,child))
                    } else if layout.children["*"] != nil, projects.count < 24,
                              !["mods","saved","content","steamapps","common","redist","support","extras"].contains(name) {
                        projects.append(file)
                    }
                } else if layout.libraries {
                    if xess && !foundXeSS && name == "libxess.dll" && library(file) { foundXeSS = true }
                    if ngx && foundNGX != .unreal && (name == "nvngx_dlss.dll" || name == "sl.dlss.dll") && library(file) {
                        foundNGX = layout.unreal && name == "nvngx_dlss.dll" ? .unreal : .library
                    }
                }
            }
            for (file,child) in paths { search(file,layout:child) }
            if let wildcard = layout.children["*"] {
                for candidate in projects { search(candidate,layout:wildcard) }
            }
        }

        private func library(_ file: URL) -> Bool {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath:file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber, size.intValue >= 4096 else { return false }
            return x64Library(file)
        }
    }

    // Only read the DOS and PE headers. Do not load or copy any game module.
    private static func x64Library(_ url: URL) -> Bool {
        guard let f = try? FileHandle(forReadingFrom:url) else { return false }
        defer { try? f.close() }
        guard let head = try? f.read(upToCount:64), head.count == 64, head.starts(with:[0x4d,0x5a]) else { return false }
        let offset = head.suffix(4).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard (64...65536).contains(offset), (try? f.seek(toOffset:offset)) != nil,
              let pe = try? f.read(upToCount:26), pe.count == 26 else { return false }
        return pe.starts(with:[0x50,0x45,0,0,0x64,0x86]) && pe[23] & 0x20 != 0 && pe[24] == 11 && pe[25] == 2
    }
}
