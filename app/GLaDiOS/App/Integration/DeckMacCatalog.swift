// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// A download plan is a snapshot of Steam's current product data. It grants
/// no permission to run code. A port, when present, is checked separately.
struct DeckMacChannel: Equatable {
    let appID: UInt32
    let buildID: UInt32
    let branch: String
    let manifests: [UInt32: UInt64]
    let bundles: [String]
    var macBase: Set<UInt32> = []

    // Steam can advertise mutually exclusive Mac depots for different
    // editions. Only the downloader's explicit license exclusions can be
    // omitted. Never drop a shared dependency, a language pack, the last
    // Mac base, or anything required for a dedicated build.
    func accepts(_ plans: [(UInt32, UInt64)], excluding refused: Set<UInt32>, pinned: Bool) -> Bool {
        var selected = [UInt32: UInt64]()
        for (id, gid) in plans where manifests[id] != nil {
            guard manifests[id] == gid, !refused.contains(id),
                  selected.updateValue(gid, forKey: id) == nil else { return false }
        }
        let missing = Set(manifests.keys).subtracting(selected.keys)
        if missing.isEmpty { return !selected.isEmpty }
        return !pinned && missing.isSubset(of: refused) && missing.isSubset(of: macBase) &&
            !macBase.isDisjoint(with: selected.keys)
    }
}

/// Keep the platform hint with the alternate estimate and the Windows language map
/// intact for existing installations, even after changing a preference.
struct DeckMacOffer: Codable, Hashable, Sendable {
    let hasWindows: Bool
    let download: UInt64
    let install: UInt64
    let languages: [String]
    // Missing in old catalogs. A missing Steam badge is not proof of Intel.
    let cpu: CPU?

    enum CPU: String, Codable, Sendable {
        case appleSilicon, only32, unspecified
    }

    init?(_ info: SteamAppInfo) {
        guard info.deckOffersMac else { return nil }
        let product = info.deckMacProduct
        hasWindows = info.installableOnWindows
        cpu = info.deckMacCPU
        download = product.downloadSize(for: "macos")
        install = product.installSize(for: "macos")
        languages = Set(product.depots.map { $0.language.lowercased() }.filter { !$0.isEmpty }).sorted()
    }
}

extension SteamAppInfo {
    /// A desktop listing alone also covers Intel games and launchers. A single
    /// ordinary entry can be checked against a freshly authorized depot. Some
    /// universal games do not advertise the Apple Silicon flag, so the Mach-O
    /// header, not the store's CPU label, decides after installation.
    var deckTrialEntry: DeckMacGame.Entry? {
        guard appID > 0, branch == Self.publicBranch, branchBuildID > 0,
              deckOffersMac,
              deckMacBase.allSatisfy({ $0.fromApp == nil && !$0.isSharedInstall }),
              deckMacBase.contains(where: { $0.language.isEmpty }) else { return nil }
        let options = launches.filter { $0.deckMacLauncher(Self.publicBranch) }
        let current = options.filter { $0.osarch.isEmpty || $0.osarch == "64" }
        // An old 32-bit listing can still be inspected. Never use bitness
        // as permission to execute. The loader requires a macOS ARM64 image.
        let selected = current.isEmpty ? options.filter { $0.osarch == "32" } : current
        let entries = Set(selected.compactMap { DeckMacGame.Entry($0.executable) })
        return entries.count == 1 ? entries.first : nil
    }

    /// OS and bitness are separate from Apple's CPU flag. In particular,
    /// both 2077 and BG3 publish Mac launch entries with no osarch field.
    var deckArmMac: Bool {
        DeckMacGame.advertisesArm(os: oslist, extended: deckOSExtended) &&
        launches.contains { $0.deckMacBundle != nil }
    }

    var deckMacCPU: DeckMacOffer.CPU {
        let entries = launches.filter { $0.deckMacLauncher(branch) }
        let base = deckMacBase.filter { $0.language.isEmpty && $0.deckMacOnly }
        if (!entries.isEmpty && entries.allSatisfy { $0.osarch == "32" }) ||
            (!base.isEmpty && base.allSatisfy { $0.osarch == "32" }) { return .only32 }
        return DeckMacGame.advertisesArm(os: oslist, extended: deckOSExtended) ? .appleSilicon : .unspecified
    }

