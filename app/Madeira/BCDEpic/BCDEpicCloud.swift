// Modified 2026-12-27 for GLaDiOS. Keep sync results tied to the current install and visible saves.
// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Adapted by BCD (build 632) from upstream Madeira's EpicCloud.swift (when a sync runs, its steps and its decisions): BCD's Epic session,
// install records and per-game switches instead of upstream's, and BCD's game page (BCDGamePageLive.swift) instead of upstream's section view.
// Copyright 2026 thebcd69 (BCD) for the adaptation.
// Portions copyright 2026 Tabîrcă Nicolae-Eduard: code taken from https://github.com/willfaust/Madeira (pull request #443)
// under GPL-3.0-or-later and modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.

// Modified 2026-12-27 for GLaDiOS. Recheck the save directory and require a durable comparison record.
// Modified 2026-12-27 for GLaDiOS. Require a choice when the saved folder changes.
// Modified 2026-12-27 for GLaDiOS. Check both copies again before applying a conflict choice.
// Modified 2026-12-27 for GLaDiOS. Check the local download targets before replacing any saves.
import Combine
import CryptoKit
import Foundation

// Epic's cloud saves for the Epic games BCD installed (docs/EPIC.md, "Cloud saves"). OFF until the player turns it on for a game: a sync
// writes to the player's Epic account, so nothing is read from or sent to Epic's save service before that.
//
// - `env.BCD_EPIC_CLOUD = 1` (the game's own config, set by the page's "Turn on Epic cloud saves"; or bcd.cfg for every Epic game):
//   this game's saves are compared with Epic's cloud when BCD starts and when the game's page opens, never while a game runs; a newer
//   cloud save comes down (the files it replaces are copied to Files > BCD > Epic Cloud Backups first). Without the line nothing happens.
// - `env.BCD_EPIC_CLOUD_AUTO_UPLOAD = 1` (off by default): a newer save of this device also goes up without being asked. Otherwise
//   it goes up on the page's "Sync now".
// - Both sides changed, or there is no common record: BCD asks which copy to keep and changes neither before the answer.
// - An upload is a new snapshot; Epic's older ones stay. A download checks every chunk, hash and target path before it writes a file.
// Log tag [epic-cloud]: counts and short reasons; never a path inside a save folder, a name, a token or an account ID.
@MainActor final class BCDEpicCloud: ObservableObject {
    static let shared = BCDEpicCloud()

    @Published private(set) var states: [String: BCDEpicCloudState] = [:]
    private var busy: [String: Run] = [:]
    // If the first binding cannot be written, a retry still belongs to that
    // folder. A temporary write failure must not make the next user its owner.
    private var pendingFolders: [String: Data] = [:]
    private var records: [String: BCDEpicCloudRecord] = BCDEpicCloudStore.load(BCDEpicCloud.storeURL)
    private var epic: BCDEpic { BCDEpic.shared }
    /// Counts the changes of Epic's account (a sign-out, a sign-in): a sync that began under another count stops before it writes.
    private(set) var generation = 0

    private init() {}

    /// Epic's account changed (BCDEpic.clearAccount, a finished sign-in): what is shown is dropped and a running sync stops before it writes.
    func accountChanged() {
        generation += 1
        busy.removeAll()
        states = [:]
    }

