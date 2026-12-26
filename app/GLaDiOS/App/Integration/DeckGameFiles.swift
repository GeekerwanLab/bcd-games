// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

@MainActor
enum DeckGameFiles {
    static func canOpen(_ game: BCDGame, model: BCDGamePageModel) -> Bool {
        game.state.isInstalled && !game.isWindowsDesktop && !model.details.deckMacInstall
    }

    static func open(_ game: BCDGame) throws -> DeckFileRoot {
        #if IDECK_PREVIEW
        let documents = URL.documentsDirectory
        let folder = documents.appendingPathComponent("Preview")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try DeckFileRoot(base: documents, relative: DeckFilePath("Preview"), windows: "C:\\Games\\演示游戏")
        #else
        return try resolve(game.id).root
        #endif
    }

    static func validate(_ id: String, _ root: DeckFileRoot) throws {
        #if !IDECK_PREVIEW
        let fresh = try resolve(id).root
        guard root.matches(fresh) else { throw DeckFileError.changed }
        #endif
    }

    static func submit(_ request: DeckToolRun) {
        #if !IDECK_PREVIEW
        BCDLiveStore.shared.startFileTool(request)
        #endif
    }

    #if !IDECK_PREVIEW
    static let launches = PassthroughSubject<DeckToolRun,Never>()

    static func resolve(_ id: String) throws -> (owner: LibraryEntry, root: DeckFileRoot) {
        let library = LibraryModel.shared
        let store = BCDLiveStore.shared.store
        guard library.current == nil, !library.launching, library.startingJIT == nil,
              !DeckPartnerInstaller.shared.busy, !DeckMacPlayer.busy, wine_process_is_running() == 0,
              wineserver_is_running() == 0, !store.downloads.contains(where: { $0.id == id }) else {
            throw DeckFileError.busy
        }
        guard let game = store.games.first(where: { $0.id == id }), game.state.isInstalled, !game.isWindowsDesktop,
              let entry = BCDGamePageLive().entry(for: game), entry.desktop != true else { throw DeckFileError.changed }
        let steam = SteamOwnedLibrary.shared
        if let app = entry.steamAppID {
            guard steam.downloads[app] == nil else { throw DeckFileError.busy }
            guard let installed = SteamGamesModel.shared.games.first(where: { $0.id == app && $0.installed }),
                  !DeckMacPorts.installed(installed, owned: steam.game(app)) else { throw DeckFileError.changed }
        }
        let location = try DeckInstallLocation(entry: entry.relativePath, steam: entry.steamAppID != nil)
        var neighbors = library.entries.compactMap { other -> DeckInstallLocation? in
            guard other.id != entry.id, other.desktop != true else { return nil }
            return try? .init(entry: other.relativePath, steam: other.steamAppID != nil)
        }
        neighbors += SteamGamesModel.shared.games.compactMap { other -> DeckInstallLocation? in
            guard other.id != entry.steamAppID else { return nil }
            return try? .init(entry: other.library + "/common/" + other.installDir, steam: true)
        }
        let root = try location.open(drive: libraryDrive(), other: neighbors) { mount in
            ExternalDrives.shared.mountAll()
            do { return try ExternalDrives.nativeURL(mount, write: true) }
            catch { throw DeckFileError.message("无法写入外置存储。请在「设置 → 存储」中重新连接原文件夹。") }
        }
        return (entry, root)
    }

    private static func libraryDrive() throws -> URL {
        // The engine currently has one shared prefix. Refuse a different
        // drive mapping instead of silently touching the wrong installation.
        let drive = BCDGameSetup.prefix.appendingPathComponent("drive_c", isDirectory: true)
        guard drive.standardizedFileURL.resolvingSymlinksInPath() == LibraryModel.drive.standardizedFileURL,
              (try? drive.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
            throw DeckFileError.changed
        }
        return drive
    }

    static func start(_ request: DeckToolRun) throws -> LibraryEntry {
        let (owner, root) = try resolve(request.gameID)
        guard root.matches(request.root) else { throw DeckFileError.changed }
        let stage = try DeckToolStage(request: request, drive: libraryDrive(),
                                      binary: Bundle.main.bundleURL.appendingPathComponent("arm64ec-windows/" + DeckToolStage.host))
        let source = owner.matchingPanel()
        var entry = LibraryEntry(title: "临时程序 · " + request.program.name, relativePath: stage.relative, bits: 64)
        entry.id = request.id
        entry.launchMode = "desktop"
        entry.deckPlayBar = true
        let profile = GameProfile(windowsPath: owner.windowsPath)
        let gameSettings = MadeiraConfig.parse(owner.gameConfigText ?? "").merging(profile.values) { _, setting in setting }
        entry.config = request.graphics.settings(game: gameSettings)
        entry.chooseResolution(source.resolutionChoice)
        entry.fpsMode = source.fpsMode
        entry.avx = owner.avx == true || LibraryPrefs.avx(owner.windowsPath)
        entry.reportNVIDIA = owner.reportNVIDIA == true || LibraryPrefs.nvidia(owner.windowsPath)
        try entry.validate()
        if let refusal = DeviceCapability.libraryRefusal(entry) { throw DeckFileError.message(refusal) }
        // Carry over runtime preferences only. In particular, don't run the
        // game's install script, command line, mods, saves or Steam launcher.
        BCDLaunch.applyExtras(avx: entry.avx == true, wineVCRT: LibraryPrefs.wineVCRT(owner.windowsPath),
                              nvidia: entry.reportNVIDIA == true, profile: nil)
        StikJITHelper.exeWindowAutoMB = 0
        entry.configureLaunch()
        // The host is x64 even when the installer or one of its helpers is
        // x86. Wine must choose its shared GDI table before explorer starts.
        _ = DesktopGDISection.apply(entry, temporary: true)
        // Wine traces NtCreateUserProcess command lines, including arguments
        // passed to grandchildren. Keep only our structured status for tools.
        setenv("IDECK_FILE_TOOL_SESSION", "1", 1)
        let library = LibraryModel.shared
        library.deckTool = stage
        library.begin(entry, remember: false)
        return entry
    }
    #endif
}

#if !IDECK_PREVIEW
extension LibraryModel {
    func pollTool(_ stage: DeckToolStage) {
        let previous = stage.last
        if let result = stage.result(), previous != result {
            sessionMessage = result.message
            if result.state == .running {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak stage] in
                    if let self, let stage, self.deckTool === stage, self.sessionMessage == result.message {
                        self.sessionMessage = ""
                    }
                }
            }
        }
        guard let status = stage.last, status.finished else { return }
        var names = [CChar](repeating: 0, count: 256)
        let count = Int(madeira_live_user_processes(&names, Int32(names.count)))
        if stage.shouldReturn(userProcesses: count) {
            // Explorer is the initial process and stays alive on an empty
            // desktop. Reuse Dock's normal completion once no guest remains.
            DispatchQueue.global(qos: .userInitiated).async {
                _ = wine_session_dock_game_quit(Int32(bitPattern: status.code))
            }
        }
    }
}
#endif