    var deckMacDepotIDs: [Int] {
        depots.filter { $0.deckMacOnly }.map { Int($0.depotID) }.sorted()
    }

    /// Apple's CPU flag describes an executable, not which OS to download.
    /// Steam can publish Intel, universal, and ARM binaries on the same
    /// macOS channel. Shared content by itself is not evidence of a Mac game.
    var deckOffersMac: Bool {
        guard type.isPlayable, appID > 0, oslist.isEmpty || DeckMacGame.lists(oslist, "macos") else { return false }
        let base = deckMacBase
        guard base.contains(where: { $0.language.isEmpty }) else { return false }
        if base.contains(where: { $0.deckMacOnly && $0.language.isEmpty }) { return true }
        if launches.contains(where: { $0.deckMacLauncher(branch) }) { return true }
        // Some developers publish a single depot and omit config.oslist
        // entirely on a Mac-only game.
        return DeckMacGame.lists(oslist, "macos") && !supportsWindows && !DeckMacGame.lists(oslist, "linux")
    }

    var deckMacChannel: DeckMacChannel? {
        guard deckOffersMac else { return nil }
        let product = deckMacProduct
        let selected = product.installDepots(os: "macos")
        let bundles = launches.compactMap { $0.deckMacApp(branch) }
        guard selected.contains(where: { $0.language.isEmpty }) else { return nil }
        if deckMacBase.contains(where: { $0.deckMacOnly && $0.language.isEmpty }),
           !selected.contains(where: { $0.deckMacOnly && $0.language.isEmpty }) { return nil }
        // Never silently omit an unresolved shared dependency.
        guard !deckMacBase.contains(where: {
            $0.fromApp != nil && $0.manifestID(branch) == nil &&
                ($0.language.isEmpty || $0.language.caseInsensitiveCompare(product.depotLanguage) == .orderedSame)
        }) else { return nil }
        var manifests = [UInt32: UInt64]()
        for depot in selected {
            guard depot.depotID > 0, let gid = depot.manifestID(branch), gid > 0,
                  manifests.updateValue(gid, forKey: depot.depotID) == nil else { return nil }
        }
        return DeckMacChannel(appID: appID, buildID: branchBuildID, branch: branch,
                              manifests: manifests, bundles: bundles,
                              macBase: Set(selected.filter { $0.deckMacOnly && $0.language.isEmpty &&
                                  $0.fromApp == nil && !$0.isSharedInstall }.map(\.depotID)))
    }

    private var deckMacBase: [DepotInfo] {
        let base = depots.filter {
            ($0.oslist.isEmpty || DeckMacGame.lists($0.oslist, "macos")) &&
            $0.dlcAppID == nil && !$0.lowViolence && !$0.isProvidedRedistributable
        }
        // Older Intel-only titles can have 32-bit content. A stray 32-bit
        // language pack must not switch the architecture of the whole game.
        let use32 = !base.contains { $0.osarch == "64" } &&
            base.contains { $0.osarch == "32" && $0.language.isEmpty }
        return base.filter { $0.osarch.isEmpty || $0.osarch == (use32 ? "32" : "64") }
    }

    /// Make Steam's language fallback and size estimates consider only the
    /// Mac base game. The requested language may exist on Windows alone.
    var deckMacProduct: SteamAppInfo {
        var product = self
        product.depots = deckMacBase.filter { $0.manifestID(branch) != nil }
        return product
    }

    var deckMacWithDLC: SteamAppInfo {
        var product = deckMacProduct
        product.depots += depots.filter {
            $0.dlcAppID != nil && ($0.oslist.isEmpty || DeckMacGame.lists($0.oslist, "macos"))
        }
        return product
    }

