// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// An authorized game port compiled into the signed iOS application.
/// The developer declares an NSObject subclass named @objc(IDeckSteamPort_<appID>).
/// A download cannot register a port or supply a class name.
protocol DeckMacPort: AnyObject {
    static var builds: [DeckMacGame.Build] { get }
    #if canImport(UIKit)
    @MainActor static func player(install: URL, build: DeckMacGame.Build) throws -> UIViewController
    #endif
}

enum DeckMacPorts {
    static func port(_ id: UInt32) -> DeckMacPort.Type? {
        NSClassFromString("IDeckSteamPort_\(id)") as? DeckMacPort.Type
    }

    static func builds(_ id: UInt32) -> [DeckMacGame.Build] {
        var result = port(id)?.builds ?? []
        if let jit = DeckMacJIT(rawValue: id) { result.append(jit.build) }
        return result
    }

    static func supported(_ info: SteamAppInfo) -> [DeckMacGame.Build] {
        info.deckArmMac ? builds(info.appID) : []
    }

    /// Run during the install scan, off the UI thread. A public build can
    /// contain both platforms, so matching only the build number is unsafe.
    static func matches(_ state: SteamValue, appID: Int, folder: String) -> Bool {
        guard let id = UInt32(exactly: appID) else { return false }
        return DeckMacInstall.installedBuild(state, folder: folder, supported: builds(id)) != nil
    }
}

#if canImport(UIKit)
extension DeckMacPorts {
    @MainActor static func installed(_ game: DockGame, owned: SteamOwnedGame?) -> Bool {
        if game.deckMac || game.deckMacReady { return true }
        // Valve's Mac client has no GLaDiOS tag. Use only Mac-specific depot
        // IDs, never a shared data depot, to recognize an imported install.
        guard let ids = owned?.deckMacDepots, !ids.isEmpty else { return false }
        return !game.deckDepotIDs.isDisjoint(with: ids)
    }

    @MainActor static func canInstall(_ game: SteamOwnedGame?) -> Bool {
        game?.deckMacOffer != nil
    }

    @MainActor private static func locked(_ game: SteamOwnedGame, id: UInt32) -> DeckMacGame.Platform? {
        if let existing = SteamGamesModel.shared.games.first(where: { $0.id == game.id }) {
            return installed(existing, owned: game) ? .macos : .windows
        }
        return DeckMacInstall.pending(id, steamApps: SteamOwnedLibrary.shared.steamApps(for: game.id))
    }

    @MainActor static func setEdition(_ value: String, appID: Int) {
        let demand = value == DeckMacPacks.edition
        let automatic = value == DeckMacInstall.automatic
        guard let id = UInt32(exactly: appID),
              demand || automatic || DeckMacGame.Platform(rawValue: value) != nil else { return }
        let account = SteamOwnedLibrary.shared
        guard let game = account.game(appID), game.deckMacOffer?.hasWindows == true,
              account.downloads[appID] == nil, locked(game, id: id) == nil else { return }
        if id == DeckMacPacks.build.appID {
            guard !demand || (DeckMacStorage.offered(game) && account.branchToDownload(appID) == SteamAppInfo.publicBranch)
            else { return }
            DeckMacStorage.preferOnDemand(demand)
        } else if demand { return }
        DeckMacInstall.preferWindows(automatic ? nil : value == "windows", for: id)
        account.dlc.load(appID, force: true)
    }

    @MainActor private static func onDemand(_ game: SteamOwnedGame) -> Bool {
        guard DeckMacStorage.offered(game) else { return false }
        let account = SteamOwnedLibrary.shared
        return account.branchToDownload(game.id) == SteamAppInfo.publicBranch &&
            (try? DeckMacStorage.choice(in: account.steamApps(for: game.id))) == true
    }

    @MainActor private static func method(_ game: SteamOwnedGame, id: UInt32) -> String? {
        guard let build = game.deckPort, build.valid, build.appID == id, Int(build.buildID) == game.buildID,
              SteamOwnedLibrary.shared.branchToDownload(game.id) == SteamAppInfo.publicBranch else { return nil }
        if port(id)?.builds.contains(build) == true { return "内置 iOS 移植" }
        return DeckMacJIT.profile(build) == nil ? nil : "内置 Mac 运行环境（需要 JIT，实验性）"
    }

