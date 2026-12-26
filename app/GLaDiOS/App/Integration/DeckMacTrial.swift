// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import CryptoKit
import Darwin

/// Generic launch path for Steam Mac games. Installation metadata and the
/// library cache can offer a check. Neither can authorize a program or a library.
enum DeckMacTrial {
    enum Failure: String, LocalizedError {
        case changed, unsupported, architecture, intel64, intel32, script, source, installation, path, undeclared, integrity, dependencies, limit
        case connection, secureConnection, license, session, rateLimit
        var errorDescription: String? {
            switch self {
            case .changed: "Steam 账号、安装或公开版本已变化。请刷新游戏库，检查更新后再试。"
            case .unsupported: "没有唯一可验证的 Mac 启动项。暂不支持第三方启动器、共享安装或需要定制程序的游戏。"
            case .architecture: "未识别到可直接运行的 ARM64 macOS 主程序。"
            case .intel64: DeckMacBundle.Architecture.intel64.reason
            case .intel32: DeckMacBundle.Architecture.intel32.reason
            case .script: DeckMacBundle.Architecture.script.reason
            case .source: "暂时无法从 Steam 取得公开版内容清单。请稍后重试，无需重新下载游戏。"
            case .connection: "连接 Steam 超时或网络已中断。恢复联网后，在游戏详情点「尝试运行」重试。无需修复游戏文件。"
            case .secureConnection: "无法与 Steam 建立安全连接。请检查设备日期与时间，或换用可信网络后重试。无需修复游戏文件。"
            case .session: "Steam 登录已失效。请重新登录拥有这款游戏的账号，刷新游戏库后再试。"
            case .license: "Steam 未返回所需内容包的授权信息。请确认当前账号拥有这款游戏并刷新游戏库。"
            case .rateLimit: "Steam 暂时限制了请求次数。请稍后再点「尝试运行」。"
            case .installation: "未找到完整的 Mac 版程序或安装记录。请确认已安装 Steam 公开版，再检查并修复文件。"
            case .path: "Mac 运行库路径无法安全解析到游戏目录内。请检查安装位置和文件链接。"
            case .undeclared: "游戏需要的程序或动态库不在当前 Steam 基础内容清单中，暂时无法载入。"
            case .integrity: "Mac 版文件的大小或内容与 Steam 清单不符。请在游戏选项中检查并修复文件。"
            case .dependencies: "Mac 程序或依赖库与内置运行环境不兼容。尚未开启游戏所需的 JIT。"
            case .limit: "此游戏所需的连续代码空间超出当前 Mac 运行环境上限。"
            }
        }
    }

    // A transport interruption is different from an ownership or integrity
    // failure. Retry only the same authenticated lookup, never a refusal.
    static func lookupFailure(_ error: Error) -> Failure {
        if let failure = error as? Failure { return failure }
        func transport(_ url: URLError) -> Failure {
            if DeckSteamRecovery.transient(url) { return .connection }
            switch url.code {
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired: return .secureConnection
            default: return .source
            }
        }
        if let url = error as? URLError { return transport(url) }
        guard let steam = error as? SteamError else { return .source }
        switch steam {
        case .connectionTimeout, .disconnected, .noServersAvailable: return .connection
        case .transportFailed(let domain, let code):
            guard domain == NSURLErrorDomain else { return .source }
            return transport(URLError(URLError.Code(rawValue: code)))
        case .invalidCredentials, .authSessionExpired: return .session
        case .logonDenied(let code) where SteamError.signInExpiredCodes.contains(code): return .session
        case .depotKeyNotFound: return .license
        case .rateLimited: return .rateLimit
        default: return .source
        }
    }

    @MainActor static func lookup<Result>(retry: () async throws -> Void,
                                          request: () async throws -> Result) async throws -> Result {
        for attempt in 0...1 {
            try Task.checkCancellation()
            do {
                let result = try await request()
                try Task.checkCancellation()
                return result
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                let failure = lookupFailure(error)
                guard attempt == 0, failure == .connection else { throw failure }
                try await retry()
            }
        }
        throw Failure.source
    }

    /// A failed engine can terminate the host before it can present an
    /// alert. Retain only a numeric build and category per app, never
    /// paths or logs. This hint is not consulted by the launcher.
    struct Startup: Sendable {
        private let directory: URL
        static let current = Startup(directory: URL.cachesDirectory)