    /// Use the actual language and branch selection. A shared launcher
    /// or an unknown public manifest is not a match.
    func deckMacBuild(_ supported: [DeckMacGame.Build]) -> DeckMacGame.Build? {
        guard !supported.isEmpty, deckArmMac, type.isPlayable, branch == Self.publicBranch else { return nil }
        // A reference to another product can lack a local manifest. Check
        // before dropping such depots from the downloadable selection.
        guard deckMacBase.allSatisfy({ $0.fromApp == nil && !$0.isSharedInstall }) else { return nil }
        let selected = deckMacProduct.installDepots(os: "macos")
        return supported.first { build in
            build.valid && build.appID == appID && build.buildID == branchBuildID &&
            launches.contains { $0.deckMacBundle == build.bundle } &&
            selected.contains { $0.deckMacOnly && $0.osarch != "32" && $0.depotID == build.depotID &&
                $0.publicManifestID == build.manifestID } &&
            (DeckMacJIT.profile(build)?.additionalDepots ?? [:]).allSatisfy { id, gid in
                selected.contains { $0.deckMacOnly && $0.depotID == id && $0.publicManifestID == gid }
            }
        }
    }
}

private extension SteamAppInfo.DepotInfo {
    var deckMacOnly: Bool {
        dlcAppID == nil && DeckMacGame.lists(oslist, "macos") && !DeckMacGame.lists(oslist, "windows")
    }
}

private extension SteamLaunchOption {
    func deckMacLauncher(_ branch: String) -> Bool {
        guard DeckMacGame.lists(oslist, "macos"), requiredDLC?.isEmpty != false,
              betaKey.isEmpty || betaKey == SteamAppInfo.publicBranch || betaKey == branch,
              ["", "default", "none"].contains(type.lowercased()) else { return false }
        if DeckMacGame.Entry(executable) != nil { return true }
        let name = executable.replacingOccurrences(of: "\\", with: "/")
        return !name.lowercased().hasSuffix(".exe") && !name.contains(":") &&
            !name.unicodeScalars.contains(where: { $0.value < 32 }) &&
            !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                $0.isEmpty || $0 == "." || $0 == ".."
            })
    }

    func deckMacApp(_ branch: String) -> String? {
        deckMacLauncher(branch) ? DeckMacGame.bundle(executable) : nil
    }

    var deckMacBundle: String? {
        guard osarch.isEmpty || osarch == "64" else { return nil }
        return deckMacApp(SteamAppInfo.publicBranch)
    }
}

enum DeckMacInstall {
    static let marker = "ideck-macos"
    static let incomplete = "Steam 的 Mac 内容清单不完整或已变化，请刷新游戏库后重试。已保留原有文件。"

    static let automatic = "auto"

    // A retained true from older versions means Windows. A stored false
    // explicitly chooses Mac even if Steam does not publish a CPU badge.
    static func windowsRequested(_ id: UInt32, defaults: UserDefaults = .standard) -> Bool? {
        defaults.object(forKey: "ideck.steam.windows.\(id)") as? Bool
    }