    static var storeURL: URL { BCDEpic.folder.appendingPathComponent("cloud-sync.json") }
    /// Copies of the saves a download replaced, where the Files app shows them (BCD > Epic Cloud Backups).
    static var backupsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Epic Cloud Backups", isDirectory: true)
    }

    // MARK: The switches

    /// This game's saves sync: its own config line, else bcd.cfg's; off when none says.
    static func isOn(_ entry: LibraryEntry) -> Bool { BCDEpic.flag("BCD_EPIC_CLOUD", entry: entry, fallback: false) }
    static func autoUpload(_ entry: LibraryEntry) -> Bool { BCDEpic.flag("BCD_EPIC_CLOUD_AUTO_UPLOAD", entry: entry, fallback: false) }

    func state(_ app: String) -> BCDEpicCloudState { states[app] ?? BCDEpicCloudState() }
    /// A sync of this game is running (Play waits for it).
    func isSyncing(_ app: String) -> Bool { busy[app] != nil }
    var isBusy: Bool { !busy.isEmpty }

    private func update(_ app: String, _ change: (inout BCDEpicCloudState) -> Void) {
        var next = states[app] ?? BCDEpicCloudState()
        change(&next)
        if states[app] != next { states[app] = next }
    }

    private func log(_ text: String) { BCDEpicLog.write("[epic-cloud] " + text) }

    // A later save (including an unrelated uninstall) may free space for
    // bindings that did not fit. Keep any that still could not be written.
    @discardableResult
    private func persist(_ next: [String: BCDEpicCloudRecord]) -> Bool {
        guard let saved = BCDEpicCloudStore.save(next, to: Self.storeURL, adding: pendingFolders) else { return false }
        for (app, folder) in pendingFolders where saved[app]?.baselineFolder == folder {
            // Another game's retry may be waiting for its first session check.
            if let run = busy[app], run.folder == nil, run.stored == records[app] {
                run.stored = saved[app]
            }
            pendingFolders[app] = nil
        }
        records = saved
        return true
    }

    // Publish only after the complete record set has been written atomically.
    private func commit(_ record: BCDEpicCloudRecord, for run: Run) throws {
        var next = records
        next[run.app] = record
        guard persist(next) else {
            throw EpicContentError.invalid(CocoaError(.fileWriteUnknown).localizedDescription)
        }
        run.stored = records[run.app]
        pendingFolders[run.app] = nil
    }

    private var sessionRunning: Bool { LibraryModel.shared.current != nil || wine_process_is_running() != 0 || wineserver_is_running() != 0 }

    // MARK: What a run needs

    // Forgetting and reinstalling the same app can start a new run before the
    // old one resumes. Only the owning run may publish results or clear busy.
    private final class Run {
        let app: String
        let install: BCDEpicInstallRecord
        let hostFolder: URL?
        let drive: URL
        var stored: BCDEpicCloudRecord?
        var folder: SaveFolder?
        var confirming = false

        init(_ app: String, _ install: BCDEpicInstallRecord, drive: URL, stored: BCDEpicCloudRecord?) {
            self.app = app
            self.install = install
            self.hostFolder = install.hostFolder
            self.drive = drive
            self.stored = stored
        }
    }

    // A restore can change which Windows profile Wine's fallback selects without
    // changing the game, account or drive. Compare the actual save root, since
    // some rules (e.g. InstallDir) resolve to the same place for both users.
    private struct SaveFolder {
        let paths: EpicSavePaths
        let template: String
        let url: URL
        let target: String
        let key: Data

        init(paths: EpicSavePaths, template: String, url: URL) {
            self.paths = paths
            self.template = template
            self.url = url
            target = Self.destination(url)
            let prefix = paths.drive.resolvingSymlinksInPath().path + "/"
            let relative = target.hasPrefix(prefix) ? String(target.dropFirst(prefix.count)) : target
            key = Data(SHA256.hash(data: Data(relative.utf8)))
        }

        // Foundation resolves links only when the whole path exists. A first
        // download may still need to create the last few directories.
        private static func destination(_ url: URL) -> String {
            var base = url
            while base.path != "/", !FileManager.default.fileExists(atPath: base.path) {
                base.deleteLastPathComponent()
            }
            return base.resolvingSymlinksInPath().path + url.path.dropFirst(base.path.count)
        }

        func matches(_ user: URL) -> Bool {
            guard Self.destination(url) == target else { return false }
            if user.path == paths.userFolder.path { return true }
            var live = paths
            live.userFolder = user
            guard let mapped = live.resolve(template) else { return false }
            return Self.destination(mapped) == target
        }
    }

    private struct Context {
        var run: Run
        var entry: LibraryEntry
        var config: EpicSaveConfig
        var folder: SaveFolder
        var account: String
        var transport: BCDEpicCloudHTTP
    }

    private struct Looked {
        var context: Context
        var device: [EpicDeviceSave]
        var versions: [String: Target]
        var latest: (snapshot: EpicCloudSnapshot, all: [EpicCloudObject])?
        var verdict: EpicSaveVerdict

        // Keep a digest only. The manifest, links and file lists belong to this run.
        var choice: BCDEpicCloudState.Choice? {
            guard verdict == .conflict else { return nil }
            struct Comparison: Encodable {
                let account: String
                let install: BCDEpicInstallRecord
                let host: String?
                let drive, folder: String
                let config: EpicSaveConfig
                let saves: EpicSaveBaseline
            }
            let run = context.run
            let files = Dictionary(device.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
            let saves = EpicSaveBaseline(device: files, cloud: latest?.snapshot.files ?? [:], snapshot: latest?.snapshot.buildVersion)
            let compared = Comparison(account: BCDEpicCatalog.accountKey(context.account), install: run.install,
                                      host: run.hostFolder?.path, drive: run.drive.path, folder: context.folder.target,
                                      config: context.config, saves: saves)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(compared) else { return nil }
            return .init(digest: Data(SHA256.hash(data: data)))
        }
    }

    private typealias Target = (path: String, version: SaveVersion)

    // A normal save can replace the file outright, or update its contents in place.
    // ctime also changes when a writer restores the previous modification time.
    private enum SaveVersion: Equatable, Sendable {
        case absent, unknown
        case file(dev_t, ino_t, off_t, Int, Int)

        init(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                self = errno == ENOENT ? .absent : .unknown
                return
            }
            let time = info.st_ctimespec
            self = .file(info.st_dev, info.st_ino, info.st_size, time.tv_sec, time.tv_nsec)
        }
    }

    private func entry(of record: BCDEpicInstallRecord) -> LibraryEntry? {
        record.entryID.flatMap { id in LibraryModel.shared.entries.first { $0.id == id } }
    }

    /// The game's catalog entry says where its saves are (customAttributes.CloudSaveFolder, CloudIncludeList, CloudExcludeList).
    private func fetchConfig(_ record: BCDEpicInstallRecord) async throws -> EpicSaveConfig? {
        guard BCDEpicCatalog.validNamespace(record.namespace), BCDEpicCatalog.validCatalogID(record.catalogItemId) else { return nil }
        let reply = try await epic.api.get(BCDEpicCatalog.bulkURL(namespace: record.namespace, ids: [record.catalogItemId]))
        guard let object = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any] else { throw BCDEpicError.badReply("catalog") }
        return BCDEpicCloudRules.saveConfig(fromBulk: object, catalogItemId: record.catalogItemId)
    }

    private func current(_ run: Run) -> Bool {
        guard busy[run.app] === run, records[run.app] == run.stored,
              let live = epic.installs[run.app], live.entryID == run.install.entryID,
              live.namespace == run.install.namespace, live.catalogItemId == run.install.catalogItemId,
              live.root == run.install.root, live.hostFolder?.path == run.hostFolder?.path,
              LibraryModel.drive.path == run.drive.path,
              let entry = entry(of: live), Self.isOn(entry) else { return false }
        guard let folder = run.folder else { return true }
        guard let user = SteamCloudPaths.userFolder(drive: run.drive)?.url else { return false }
        return folder.matches(user)
    }

    private func validate(_ run: Run) throws {
        guard current(run) else { throw CancellationError() }
        guard epic.signedIn, !sessionRunning else {
            throw EpicContentError.invalid("The account or game session changed. Try sync again when no game is running.")
        }
        let app = run.app, record = run.install
        guard BCDContentQueue.shared.job(epic.key(app)) == nil else {
            throw EpicContentError.invalid("Finish or cancel this game's download before you sync saves.")
        }
        // 2026-11-20: a game on an external drive syncs only while the drive is there (a save folder in the game's folder would
        // otherwise be made on the device, under the drive's missing link).
        if let drive = BCDEpicInstall.driveName(record.root), !ExternalDrives.isConnected(drive) {
            throw EpicContentError.invalid("This game is on \(drive), which is not connected. Plug it in, then sync saves.")
        }
    }

    private func context(_ run: Run, entry: LibraryEntry) async throws -> Context? {
        let app = run.app, record = run.install
        try validate(run)
        guard let tokens = await epic.session.current(), let account = tokens.accountID else {
            throw EpicContentError.invalid("Sign in to Epic Games to sync saves.")
        }
        try validate(run)
        let hash = BCDEpicCatalog.accountKey(account)
        var stored = records[app] ?? BCDEpicCloudRecord()
        // An old answer must not replace the other account's comparison record.
        if run.confirming, stored.account != hash { return nil }
        if stored.account != hash { stored = BCDEpicCloudRecord(account: hash) }
        if stored.config == nil && !stored.noCloud {
            if let config = try await fetchConfig(record) { stored.config = config } else { stored.noCloud = true }
            try validate(run)
            try commit(stored, for: run)
        }
        guard let config = stored.config else { return nil }
        let drive = run.drive
        guard let user = SteamCloudPaths.userFolder(drive: drive)?.url else {
            throw EpicContentError.invalid("The Wine prefix has no user folder yet. Start a game once, then sync.")
        }
        let paths = EpicSavePaths(drive: drive, userFolder: user, installFolder: run.hostFolder ?? drive, accountID: account)
        guard let url = paths.resolve(config.folder) else {
            throw EpicContentError.invalid("GLaDiOS 尚未识别这款游戏的存档位置。")
        }
        let folder = SaveFolder(paths: paths, template: config.folder, url: url)
        run.folder = folder
        // An old baseline must be bound before the first scan can suspend.
        // Even a passive check, a failed request or a sign-out may be the
        // last time this controller sees the original Windows profile.
        if stored.baseline != nil && stored.baselineFolder == nil {
            try validate(run)
            stored.baselineFolder = pendingFolders[app] ?? folder.key
            pendingFolders[app] = stored.baselineFolder
            try commit(stored, for: run)
        }
        return Context(run: run, entry: entry, config: config, folder: folder, account: account,
                       transport: BCDEpicCloudHTTP(api: epic.api, accountID: account))
    }

    nonisolated private static func scan(_ folder: URL, _ config: EpicSaveConfig) async throws -> [EpicDeviceSave] {
        try await Task.detached(priority: .utility) { try EpicSaveScan.scan(folder, config: config) }.value
    }

    private func look(_ run: Run, entry: LibraryEntry) async throws -> Looked? {
        let app = run.app
        guard let context = try await context(run, entry: entry) else { return nil }
        let (device, versions) = try await Task.detached(priority: .utility) { [folder = context.folder.url, config = context.config] in
            let saves = try EpicSaveScan.scan(folder, config: config)
            // Stamp the URLs already enumerated, without walking the folder or reading file data again.
            var versions = [String: Target]()
            for save in saves {
                let path = save.url.path
                let version = SaveVersion(path)
                let key = save.path.folding(options: .caseInsensitive, locale: nil)
                versions[key] = (path, version == .absent || versions[key] != nil ? .unknown : version)
            }
            return (saves, versions)
        }.value
        try validate(run)
        let latest = try await EpicCloudSaves.latest(app: app, transport: context.transport)
        try await validate(context)
        let deviceMap = Dictionary(device.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
        let record = records[app]
        let sameFolder = record?.baselineFolder == context.folder.key
        var verdict = EpicSavePlanner.decide(device: deviceMap, cloud: latest?.snapshot.files,
                                             baseline: sameFolder ? record?.baseline : nil)
        // A different folder is not a first sync. An empty side can mean a
        // deletion or a filtered scan. Let the player choose before moving saves.
        if !sameFolder, record?.baseline != nil, record?.baselineFolder != nil,
           verdict == .upload || verdict == .download {
            verdict = .conflict
        }
        return Looked(context: context, device: device, versions: versions, latest: latest, verdict: verdict)
    }

    private func show(_ app: String, _ looked: Looked) {
        update(app) { state in
            state.phase = .ready
            state.verdict = looked.verdict
            let choice = looked.choice
            if state.choice?.digest != choice?.digest { state.choice = choice }
            state.deviceFiles = looked.device.count
            state.deviceBytes = looked.device.reduce(0) { $0 + $1.size }
            state.deviceDate = looked.device.map(\.modified).max()
            state.cloudFiles = looked.latest?.snapshot.files.count ?? 0
            state.cloudBytes = looked.latest?.snapshot.sizes.values.reduce(0, +) ?? 0
            state.cloudDate = looked.latest?.snapshot.date
            state.differences = looked.verdict == .conflict ? BCDEpicCloudState.differences(device: looked.device, cloud: looked.latest?.snapshot) : []
        }
    }

    // MARK: Actions

    private func perform(_ app: String, confirming: Bool = false, _ action: (Looked) async throws -> Void) async {
        guard epic.signedIn, !sessionRunning, let install = epic.installs[app],
              let entry = entry(of: install), Self.isOn(entry) else { return }
        if let active = busy[app], current(active) { return }
        let run = Run(app, install, drive: LibraryModel.drive, stored: records[app])
        run.confirming = confirming
        busy[app] = run
        defer { if busy[app] === run { busy[app] = nil } }
        update(app) { $0.phase = .checking; $0.note = nil }
        do {
            guard let looked = try await look(run, entry: entry) else {
                update(app) { $0.phase = records[app]?.noCloud == true ? .unsupported : .idle }
                return
            }
            try await action(looked)
        } catch {
            fail(run, error)
        }
    }

    /// Checks on the page and at startup can automatically download or, if enabled, upload.
    func check(_ app: String, automatic: Bool = true) async {
        await perform(app) { looked in
            log("check app=\(BCDEpicLog.app(app)) verdict=\(looked.verdict) device=\(looked.device.count) cloud=\(looked.latest?.snapshot.files.count ?? 0)")
            try showComparison(app, looked)
            guard automatic else { return }
            switch looked.verdict {
            case .download: await download(app, looked)
            case .upload where Self.autoUpload(looked.context.entry): await upload(app, looked)
            default: break
            }
        }
    }

    /// The Sync now button: does what the comparison says. A conflict waits for the player's choice.
    func syncNow(_ app: String) async {
        await perform(app) { looked in
            try showComparison(app, looked)
            switch looked.verdict {
            case .download: await download(app, looked)
            case .upload: await upload(app, looked)
            case .inSync, .empty:
                update(app) { $0.note = looked.verdict == .empty ? "No saves yet." : "Already in sync." }
            case .conflict: update(app) { $0.note = "The saves differ. Choose which to keep." }
            }
        }
    }

    /// The player's choice for a conflict: Epic's saves come down, or this device's go up as a new snapshot.
    func resolve(_ app: String, useCloud: Bool, comparison: UUID? = nil) async {
        let shown = state(app).choice
        if let comparison, shown?.id != comparison { return }
        await perform(app, confirming: shown != nil) { looked in
            show(app, looked)
            if let shown, state(app).choice?.digest != shown.digest { return }
            if useCloud {
                guard looked.latest?.snapshot.files.isEmpty == false else {
                    update(app) { $0.note = "Epic has no saves for this game." }
                    return
                }
                await download(app, looked)
            } else {
                guard !looked.device.isEmpty else { return }
                await upload(app, looked)
            }
        }
    }

    /// When BCD starts (and after a sign-in): every installed game whose switch is on is compared with the cloud, one after another.
    func startupCheck() {
        guard epic.signedIn else { return }
        Task {
            for app in epic.installs.keys.sorted() {
                guard let record = epic.installs[app], let entry = entry(of: record), Self.isOn(entry) else { continue }
                await check(app, automatic: true)
            }
        }
    }

    private func showComparison(_ app: String, _ looked: Looked) throws {
        if looked.verdict == .inSync || looked.verdict == .empty {
            let device = Dictionary(looked.device.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
            try remember(looked.context, device: device, cloud: looked.latest?.snapshot.files ?? [:],
                         snapshot: looked.latest?.snapshot.buildVersion)
        }
        show(app, looked)
    }

    private func remember(_ context: Context, device: [String: String], cloud: [String: String], snapshot: String?) throws {
        let app = context.run.app
        try validate(context.run)
        guard var record = records[app] else { throw CancellationError() }
        record.baseline = EpicSaveBaseline(device: device, cloud: cloud, snapshot: snapshot)
        record.baselineFolder = context.folder.key
        try commit(record, for: context.run)
    }

    private func validate(_ context: Context) async throws {
        guard await epic.session.current()?.accountID == context.account else {
            throw EpicContentError.invalid("The account or game session changed. Try sync again when no game is running.")
        }
        try validate(context.run)
    }

    // Downloads overlay existing saves. The scan can also include local-only files
    // and omit cloud files filtered by their spelling on this device.
    nonisolated private static func matchesDownload(_ before: [EpicDeviceSave], cloud: EpicCloudSnapshot,
                                                    device: [String: String], folder: URL, config: EpicSaveConfig) async -> Bool {
        await Task.detached(priority: .utility) {
            var expected = Dictionary(before.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
            for file in cloud.manifest.files {
                guard let parts = EpicManifest.components(file.name), let hash = cloud.files[file.name] else { return false }
                var name = parts.joined(separator: "/")
                if device[name] == nil {
                    // An existing directory or file can have different case. Resolve it
                    // just as the downloader does before applying case-sensitive filters.
                    let target = EpicSavePaths.resolveCase(base: folder, parts: parts)
                    name = target.pathComponents.suffix(parts.count).joined(separator: "/")
                    if !config.includes(name) { continue }
                }
                expected[name] = hash
            }
            return expected == device
        }.value
    }

    // Match against the original spelling even if the file has since been deleted.
    // Filtered-out files have no scan entry. Watch them from the time we learn the cloud paths.
    nonisolated private static func targets(_ cloud: EpicCloudSnapshot, folder: URL, config: EpicSaveConfig,
                                            versions: [String: Target]) async -> [Target] {
        await Task.detached(priority: .utility) {
            // Many new targets can have the same parent. Read each directory at most once.
            var names = [String: [String: String]]()
            return cloud.manifest.files.compactMap { file -> Target? in
                guard let parts = EpicManifest.components(file.name) else { return nil }
                let key = parts.joined(separator: "/").folding(options: .caseInsensitive, locale: nil)
                if let target = versions[key] { return target }
                var url = folder
                for part in parts {
                    let parent = url.path
                    if names[parent] == nil {
                        let items = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
                        names[parent] = Dictionary(items.map { ($0.folding(options: .caseInsensitive, locale: nil), $0) },
                                                   uniquingKeysWith: { first, _ in first })
                    }
                    let actual = names[parent]?[part.folding(options: .caseInsensitive, locale: nil)] ?? part
                    url.appendPathComponent(actual, isDirectory: false)
                }
                let name = url.pathComponents.suffix(parts.count).joined(separator: "/")
                return (url.path, config.includes(name) ? .absent : SaveVersion(url.path))
            }
        }.value
    }

    private func download(_ app: String, _ looked: Looked) async {
        guard let latest = looked.latest else { return }
        update(app) { $0.phase = .downloading }
        do {
            let targets = await Self.targets(latest.snapshot, folder: looked.context.folder.url, config: looked.context.config,
                                             versions: looked.versions)
            try await validate(looked.context)
            let backup = BCDEpicCloudRules.backupFolder(title: looked.context.run.install.title, app: app, root: Self.backupsRoot)
            let result = try await EpicCloudSaves.download(latest.snapshot, all: latest.all, into: looked.context.folder.url, backup: backup,
                                                           transport: looked.context.transport, validate: { [self] in
                try validate(looked.context.run)
                for (path, expected) in targets where expected == .unknown || SaveVersion(path) != expected {
                    throw EpicContentError.invalid(Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true
                        ? "本机存档已变化。请重新检查后再同步。"
                        : "Local saves changed. Check again before syncing.")
                }
            })
            try validate(looked.context.run)
            let after = try await Self.scan(looked.context.folder.url, looked.context.config)
            let device = Dictionary(after.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
            let matches = await Self.matchesDownload(looked.device, cloud: latest.snapshot, device: device,
                                                     folder: looked.context.folder.url, config: looked.context.config)
            try await validate(looked.context)
            var next = looked
            next.device = after
            guard matches else {
                // Losing a local-only file can leave no differences to resolve.
                // Let the next check confirm equality without recording this run.
                guard device != latest.snapshot.files else { states[app] = nil; return }
                next.verdict = .conflict
                show(app, next)
                return
            }
            try remember(looked.context, device: device, cloud: latest.snapshot.files, snapshot: latest.snapshot.buildVersion)
            log("downloaded app=\(BCDEpicLog.app(app)) files=\(result.files) backed-up=\(result.backedUp)")
            next.verdict = .inSync
            show(app, next)
            update(app) {
                $0.received = result.files
                $0.backedUp = result.backedUp
                $0.note = "Received \(result.files) save file\(result.files == 1 ? "" : "s")."
                    + (result.backedUp > 0 ? " \(result.backedUp) replaced on this device \(result.backedUp == 1 ? "was" : "were") backed up." : "")
            }
        } catch {
            fail(looked.context.run, error)
        }
    }

    private func upload(_ app: String, _ looked: Looked) async {
        update(app) { $0.phase = .uploading }
        do {
            try await validate(looked.context)
            let result = try await EpicCloudSaves.upload(looked.device, app: app, accountID: looked.context.account, config: looked.context.config,
                                                         transport: looked.context.transport, validate: { [self] in
                try validate(looked.context.run)
            })
            let map = Dictionary(looked.device.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
            try remember(looked.context, device: map, cloud: map, snapshot: result.version)
            log("uploaded app=\(BCDEpicLog.app(app)) files=\(result.files)")
            var next = looked
            next.verdict = .inSync
            show(app, next)
            update(app) {
                $0.cloudFiles = result.files
                $0.cloudDate = EpicCloudSaves.date(ofBuildVersion: result.version)
                $0.sent = result.files
                $0.note = "Sent \(result.files) save file\(result.files == 1 ? "" : "s") as a new snapshot."
            }
        } catch {
            fail(looked.context.run, error)
        }
    }

    private func fail(_ run: Run, _ error: Error) {
        let app = run.app
        guard busy[app] === run else { return }
        guard current(run) else { states[app] = nil; return }
        let message = (error as? LocalizedError)?.errorDescription ?? "无法连接 Epic 的存档服务，请稍后重试。"
        log("failed app=\(BCDEpicLog.app(app)) reason=\(BCDEpicLog.reason(error))")
        update(app) { $0.phase = .failed(message) }
    }

    /// A disabled game keeps its last common record, but drops any pending result.
    func stop(_ app: String) {
        busy[app] = nil
        states[app] = nil
    }

    /// The game's cloud saves are forgotten here (uninstalled, signed out): the remembered rule and common state go; Epic's cloud stays as it is.
    func forget(_ app: String) {
        records[app] = nil
        pendingFolders[app] = nil
        stop(app)
        persist(records)
    }
}