        init(directory: URL) { self.directory = directory }

        enum Issue: Int32 {
            case interrupted = 0, coreCLR, codeSpace, unity = 4, coreCodeSpace, interface, steamClient, managedEntry, monoLoading
            case steamInit, desktopGL
            var note: String {
                switch self {
                case .interrupted: "上次在显示游戏窗口前启动中断。可能存在兼容性问题，仍可再次尝试。"
                case .coreCLR: "上次启动时游戏自带的 .NET 运行时初始化失败。当前版本可能不兼容，仍可再次尝试。"
                case .codeSpace: "上次启动时系统拒绝了游戏引擎的额外可执行内存请求。修复游戏文件无法解决此问题，仍可再次尝试。"
                case .coreCodeSpace: "上次启动时本机 JIT 已开启，但系统拒绝了额外的 JIT 内存请求，随后游戏自带的 .NET 运行时初始化失败。无需修复文件。"
                case .steamInit: "上次启动时，游戏自带的 Steamworks 初始化失败，随后启动中断。请检查当前账号和网络。部分游戏还需要桌面 Steam 客户端。"
                case .desktopGL: "上次启动中断前，游戏请求了暂不支持的桌面 OpenGL 图形环境。若游戏提供 Metal 渲染模式，可尝试切换。无需修复文件。"
                case .steamClient: "上次启动时，游戏未检测到桌面 Steam 客户端。应用内登录可下载游戏，依赖桌面客户端的功能仍可能不可用。无需修复文件。"
                case .managedEntry: "上次启动时 .NET 运行环境已就绪，但未能加载游戏的托管入口。无需重新下载游戏。"
                case .interface: "上次启动时游戏需要的 macOS 接口或动态库暂不兼容。无需重新下载游戏。"
                case .monoLoading: "上次启动时，Unity 已初始化 Mono 脚本环境，但游戏在显示首个窗口前中断。当前版本可能不兼容，可再次尝试。"
                case .unity: "这款 Unity 游戏上次在显示首个窗口前中断。当前版本可能不兼容，仍可再次尝试。"
                }
            }
        }

        // A denied reservation can be optional. Record it as a user-visible
        // issue only if the managed runtime also fails to initialize.
        struct Monitor {
            private var refused = false
            private(set) var persistent: Issue?
            mutating func failure(kind: Int32, code: Int32) -> Issue? {
                if kind == 10 {
                    if code == 0 { persistent = .steamClient }
                    if code == 1 && persistent == .steamClient { persistent = nil }
                    return persistent
                }
                if kind == 9 && code < 0 {
                    persistent = .managedEntry
                    return persistent
                }
                if kind == 6 && (code == EPERM || code == EACCES) { refused = true }
                if kind == 1 && code < 0 { return refused ? .coreCodeSpace : .coreCLR }
                if kind == 2 && (code == EPERM || code == EACCES) { return .codeSpace }
                return nil
            }
        }

        private func file(_ id: UInt32) -> URL {
            directory.appendingPathComponent("gladios-mac-starting.\(id)")
        }

        func begin(_ id: UInt32, build: UInt32, issue: Issue = .interrupted) {
            guard id != 0, build != 0 else { return }
            try? Data("\(build) \(issue.rawValue)".utf8).write(to: file(id), options: .atomic)
        }

        func lastIssue(_ id: Int, build: UInt32) -> Issue? {
            guard let app = UInt32(exactly: id), app > 0, build > 0 else { return nil }
            let path = file(app)
            guard let values = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 13) <= 12,
                  let data = try? Data(contentsOf: path), let text = String(data: data, encoding: .utf8)
            else { return nil }
            let parts = text.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == String(build), let kind = Int32(parts[1]) else { return nil }
            return Issue(rawValue: kind)
        }

