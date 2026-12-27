// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Modified 2026-12-27 for GLaDiOS. Check conflict sources on the cloud page.
// Modified 2026-12-27 for GLaDiOS. Check stale decisions through the actual menu.
import Foundation

// Bridge the existing host fixtures to one Epic game. No live library or store.
typealias BCDGamePageLive = Backend
extension Backend { func entry(for game: BCDGame) -> LibraryEntry? { LibraryModel.shared.entries.first } }
extension BCDEpic { static var enabled: Bool { true } }
extension LibraryEntry { var windowsPath: String { "Sample" } }
extension LibraryModel { func save(_ entry: LibraryEntry) { require(false, "Unexpected entry creation") } }
enum BCDEpicRules {
    static func claimedApp(_ id: String, enabled: Bool) -> String? { enabled && id == "epic.Sample" ? "Sample" : nil }
}
enum CoverStore { static func stableHash(_ path: String) -> UInt64 { 1 } }
struct DeckTuneSearch: Equatable {}
enum DeckMacPacks { static let suggestedFree: Int64 = 0, edition = "fixture" }
extension BCDGame { var catalogAvailability: Bool { true } }
struct DeckHub {
    func load(_ games: [BCDGame], differences: [String]) {}
    func progress(_ game: BCDGame) {}
    func session(_ open: Bool, games: [BCDGame], differences: [String]) {}
}

@main @MainActor enum SwitchChecks {
    static let game = BCDGame(id: "epic.Sample", title: "Sample", store: .epic, state: .ready, size: 1)
    static let backend = Backend()
    static let model = BCDGamePageModel(gameID: game.id, backend: backend)
    static let key = "env.BCD_EPIC_CLOUD"
    static let profile = GameProfile(windowsPath: "Sample")

    static func tap(_ id: String) {
        guard let cloud = model.details.cloud, let button = rows(model, cloud).first(where: { $0.id == id }),
              button.enabled, !button.still else { require(false, "Unavailable button: \(id)"); return }
        button.run()
    }