    private static let trialNote = "可在本机尝试运行。需要 ARM64 程序、Steam 登录和 JIT，部分游戏可能无法启动。"

    @MainActor private static func selection(_ game: SteamOwnedGame, _ offer: DeckMacOffer,
                                             _ id: UInt32) -> DeckMacInstall.Selection {
        let branch = SteamOwnedLibrary.shared.branchToDownload(game.id)
        let build = branch == SteamAppInfo.publicBranch ? UInt32(exactly: game.buildID) ?? 0 : 0
        // Old catalogs of a known Apple Silicon build can still render
        // their existing choice while Steam refreshes in the background.
        return .init(id: id, build: build, windows: offer.hasWindows,
                     cpu: offer.cpu ?? (method(game, id: id) != nil ? .appleSilicon : nil))
    }

    @MainActor static func downloadInfo(_ original: SteamOwnedGame, into details: inout BCDGameDetails) -> SteamOwnedGame {
        guard let offer = original.deckMacOffer, let id = UInt32(exactly: original.id) else { return original }
        let choice = selection(original, offer, id)
        let active = locked(original, id: id)
        let mac = (active ?? choice.platform) == .macos
        details.deckMacInstall = mac
        let demand = mac && onDemand(original)
        let version = mac ? "Mac 版" : "Windows 版"
        let automatic = choice.explicit == nil && !demand && offer.hasWindows
        let explanation = choice.reason
        let selected = (automatic ? "已自动选择" : "将下载") + version + "。"
        let alternative = offer.hasWindows ? "建议改用 Windows 版。" : ""
        if active == nil {
            if demand {
                details.installWarning = "已选择 Mac 版按需下载。需要 JIT 和联网，请额外预留 4 GiB。游玩时会继续下载并缓存资源，最多约 150 GB。"
            } else if !mac {
                details.installWarning = selected + explanation
            } else if choice.incompatible {
                details.installWarning = selected + explanation + alternative
            } else if let method = method(original, id: id) {
                details.installWarning = selected + explanation + "使用" + method + "启动。"
            } else {
                let needs = choice.recommended == .macos && offer.hasWindows ?
                    "启动仍需 Steam 登录和 JIT，部分游戏可能无法运行。" : trialNote
                details.installWarning = selected + explanation + needs
            }
        }
        guard mac else { return original }
        var game = original
        game.installBytes = offer.install > 0 ? offer.install : nil
        game.downloadBytes = offer.download > 0 ? offer.download : nil
        game.depotLanguages = offer.languages
        if demand {
            game.installBytes = offer.install > DeckMacPacks.bytes ? offer.install - DeckMacPacks.bytes + DeckMacPacks.estimatedCache : nil
            game.downloadBytes = nil
        }
        return game
    }

