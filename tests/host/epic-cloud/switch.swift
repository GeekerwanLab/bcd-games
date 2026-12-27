// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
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