    static func preferWindows(_ windows: Bool?, for id: UInt32, defaults: UserDefaults = .standard) {
        let key = "ideck.steam.windows.\(id)"
        if let windows { defaults.set(windows, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// An observation is a download hint, never a permission to load code.
    /// Keep one public build per game. A new build must be assessed afresh.
    static func remember(_ architecture: DeckMacBundle.Architecture?, id: UInt32, build: UInt32,
                         defaults: UserDefaults = .standard) {
        guard id > 0, build > 0, let architecture, architecture != .unknown else { return }
        let key = "gladios.steam.macCPU.\(id)"
        let value = "\(build).\(architecture.rawValue)"
        if defaults.string(forKey: key) != value { defaults.set(value, forKey: key) }
    }

    static func scan(_ state: SteamValue, in directory: URL) -> DeckMacBundle.Architecture? {
        let architecture = DeckMacBundle.installedArchitecture(in: directory)
        if let id = state["appid"]?.string.flatMap(UInt32.init),
           let build = state["buildid"]?.string.flatMap(UInt32.init),
           state["StateFlags"]?.string == "4", state["iDeckPlatform"]?.string == "macos",
           state["CheckGuid"]?.fields.isEmpty != false, SteamInstallFiles.betaKey(in: state) == nil {
            remember(architecture, id: id, build: build)
        }
        return architecture
    }

    static func observed(_ id: UInt32, build: UInt32, defaults: UserDefaults = .standard) -> DeckMacBundle.Architecture? {
        let prefix = "\(build)."
        guard build > 0, let stored = defaults.string(forKey: "gladios.steam.macCPU.\(id)"),
              stored.hasPrefix(prefix) else { return nil }
        return DeckMacBundle.Architecture(rawValue: String(stored.dropFirst(prefix.count)))
    }

    struct Selection {
        let recommended: DeckMacGame.Platform
        let explicit: DeckMacGame.Platform?
        let reason: String
        let incompatible: Bool
        var platform: DeckMacGame.Platform { explicit ?? recommended }

        init(id: UInt32, build: UInt32, windows: Bool, cpu: DeckMacOffer.CPU?,
             defaults: UserDefaults = .standard) {
            let observed = DeckMacInstall.observed(id, build: build, defaults: defaults)
            explicit = windows ? windowsRequested(id, defaults: defaults).map { $0 ? .windows : .macos } : nil
            let arm: Bool
            incompatible = observed?.reason != nil || (observed == nil && cpu == .only32)
            switch observed {
            case .apple:
                arm = true
                reason = "已检测到 Mac 启动程序包含 ARM64 版本。"
            case .intel64:
                arm = false
                reason = "Steam 指定的 Mac 启动程序仅支持 Intel（x86_64），本机需要 ARM64。"
            case .intel32:
                arm = false
                reason = "Steam 指定的 Mac 启动程序仅支持 32 位 Intel（i386），本机需要 ARM64。"
            case .script:
                arm = false
                reason = "Mac 版使用桌面启动脚本，本机暂不支持。"
            case .unknown, nil:
                arm = cpu == .appleSilicon
                switch cpu {
                case .appleSilicon: reason = "Steam 标明 Mac 版支持 Apple 芯片。"
                case .only32: reason = "Steam 只列出 32 位 Mac 版，本机需要 ARM64 程序。"
                case .unspecified: reason = "Steam 未标明 Mac 版是否支持 Apple 芯片。"
                case nil: reason = "本机还没有 Mac 版的架构信息，可下拉刷新游戏库。"
                }
            }
            recommended = !windows || arm ? .macos : .windows
        }
    }

    private static func fresh(_ info: SteamAppInfo, defaults: UserDefaults) -> DeckMacGame.Platform {
        guard info.deckOffersMac else { return .windows }
        return Selection(id: info.appID, build: info.branch == SteamAppInfo.publicBranch ? info.buildID : 0,
                         windows: info.installableOnWindows, cpu: info.deckMacCPU, defaults: defaults).platform
    }

    static func isMac(_ state: SteamValue, macDepots: [Int]) -> Bool {
        if state["iDeckPlatform"]?.string == "macos" { return true }
        // Also recognize existing Steam Mac libraries with no GLaDiOS fields.
        return macDepots.contains { state["InstalledDepots"]?[String($0)] != nil }
    }

    static func installedBuild(_ state: SteamValue, folder: String, supported: [DeckMacGame.Build]) -> DeckMacGame.Build? {
        guard state["installdir"]?.string == folder,
              let flags = state["StateFlags"]?.string.flatMap(UInt32.init), flags & 4 != 0,
              state["CheckGuid"]?.fields.isEmpty != false,
              SteamInstallFiles.betaKey(in: state) == nil else { return nil }
        func has(_ id: UInt32, _ gid: UInt64) -> Bool {
            state["InstalledDepots"]?[String(id)]?["manifest"]?.string == String(gid)
        }
        return supported.first { build in
            guard build.valid, state["appid"]?.string == String(build.appID),
                  state["buildid"]?.string == String(build.buildID), has(build.depotID, build.manifestID)
            else { return false }
            guard let jit = DeckMacJIT.profile(build) else { return true }
            return flags == 4 && jit.additionalDepots.allSatisfy { has($0.key, $0.value) }
        }
    }

    @MainActor static func pending(_ id: UInt32, steamApps: URL) -> DeckMacGame.Platform? {
        let tag = steamApps.appendingPathComponent("downloading/\(id)/\(marker)")
        if FileManager.default.fileExists(atPath: tag.path) { return .macos }
        return DepotDownloader.hasPartialDownload(appID: id, steamApps: steamApps) ? .windows : nil
    }

    /// Resolve shared content for the same platform we intend to install.
    /// At this stage the other app's manifest may not have been fetched yet.
    @MainActor static func preferred(_ info: SteamAppInfo, steamApps: URL,
                                     defaults: UserDefaults = .standard) -> DeckMacGame.Platform {
        if let record = SteamInstallFiles.record(appID: Int(info.appID), steamApps: steamApps) {
            return isMac(record, macDepots: info.deckMacDepotIDs) ? .macos : .windows
        }
        if let transfer = pending(info.appID, steamApps: steamApps) { return transfer }
        return fresh(info, defaults: defaults)
    }

    @MainActor static func choose(_ info: SteamAppInfo, steamApps: URL,
                                  defaults: UserDefaults = .standard) throws -> DeckMacChannel? {
        let id = Int(info.appID)
        let record = SteamInstallFiles.record(appID: id, steamApps: steamApps)
        let partial = pending(info.appID, steamApps: steamApps)
        let fm = FileManager.default
        if fm.fileExists(atPath: steamApps.appendingPathComponent("appmanifest_\(id).acf").path),
           record?["installdir"]?.string?.isEmpty != false {
            throw SteamFileError.invalid("无法识别原安装版本，请先检查 Steam 的安装记录。")
        }
        let installed: DeckMacGame.Platform? = record.map {
            isMac($0, macDepots: info.deckMacDepotIDs) ? .macos : .windows
        }
        let mac = info.deckMacChannel
        // An imported folder can outlive the original client's ACF. Do not
        // choose a new platform over files whose origin we cannot verify.
        if installed == nil, partial == nil {
            let name = SteamInstallFiles.safeFolderName(info.installDir.isEmpty ? "app_\(id)" : info.installDir)
            let folder = steamApps.appendingPathComponent("common").appendingPathComponent(name)
            if fm.fileExists(atPath: folder.path) {
                let files = try fm.contentsOfDirectory(atPath: folder.path)
                if (info.deckOffersMac && files.contains(where: { !$0.hasPrefix(".") })) ||
                    files.contains(where: { $0.lowercased().hasSuffix(".app") }) {
                    throw SteamFileError.invalid("已找到游戏文件，但缺少 Steam 安装记录。请恢复安装记录或选择其他游戏库。")
                }
            }
        }
        let windows = fresh(info, defaults: defaults) == .windows && info.installableOnWindows
        if installed == nil, partial == nil, info.deckOffersMac, mac == nil, !windows {
            throw SteamFileError.invalid(incomplete)
        }
        let choice = DeckMacGame.select(installed: installed, partial: partial,
                                        macReady: mac != nil, windowsAvailable: info.installableOnWindows,
                                        windowsRequested: windows)
        switch choice {
        case .windows: return nil
        case .macos: return mac
        case nil: throw SteamFileError.invalid(incomplete)
        }
    }

    static func validate(_ channel: DeckMacChannel, at folder: URL, files: DeckMacFiles?) throws {
        // Some games use a launcher script rather than a bundle. In that case
        // rely on the complete manifest set, never execute the launcher here.
        guard channel.bundles.isEmpty || channel.bundles.contains(where: {
            files?.containsApplication($0, in: folder) == true
        }) else { throw SteamFileError.invalid("Mac 游戏程序不完整，请校验游戏文件。") }
    }

    static func validate(_ build: DeckMacGame.Build, at folder: URL) throws {
        guard build.valid, let file = DeckMacBundle.executable(in: folder, bundle: build.bundle),
              DeckMacBundle.isArmMacExecutable(file) else {
            throw SteamFileError.invalid("未找到匹配的 Apple 芯片 Mac 游戏程序，请校验游戏文件。")
        }
    }
}
#endif