    @MainActor static func versionRow(_ game: SteamOwnedGame) -> BCDGameSetting? {
        guard let offer = game.deckMacOffer, let id = UInt32(exactly: game.id) else { return nil }
        let choice = selection(game, offer, id)
        let transfer = SteamOwnedLibrary.shared.downloads[game.id] != nil
        let active = locked(game, id: id)
        if active != nil || transfer {
            let mac = (active ?? choice.platform) == .macos
            let version = mac ? (onDemand(game) ? "Mac 版（按需下载）" : "Mac 版") : "Windows 版"
            let note: String
            if !offer.hasWindows {
                note = "当前没有可下载的 Windows 版。"
            } else if let installed = SteamGamesModel.shared.games.first(where: { $0.id == game.id }) {
                if transfer {
                    note = "更新和修复会保留当前版本。请等任务结束后再更换版本。"
                } else if SteamInstallPaths.isManaged(library: installed.library) {
                    let other = mac ? "Windows 版" : "Mac 版"
                    note = "如需改用\(other)，请先备份存档，在「游戏选项」底部卸载这款游戏，再回到详情页选择版本。"
                } else {
                    note = "此安装由外部游戏库管理。选择其他版本前，请先在原游戏库中处理现有安装。"
                }
            } else {
                note = "暂停或续传会保留当前版本。要换版本，请先点「停止下载」，再重新选择。停止会清除已下载的部分。"
            }
            return BCDGameSetting(id: "edition", title: "游戏版本", kind: .info, value: version, note: note)
        }
        guard offer.hasWindows else {
            return BCDGameSetting(id: "edition", title: "游戏版本", kind: .info, value: "Mac 版",
                                  note: "当前没有可下载的 Windows 版。")
        }
        let recommended = choice.recommended == .macos ? "Mac 版" : "Windows 版"
        var choices = [BCDGameChoice(value: DeckMacInstall.automatic, label: "自动选择（\(recommended)）"),
                       BCDGameChoice(value: "macos", label: "Mac 版")]
        var note = method(game, id: id).map { "Mac 版使用\($0)。" } ?? trialNote
        if DeckMacStorage.offered(game), SteamOwnedLibrary.shared.branchToDownload(game.id) == SteamAppInfo.publicBranch {
            choices[1] = BCDGameChoice(value: "macos", label: "Mac 版（完整下载）")
            choices.append(BCDGameChoice(value: DeckMacPacks.edition, label: "Mac 版（按需下载）"))
            note = "两种 Mac 版都需要 JIT。按需下载仅限本机存储，请额外预留 4 GiB。游玩时需联网，建议使用无线局域网。"
        }
        choices.append(BCDGameChoice(value: "windows", label: "Windows 版"))
        let value = onDemand(game) && choice.platform == .macos ? DeckMacPacks.edition :
            choice.explicit?.rawValue ?? DeckMacInstall.automatic
        return BCDGameSetting(id: "edition", title: "游戏版本", kind: .choice(choices),
            value: value, defaultValue: DeckMacInstall.automatic,
            note: choice.reason + "建议选择\(recommended)。" +
                (choice.incompatible ? "" : note) + "选择仅对这款游戏生效。")
    }

    @MainActor static func details(_ game: DockGame, bytes: Int64?, into details: inout BCDGameDetails) {
        let account = SteamOwnedLibrary.shared
        let owned = account.game(game.id)
        let eligible = canInstall(owned)
        details.sizeOnDisk = bytes
        details.deckMacInstall = true
        details.program = "Mac 版"
        let profile = UInt32(exactly: game.id).flatMap(DeckMacJIT.init(rawValue:))
        // A profile selects optimisations. The live install and signed-in
        // product determine compatibility when the player starts the game.
        details.deckMacAttempt = !game.deckMacReady
        if !account.signedIn || owned == nil {
            details.blockers = [signIn]
        } else if details.deckMacAttempt {
            details.program = "Mac 版 · 尝试运行"
            let issue = DeckMacTrial.Startup.current.lastIssue(game.id, build: game.deckMacBuildID)
            if let reason = game.deckMacArchitecture?.reason ?? issue?.note {
                let alternative = owned?.deckMacOffer?.hasWindows == true &&
                    SteamInstallPaths.isManaged(library: game.library)
                details.storeNote = reason + (alternative ? "想试 Windows 版，请点「如何切换版本」。" : "")
            } else {
                details.storeNote = trialNote + "展开游戏上方的悬浮栏，点四格图标切换布局，点圆圈内的 i 查看运行帮助。"
            }
        } else if profile != nil {
            details.program = "Mac 版 · JIT"
            details.storeNote = "使用内置 Mac 运行环境（实验性）。点开始游戏时自动请求 JIT。"
            if game.deckMacOnDemand {
                details.program = "Mac 版 · 按需下载 · JIT"
                details.storeNote = "Mac 版 · 按需下载 · 需要 JIT。游玩时会从 Steam 下载并缓存资源，请保持联网并预留空间。"
            }
        } else {
            details.storeNote = "使用 Mac 版资源和 iOS 原生移植，无需开启 JIT。"
        }
        if SteamInstallPaths.isManaged(library: game.library), account.downloads[game.id] == nil {
            details.canRepair = SteamOwnedLibrary.enabled && eligible && account.signedIn
            details.removal = .uninstall(frees: bytes)
        }
    }

    /// Called before either Windows launch path performs Steam or JIT setup.
    /// Once the install is identified as Mac, even a failed start is handled
    /// here. Its directory must never be passed to the Windows client.
    @MainActor static func handle(_ game: DockGame, launch: (DeckMacPlayer.Install) -> Void) -> Bool {
        guard installed(game, owned: SteamOwnedLibrary.shared.game(game.id)) else { return false }
        start(game, launch: launch)
        return true
    }