        func finish(_ id: UInt32) {
            _ = unlink(file(id).path)
        }
    }

    struct Record: Equatable, Sendable {
        let appID: UInt32
        let buildID: UInt32
        let folder: String
        let depots: [UInt32: UInt64]

        init?(_ state: SteamValue, appID: UInt32, folder: String, macDepots: [Int] = []) {
            guard appID > 0,
                  state["appid"]?.string == String(appID),
                  let build = state["buildid"]?.string.flatMap(UInt32.init), build > 0,
                  // A damaged known build must not fall back to a different verifier.
                  !DeckMacPorts.builds(appID).contains(where: { $0.buildID == build }),
                  state["installdir"]?.string == folder, !folder.isEmpty,
                  ![".", ".."].contains(folder), !folder.contains(where: { "/\\:\0".contains($0) }),
                  state["StateFlags"]?.string == "4",
                  state["iDeckPlatform"]?.string == "macos" ||
                    (state["iDeckPlatform"] == nil && DeckMacInstall.isMac(state, macDepots: macDepots)),
                  state["CheckGuid"]?.fields.isEmpty != false, state[DeckMacPacks.field] == nil,
                  state["SharedDepots"]?.fields.isEmpty != false,
                  let entries = state["InstalledDepots"]?.fields, (1...256).contains(entries.count) else { return nil }
            for key in ["MountedConfig", "UserConfig"] {
                if let beta = state[key]?["BetaKey"] {
                    guard let value = beta.string, value.isEmpty || value.lowercased() == "public" else { return nil }
                }
            }
            var depots = [UInt32: UInt64]()
            for (key, item) in entries {
                guard let id = UInt32(key), id > 0, key == String(id),
                      let gid = item["manifest"]?.string.flatMap(UInt64.init), gid > 0,
                      depots.updateValue(gid, forKey: id) == nil else { return nil }
            }
            self.appID = appID
            self.buildID = build
            self.folder = folder
            self.depots = depots
        }

        func source(_ info: SteamAppInfo, licenses: Set<UInt32>? = nil) throws -> Source {
            guard info.appID == appID, info.branchBuildID == buildID,
                  SteamInstallFiles.safeFolderName(info.installDir.isEmpty ? "app_\(appID)" : info.installDir) == folder
            else { throw Failure.changed }
            guard let entry = info.deckTrialEntry, let channel = info.deckMacChannel,
                  channel.branch == SteamAppInfo.publicBranch else { throw Failure.unsupported }
            let absent = channel.macBase.subtracting(depots.keys)
            if !absent.isEmpty {
                guard let licenses, !licenses.isEmpty, licenses.isDisjoint(with: absent),
                      !channel.macBase.intersection(depots.keys).isDisjoint(with: licenses)
                else { throw Failure.changed }
            }
            var base = [UInt32: UInt64]()
            // Language and optional DLC depots cannot supply executable code.
            for depot in info.deckMacProduct.installDepots(os: "macos") where depot.language.isEmpty {
                if absent.contains(depot.depotID) { continue }
                guard let gid = depot.publicManifestID, channel.manifests[depot.depotID] == gid,
                      depots[depot.depotID] == gid,
                      base.updateValue(gid, forKey: depot.depotID) == nil else { throw Failure.changed }
            }
            guard (1...16).contains(base.count) else { throw Failure.unsupported }
            return Source(entry: entry, depots: base)
        }
    }

    struct Source: Sendable {
        let entry: DeckMacGame.Entry
        let depots: [UInt32: UInt64]

        /// Unity's desktop player can open these during scene loading,
        /// long after startup. Match a direct library or the single matching
        /// binary in a plug-in bundle. Do not walk Resources or load arbitrary
        /// helpers from a nested folder. The caller only supplies base depot
        /// paths that have already passed DeckMacFiles validation.
        static func unityModule(_ path: String) -> Bool {
            guard path.hasPrefix("PlugIns/") else { return false }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 5,
                  !parts[1].isEmpty, !parts[1].hasPrefix(".") else { return false }
            if parts.count == 2 {
                return parts[1].hasSuffix(".bundle") ||
                    (parts[1].hasPrefix("lib") && parts[1].hasSuffix(".dylib") && parts[1].count > 9)
            }
            guard parts[1].hasSuffix(".bundle"), parts[2] == "Contents", parts[3] == "MacOS" else { return false }
            let name = String(parts[1].dropLast(".bundle".count))
            return !name.isEmpty && (parts[4] == name || parts[4] == "lib" + name + ".dylib")
        }

        /// Supplemental entry points are chosen by engine layout, never by
        /// game ID. Every selected image and its dependencies still go through
        /// the same Mac loader and Steam digest checks as a linked library.
        static func runtimeFiles(in files: some Sequence<String>, prefix: String) -> [String] {
            let paths = Set(files.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
            var names = Set<String>()
            if paths.contains("Frameworks/UnityPlayer.dylib") {
                names.formUnion(["Frameworks/libmonobdwgc-2.0.dylib", "Frameworks/libmono-native.dylib",
                                 "Frameworks/libMonoPosixHelper.dylib", "Frameworks/GameAssembly.dylib"])
                names.formUnion(paths.filter(unityModule))
            }
            if paths.contains(where: { $0.hasSuffix("_macos_arm64/libhostpolicy.dylib") }) {
                let host = "_macos_arm64/libhostfxr.dylib"
                let folders = paths.filter { $0.hasPrefix("Resources/data_") && $0.hasSuffix(host) &&
                    $0.split(separator: "/").count == 3 }
                if folders.count == 1, let entry = folders.first {
                    let folder = String(entry.dropLast("libhostfxr.dylib".count))
                    for library in ["hostfxr", "hostpolicy", "coreclr", "clrjit", "clrgc", "System.Native",
                                    "System.Globalization.Native", "System.IO.Compression.Native",
                                    "System.Net.Security.Native", "steam_api"] {
                        names.insert(folder + "lib" + library + ".dylib")
                    }
                    // Godot export templates place their native extensions
                    // in separate frameworks, opened only after entry.
                    for path in paths where path.hasPrefix("Frameworks/") {
                        let components = path.split(separator: "/", omittingEmptySubsequences: false)
                        guard components.count == 3, components[2].hasSuffix(".macos.template_release"),
                              components[1] == components[2] + ".framework" else { continue }
                        names.insert(path)
                    }
                }
            }
            return names.intersection(paths).sorted().map { prefix + $0 }
        }

        // Mobile CoreCLR can host a self-contained Godot .NET export. The
        // candidate is a complete flat export from the same Steam depots.
        // Ignore other engines, native AOT, unrelated sidecars and tools.
        static func managedFiles(in files: some Sequence<String>, libraries: [String], prefix: String) -> [String] {
            let runtime = libraries.filter {
                $0.hasPrefix(prefix + "Resources/data_") && $0.hasSuffix("_macos_arm64/libcoreclr.dylib")
            }
            guard runtime.count == 1, let path = runtime.first else { return [] }
            let base = String(path.dropLast("libcoreclr.dylib".count))
            guard !prefix.isEmpty, base.dropFirst(prefix.count).split(separator: "/").count == 2 else { return [] }
            let names = files.compactMap { path -> String? in
                guard path.hasPrefix(base) else { return nil }
                let name = String(path.dropFirst(base.count))
                guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
                      name.hasSuffix(".dll") || name.hasSuffix(".runtimeconfig.json") || name.hasSuffix(".deps.json")
                else { return nil }
                return name
            }
            let configs = names.filter { $0.hasSuffix(".runtimeconfig.json") }
            guard configs.count == 1, let config = configs.first else { return [] }
            let main = String(config.dropLast(".runtimeconfig.json".count))
            guard !main.isEmpty, names.contains(main + ".dll"), names.contains(main + ".deps.json"),
                  names.contains("System.Private.CoreLib.dll"), names.contains("GodotSharp.dll"),
                  names.count <= 384, Set(names.map { $0.lowercased() }).count == names.count else { return [] }
            return names.sorted().map { base + $0 }
        }

        static func unityAssemblies(in files: some Sequence<String>, libraries: [String], prefix: String) -> [String] {
            guard !prefix.isEmpty, libraries.contains(prefix + "Frameworks/UnityPlayer.dylib"),
                  libraries.contains(prefix + "Frameworks/libmonobdwgc-2.0.dylib"),
                  !libraries.contains(prefix + "Frameworks/GameAssembly.dylib") else { return [] }
            let base = prefix + "Resources/Data/Managed/"
            let paths = files.filter { path in
                guard path.hasPrefix(base) else { return false }
                let name = path.dropFirst(base.count)
                return !name.hasPrefix(".") && name.lowercased().hasSuffix(".dll") &&
                    !name.contains("/") && !name.contains(":")
            }
            guard paths.contains(base + "mscorlib.dll"), paths.contains(base + "UnityEngine.CoreModule.dll"),
                  paths.count <= 512, Set(paths.map { $0.lowercased() }).count == paths.count else { return [] }
            return paths.sorted()
        }

        static func supportsManaged(_ json: Data) -> Bool {
            guard json.count <= 256 << 10,
                  let config = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let options = config["runtimeOptions"] as? [String: Any],
                  let tfm = options["tfm"] as? String, ["net8.0", "net9.0", "net10.0", "net11.0"].contains(tfm),
                  let frameworks = options["includedFrameworks"] as? [[String: Any]], frameworks.count == 1,
                  let framework = frameworks.first, framework["name"] as? String == "Microsoft.NETCore.App",
                  let version = framework["version"] as? String else { return false }
            return version.hasPrefix(String(tfm.dropFirst(3)) + ".")
        }

        // Recognize the desktop player's startup menu as data. Never
        // instantiate a class or invoke a selector named by the archive.
        static func isPlayerMenu(_ data: Data) -> Bool {
            guard data.count <= 1 << 20, data.starts(with: "bplist00".utf8),
                  let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  archive["$archiver"] as? String == "NSKeyedArchiver",
                  let top = archive["$top"] as? [String: Any], top["IB.objectdata"] != nil,
                  let items = archive["$objects"] as? [Any], items.count <= 4096 else { return false }
            let strings = Set(items.compactMap { $0 as? String })
            let classes = Set(items.compactMap { ($0 as? [String: Any])?["$classname"] as? String })
            return strings.isSuperset(of: ["PlayerApplication", "PlayerAppDelegate", "delegate",
                                            "m_FullscreenMenuItem", "m_HideMenuItem", "m_QuitMenuItem"]) &&
                classes.isSuperset(of: ["NSIBObjectData", "NSCustomObject", "NSNibOutletConnector", "NSMenuItem"])
        }

        /// Only the data-only native inspector enumerates the transitive images.
        /// Never interpret framework names from the UI or a local JSON sidecar.
        func verify(manifests: [DepotManifest], in directory: URL,
                    inspect: (URL, [String]) throws -> Images) throws -> Verified {
            let root = directory.resolvingSymlinksInPath()
            guard manifests.count == depots.count, Set(manifests.map(\.depotID)).count == depots.count,
                  manifests.allSatisfy({ depots[$0.depotID] == $0.manifestGID && !$0.files.isEmpty }) else {
                throw Failure.source
            }
            let files = try DeckMacFiles(manifests, in: root)
            try files.verifyLinks(in: root)
            let main: URL, prefix: String, program: String
            switch entry {
            case let .application(bundle):
                guard let name = files.application(bundle, in: root),
                      let file = DeckMacBundle.executable(in: root, bundle: name) else { throw Failure.installation }
                main = file
                prefix = name + "/Contents/"
                program = prefix + "MacOS/" + file.lastPathComponent
            case let .standalone(executable):
                guard DeckMacGame.Entry(executable) == entry else { throw Failure.unsupported }
                let matches = manifests.flatMap { manifest in
                    manifest.files.filter { !$0.isDirectory && $0.linkTarget == nil &&
                        !$0.filename.contains("/") && $0.filename.caseInsensitiveCompare(executable) == .orderedSame }
                }
                guard matches.count == 1, let file = matches.first else { throw Failure.undeclared }
                prefix = ""
                program = file.filename
                main = root.appendingPathComponent(program)
            }
            // GuestLink supplies realpath() names. Foundation can spell the
            // same container /var/... while the loader uses /private/var/....
            // Compare in the loader's namespace, then use only manifest keys
            // to open files. Never strip a prefix or follow an unlisted link.
            guard let resolved = realpath(root.path, nil) else { throw Failure.path }
            defer { free(resolved) }
            guard let physical = String(validatingUTF8: resolved) else { throw Failure.path }
            let loaderRoot = physical + "/"
            var index = [String: DepotManifest.FileEntry]()
            for manifest in manifests {
                for file in manifest.files where (prefix.isEmpty || file.filename.hasPrefix(prefix)) && !file.isDirectory && file.linkTarget == nil {
                    guard file.flags & DepotManifest.customExecutableFlag == 0 else { throw Failure.unsupported }
                    guard index.updateValue(file, forKey: file.filename) == nil else { throw Failure.source }
                }
            }
            func check(_ relative: String) throws -> String {
                guard let file = index[relative] else { throw Failure.undeclared }
                return try DeckMacTrial.verify(file, in: root)
            }
            var hashes = [String: String]()
            if !prefix.isEmpty {
                let plist = prefix + "Info.plist"
                hashes[loaderRoot + plist] = try check(plist)
            }
            let executableDigest = try check(program)
            switch DeckMacBundle.architecture(of: main) {
            case .apple: break
            case .intel64: throw Failure.intel64
            case .intel32: throw Failure.intel32
            case .script: throw Failure.script
            case .unknown: throw Failure.architecture
            }
            try Task.checkCancellation()
            // Managed players open their runtime by path after entry. Only
            // plan modules explicitly present in this game's Steam base depots.
            let candidates = prefix.isEmpty ? [] : Self.runtimeFiles(in: index.keys, prefix: prefix)
            guard candidates.count <= 128 else { throw Failure.dependencies }
            let extras = try candidates.filter { path in
                try Task.checkCancellation()
                guard Self.unityModule(String(path.dropFirst(prefix.count))) else { return true }
                let file = root.appendingPathComponent(path)
                guard DeckMacBundle.isRegularFile(file, under: root) else { throw Failure.installation }
                return DeckMacBundle.isArmMacLibrary(file)
            }
            guard extras.count <= 64 else { throw Failure.dependencies }
            let requested = extras.map { loaderRoot + $0 }
            let graph = try inspect(main, requested)
            guard Set(requested).isSubset(of: graph.libraries) else { throw Failure.dependencies }
            guard DeckMacCodeSpace(imageBytes: graph.imageBytes) != nil else { throw Failure.limit }
            guard graph.libraries.count <= 64 else { throw Failure.dependencies }
            let executable = loaderRoot + program
            hashes[executable] = executableDigest
            for file in graph.libraries {
                guard file.hasPrefix(loaderRoot + prefix), hashes[file] == nil,
                      file.utf8.count < PATH_MAX else { throw Failure.path }
                let relative = String(file.dropFirst(loaderRoot.count))
                hashes[file] = try check(relative)
            }
            // Some engines link UnityPlayer directly. extras contains only
            // explicitly requested plug-ins, so classify using the complete
            // graph, after checking every library against the Steam manifest.
            let linked = graph.libraries.map { String($0.dropFirst(loaderRoot.count)) }
            let managed = Self.managedFiles(in: index.keys, libraries: linked, prefix: prefix)
            var assemblies = [String: String]()
            if let config = managed.first(where: { $0.hasSuffix(".runtimeconfig.json") }),
               let file = index[config], file.size <= 256 << 10 {
                var json = Data()
                let digest = try DeckMacTrial.verify(file, in: root) { json.append($0) }
                if Self.supportsManaged(json) {
                    assemblies[loaderRoot + config] = digest
                    var remaining: UInt64 = 384 << 20
                    for name in managed where name != config {
                        try Task.checkCancellation()
                        guard let file = index[name], file.size <= remaining else { throw Failure.dependencies }
                        remaining -= file.size
                        assemblies[loaderRoot + name] = try check(name)
                    }
                }
            }
            if assemblies.isEmpty,
               let framework = Bundle.main.privateFrameworksURL?.appendingPathComponent("libGLaDiOSMono.dylib"),
               FileManager.default.fileExists(atPath: framework.path) {
                let scripts = Self.unityAssemblies(in: index.keys, libraries: linked, prefix: prefix)
                var remaining: UInt64 = 384 << 20
                for name in scripts {
                    try Task.checkCancellation()
                    guard let file = index[name], file.size <= remaining else { throw Failure.dependencies }
                    remaining -= file.size
                    assemblies[loaderRoot + name] = try check(name)
                }
            }
            var usesPlayerMenu = false
            if !prefix.isEmpty && hashes[loaderRoot + prefix + "Frameworks/UnityPlayer.dylib"] != nil {
                // A compiled nib can be a single file or a directory.
                for locale in ["", "Base.lproj/"] {
                    let menu = prefix + "Resources/" + locale + "MainMenu.nib"
                    guard let file = index[menu] ?? index[menu + "/keyedobjects.nib"], file.size <= 1 << 20 else { continue }
                    var data = Data()
                    _ = try DeckMacTrial.verify(file, in: root) { data.append($0) }
                    usesPlayerMenu = Self.isPlayerMenu(data)
                    break
                }
            }
            return Verified(executable: executable, hashes: hashes, imageBytes: graph.imageBytes,
                            supplemental: requested, usesPlayerMenu: usesPlayerMenu, managed: assemblies)
        }
    }

    struct Images: Sendable {
        let imageBytes: Int
        let libraries: [String]
    }

    /// Ephemeral, scoped to a single launch. The runtime rechecks each opened
    /// file before its bytes can be used after the JIT helper returns.
    struct Verified: Sendable {
        let executable: String
        let hashes: [String: String]
        let imageBytes: Int
        let supplemental: [String]
        let usesPlayerMenu: Bool
        let managed: [String: String]
    }

    private static func verify(_ file: DepotManifest.FileEntry, in root: URL,
                               capture: ((Data) -> Void)? = nil) throws -> String {
        let url = root.appendingPathComponent(file.filename)
        guard file.size > 0, file.size <= 2 << 30, !file.chunks.isEmpty else { throw Failure.source }
        guard DeckMacBundle.isRegularFile(url, under: root) else { throw Failure.installation }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.installation }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else { throw Failure.path }
        guard s.st_size == file.size else { throw Failure.integrity }
        var offset: UInt64 = 0
        var digest = SHA256()
        for chunk in file.chunks.sorted(by: { $0.offset < $1.offset }) {
            try Task.checkCancellation()
            let count = Int(chunk.uncompressedSize)
            guard chunk.offset == offset, count > 0, count <= 16 << 20, chunk.sha.count == 20,
                  UInt64(count) <= file.size - offset else { throw Failure.source }
            try autoreleasepool {
                guard let block = try handle.read(upToCount: count), block.count == count,
                      Data(Insecure.SHA1.hash(data: block)) == chunk.sha else { throw Failure.integrity }
                digest.update(data: block)
                capture?(block)
            }
            offset += UInt64(count)
        }
        guard offset == file.size else { throw Failure.source }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A client may request a desktop service on its own startup thread and
/// exit before the main run loop has processed any events. Serialize these
/// numeric hints with first visibility. After the window opens, expose
/// the result only in the on-demand help panel, never as a launch error.
@objc(DeckMacLaunchObservation)
final class DeckMacLaunchObservation: NSObject, @unchecked Sendable {
    private typealias Startup = DeckMacTrial.Startup
    private struct Attempt {
        let record: Startup
        let id: UInt32
        let build: UInt32
    }
    static let shared = DeckMacLaunchObservation()
    private let lock = NSLock()
    private var attempt: Attempt?
    private var visible = false
    private var steamResult: Int32?

    var manualHelp: String? {
        lock.lock()
        defer { lock.unlock() }
        guard visible, let result = steamResult, result != 0 else { return nil }
        let reason = result == 2 ? "游戏未找到桌面 Steam 客户端。" : "游戏的 Steam 组件初始化失败。"
        return reason + "应用内登录可下载游戏，无法提供桌面客户端的全部服务。能进入游戏时可继续单机游玩。若一直停在加载画面，可能需要桌面 Steam 客户端，反复修复文件通常无效。"
    }

    func start(_ record: DeckMacTrial.Startup, id: UInt32, build: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        visible = false
        steamResult = nil
        attempt = Attempt(record: record, id: id, build: build)
    }

    func opened() {
        lock.lock()
        defer { lock.unlock() }
        if attempt != nil { visible = true }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        attempt = nil
        visible = false
        steamResult = nil
    }

    @objc(observeDesktopService:result:)
    static func observe(_ service: Int32, result: Int32) {
        shared.note(service, result: result)
    }

    private func note(_ service: Int32, result: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard let a = attempt else { return }
        if service == 1 && (0...3).contains(result) { steamResult = result }
        guard !visible, let last = a.record.lastIssue(Int(a.id), build: a.build) else { return }
        let next: Startup.Issue
        switch (service, result) {
        // ESteamAPIInitResult. NoSteamClient alone identifies an absent client.
        case (1, 0):
            guard last == .steamInit || last == .steamClient else { return }
            next = .interrupted
        case (1, 2): next = .steamClient
        case (1, 1), (1, 3): next = .steamInit
        case (2, 1): next = .desktopGL
        default: return
        }
        switch last {
        case .interrupted, .unity, .monoLoading, .desktopGL, .steamInit, .steamClient: break
        default: return
        }
        if next != last { a.record.begin(a.id, build: a.build, issue: next) }
    }
}
#endif