    static func conflictChoices() async throws {
        let app = Runs.app, cloud = Runs.cloud
        let package = try EpicSaveWriter.package(files: [.init(path: "save.dat", data: Data("NET".utf8))],
                                                 appName: app, accountID: "player", saveFolder: "{InstallDir}/Saves",
                                                 date: Date(timeIntervalSince1970: 1_700_000_000))
        let remote = Dictionary(uniqueKeysWithValues: package.uploads.map { ("memory/" + $0.path, $0.data) })
        Runs.api.files = remote
        await cloud.check(app)
        require(cloud.state(app).received == 1 && Runs.record?.baseline != nil)
        let folder = LibraryModel.drive.appendingPathComponent("moved")
        Runs.epic.installs[app]?.hostFolder = folder
        let slot = folder.appendingPathComponent("Saves/save.dat")
        try FileManager.default.createDirectory(at: slot.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (device, service) in [(false, true), (true, false), (true, true), (false, false)] {
            if device { try Data().write(to: slot) }
            else if FileManager.default.fileExists(atPath: slot.path) { try FileManager.default.removeItem(at: slot) }
            Runs.api.files = service ? remote : [:]
            await cloud.check(app, automatic: false)
            model.reload()
            let state = model.details.cloud!
            let buttons = rows(model, state).filter { $0.enabled && !$0.still }
            require(buttons.contains { $0.id == "cloudwins" } == service)
            require(buttons.contains { $0.id == "devicewins" } == device)
            for id in ["cloudwins", "devicewins"] where buttons.contains(where: { $0.id == id }) {
                tap(id)
                require(model.pending != nil)
                model.answer(false)
            }
        }
        try Runs.reset()
        print("PASS: only nonempty save sources are offered, including a zero-byte save")
    }

    // Keep the confirmation open across a change, including one made after
    // answer() queues the backend task but before that task starts.
    static func changedConflict() async throws {
        let app = Runs.app, cloud = Runs.cloud, api = Runs.api
        func service(_ value: String) throws {
            let package = try EpicSaveWriter.package(files: [.init(path: "save.dat", data: Data(value.utf8))],
                                                     appName: app, accountID: "player", saveFolder: "{InstallDir}/Saves",
                                                     date: Date(timeIntervalSince1970: 1_700_000_000))
            api.files = Dictionary(uniqueKeysWithValues: package.uploads.map { ("memory/" + $0.path, $0.data) })
        }
        func completed() async throws {
            for _ in 0..<3000 {
                if !cloud.isBusy && (api.calls.contains("list") || cloud.state(app).phase == .idle) { return }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            require(false, "Missing comparison after confirmation")
        }
        for mode in ["source", "target", "queued", "account", "install", "recheck", "row", "upload"] {
            try Runs.reset()
            try service("NET")
            await cloud.check(app)
            let before = Runs.record
            let folder = LibraryModel.drive.appendingPathComponent(mode)
            Runs.epic.installs[app]?.hostFolder = folder
            let file = folder.appendingPathComponent("Saves/save.dat")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if mode == "upload" {
                api.files = [:]
                try Data("NET".utf8).write(to: file)
            }
            await cloud.check(app)
            model.reload()
            let id = mode == "upload" ? "devicewins" : "cloudwins"
            let button = rows(model, model.details.cloud!).first { $0.id == id }!
            if mode == "row" { try service("NEW"); await cloud.check(app); model.reload() }
            button.run()
            require(model.pending != nil)
            switch mode {
            case "source": try service("NEW")
            case "target", "upload": try Data("NEW".utf8).write(to: file)
            case "account": Runs.epic.accountID = "other"
            case "install": Runs.epic.installs[app]?.catalogItemId = "another"
            case "recheck": try service("NEW"); await cloud.check(app)
            default: break
            }
            api.calls = []
            backend.calls = []
            model.answer(true)
            if mode == "queued" { try service("NEW") }
            if mode == "row" || mode == "recheck" { require(backend.calls.isEmpty && api.calls.isEmpty) }
            else { try await completed() }
            require(!api.calls.contains("chunk") && Runs.record == before, mode)
            let local = try? Data(contentsOf: file)
            require(local == (mode == "target" || mode == "upload" ? Data("NEW".utf8) : nil), mode)
            Runs.epic.accountID = "player"
            if mode == "queued" {
                model.reload()
                tap(id)
                api.calls = []
                model.answer(true)
                try await completed()
                let contents = try Data(contentsOf: file)
                require(contents == Data("NEW".utf8) && cloud.state(app).verdict == .inSync)
            }
        }
        try Runs.reset()
        api.files = [:]
        print("PASS: changed comparisons require a fresh choice, including a queued answer")
    }

    static func main() async throws {
        let dir = BCDEpic.folder.appendingPathComponent("GameConfigs")
        require(GameProfile.directory?.path == dir.path)
        require(MadeiraConfig.url?.deletingLastPathComponent().path == BCDEpic.folder.path)
        try Runs.reset()
        let store = BCDStore()
        store.games = [game]
        model.open(store)
        require(model.details.cloud == .off)
        backend.shown.groups = [BCDGameSettingGroup(id: "g", title: "G", symbol: "gear", settings: [
            BCDGameSetting(id: "locked", title: "Locked", kind: .toggle, value: "1", locked: "test"),
            BCDGameSetting(id: "open", title: "Open", kind: .toggle, value: "1")])]
        model.showSettings(true)
        backend.calls = []
        for id in ["unknown", "locked", BCDCloudSetting.enabled] { model.request(.set(id, "0")) }
        model.request(.set("open", "1"))
        model.request(.set(BCDCloudSetting.enabled, "1"))
        require(backend.calls.isEmpty && profile.get(key) == nil)
        model.request(.set("open", "0"))
        require(backend.calls == ["set open=0"])
        model.showSettings(false)
        print("PASS: ordinary setting guards and direct enable remain protected")

        for source in ["profile", "entry", "global"] {
            profile.set(key, source == "profile" ? "1" : nil)
            LibraryModel.shared.entries[0].gameConfigText = source == "entry" ? "\(key) = 1" : nil
            try (source == "global" ? "\(key) = 1" : "").write(to: MadeiraConfig.url!, atomically: true, encoding: .utf8)
            model.reload()
            tap("cloudoff")
            model.reload()
            require(profile.get(key) == "0" && model.details.cloud == .off, source)
        }
        print("PASS: Turn off overrides the game profile, entry and global settings")

        // With the global default still on, build a real common record, then stop a second comparison.
        profile.set(key, nil)
        try await conflictChoices()
        try await changedConflict()
        await Runs.cloud.check(Runs.app)
        let before = Runs.record
        require(before?.baseline != nil)
        var reached = false
        Runs.api.intercept = { stage in
            guard stage == "list" else { return }
            reached = true
            model.reload()
            try FileManager.default.removeItem(at: dir)
            try Data().write(to: dir) // A file occupies the synthetic configuration directory.
            backend.calls = []
            tap("cloudoff")
            require(backend.calls.count == 1)
            require(Runs.cloud.isBusy && model.details.cloud != .off && profile.get(key) == nil)
            try FileManager.default.removeItem(at: dir)
            tap("cloudoff")
            require(!Runs.cloud.isBusy && profile.get(key) == "0" && model.details.cloud == .off)
        }
        await Runs.cloud.check(Runs.app)
        require(reached && Runs.record == before && Runs.cloud.state(Runs.app).phase == .idle)
        print("PASS: failed persistence keeps the check active; retry stops it and keeps the common record")

        backend.calls = []
        tap("cloudon")
        require(model.pending != nil && backend.calls.isEmpty && profile.get(key) == "0")
        model.answer(false)
        require(model.pending == nil && backend.calls.isEmpty && profile.get(key) == "0")
        tap("cloudon")
        await withCheckedContinuation { started in
            Runs.api.intercept = { stage in
                require(stage == "list")
                Runs.api.intercept = nil
                started.resume()
            }
            model.answer(true)
        }
        require(profile.get(key) == "1" && backend.calls.count == 1)
        print("PASS: Turn on waits for confirmation, then saves and starts a check")
    }
}