    private static let signIn = "请登录拥有这款游戏的 Steam 账号并刷新游戏库。"

    enum Match: Equatable, Sendable {
        case supported(DeckMacGame.Build)
        case trial(DeckMacTrial.Record)

        var appID: UInt32 {
            switch self {
            case .supported(let build): build.appID
            case .trial(let record): record.appID
            }
        }
        var buildID: UInt32 {
            switch self {
            case .supported(let build): build.buildID
            case .trial(let record): record.buildID
            }
        }
        var profile: DeckMacJIT? {
            guard case .supported(let build) = self else { return nil }
            return DeckMacJIT.profile(build)
        }
    }

    @MainActor static func resolve(_ game: DockGame) throws -> (URL, Match, SteamOwnedGame) {
        let account = SteamOwnedLibrary.shared
        guard game.installed, account.downloads[game.id] == nil, GameMover.shared.moving == nil else {
            throw SteamFileError.invalid("请等待安装、移动或更新完成后再开始游戏。")
        }
        guard account.signedIn, let owned = account.game(game.id) else {
            throw SteamFileError.invalid(signIn)
        }
        guard !game.customExecutables, let id = UInt32(exactly: game.id) else {
            throw DeckMacTrial.Failure.unsupported
        }
        let apps = try ExternalDrives.nativeURL(game.library)
        guard DeckMacInstall.pending(id, steamApps: apps) == nil else {
            throw SteamFileError.invalid("游戏文件还没有更新完成，请先继续下载或校验文件。")
        }
        guard let record = SteamInstallFiles.record(appID: game.id, steamApps: apps) else {
            throw DeckMacTrial.Failure.installation
        }
        guard try DeckMacStorage.existing(record) == game.deckMacOnDemand else { throw DeckMacStorage.invalid }
        let match: Match
        if let build = DeckMacInstall.installedBuild(record, folder: game.installDir, supported: builds(id)) {
            match = .supported(build)
        } else if !game.deckMacOnDemand,
                  let trial = DeckMacTrial.Record(record, appID: id, folder: game.installDir,
                                                  macDepots: owned.deckMacDepots ?? []) {
            match = .trial(trial)
        } else {
            throw DeckMacTrial.Failure.installation
        }
        guard !game.deckMacOnDemand || (match == .supported(DeckMacPacks.build) && game.library == SteamInstallPaths.libraryRelative)
        else { throw DeckMacStorage.invalid }
        let root = try ExternalDrives.nativeURL(game.library + "/common/" + game.installDir)
        try DeckMacFiles.checkRoot(root)
        if case .supported(let build) = match { try DeckMacInstall.validate(build, at: root) }
        return (root, match, owned)
    }

    @MainActor private static func start(_ game: DockGame, launch: (DeckMacPlayer.Install) -> Void) {
        let library = LibraryModel.shared
        guard library.current == nil, !library.launching, !DeckMacPlayer.busy else { return }
        do {
            let (root, match, owned) = try resolve(game)
            guard case .supported(let build) = match, let port = port(build.appID), port.builds.contains(build) else {
                guard let owner = SteamOwnedLibrary.shared.deckMacOwner else { throw SteamFileError.invalid(signIn) }
                launch(.init(match: match, owner: owner, root: root, entry: library.steamEntry(game, title: owned.catalogName),
                             onDemand: game.deckMacOnDemand))
                return
            }
            guard let scene = UIApplication.shared.bcdAppScenes.first(where: { $0.activationState == .foregroundActive }),
                  let presenter = scene.keyWindow?.rootViewController, presenter.presentedViewController == nil else {
                throw SteamFileError.invalid("请返回游戏库后再开始游戏。")
            }
            let player = try port.player(install: root, build: build)
            let host = UINavigationController(rootViewController: player)
            host.modalPresentationStyle = .fullScreen
            player.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction {
                [weak host] _ in host?.dismiss(animated: true)
            })
            presenter.present(host, animated: true) {
                var played = library.steamEntry(game, title: owned.catalogName)
                played.lastPlayed = Date()
                library.save(played)
            }
        } catch {
            library.error = error.localizedDescription
        }
    }
}
#endif
#endif
