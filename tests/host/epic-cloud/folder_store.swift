// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Additional cases for check-epic-cloud-folder.py. Use a pre-upgrade record
// with no folder field and the same cloud snapshot the fixture will return.

import Foundation

extension Checks {
    static func legacyRecord() -> BCDEpicCloudRecord {
        let hash = EpicSaveScan.hex(EpicCodec.sha1(Data("NET".utf8)))
        let version = EpicSaveWriter.buildVersion(Date(timeIntervalSince1970: 1_700_000_000))
        let files = ["save.dat": hash]
        return BCDEpicCloudRecord(account: BCDEpicCatalog.accountKey("fixture"),
                                  config: EpicSaveConfig(folder: rule, include: [], exclude: []),
                                  baseline: EpicSaveBaseline(device: files, cloud: files, snapshot: version))
    }

    static func failed(_ cloud: BCDEpicCloud) -> Bool {
        if case .failed = cloud.state(app).phase { return !cloud.isBusy }
        return false
    }

    static func upgrade(failList: Bool) async throws {
        try prepare("")
        let original = legacyRecord()
        BCDEpicCloudStore.save([app: original], to: BCDEpicCloud.storeURL)
        try put("LOCAL", alpha.appendingPathComponent(slot))
        let first = BCDEpicCloud.open()
        automaticUpload = false
        rejectList = failList
        await first.check(app)
        rejectList = false
        check(failList ? failed(first) : first.state(app).verdict == .upload)
        check(record?.baseline == original.baseline && record?.config == original.config && writes == 0)
        event = "restore"
        await hit("restore")
        let retry = BCDEpicCloud.open()
        await retry.syncNow(app)
        check(retry.state(app).verdict == .conflict && writes == 0)
    }

    static func blockedStore(restore: Bool) async throws {
        try prepare("")
        BCDEpicCloudStore.save([app: legacyRecord()], to: BCDEpicCloud.storeURL)
        try put("LOCAL", alpha.appendingPathComponent(slot))
        let cloud = BCDEpicCloud.open()
        let saved = try Data(contentsOf: BCDEpicCloud.storeURL)
        let hold = LibraryModel.root.appendingPathComponent("hold")
        try fm.moveItem(at: BCDEpic.folder, to: hold)
        try put("busy", BCDEpic.folder)
        await cloud.check(app)
        check(failed(cloud) && writes == 0 && lists == 0)
        try fm.removeItem(at: BCDEpic.folder)
        try fm.moveItem(at: hold, to: BCDEpic.folder)
        check(try Data(contentsOf: BCDEpicCloud.storeURL) == saved)
        if restore {
            event = "restore"
            await hit("restore")
        }
        await cloud.check(app)
        check(cloud.state(app).verdict == (restore ? .conflict : .inSync))
        check(writes == (restore ? 0 : 2))
    }

    // Fill the aggregate store with ordinary save paths. Size the final
    // game's dictionary and one filename to stop exactly at the requested byte.
    static func filledStore(slack: Int, nested: Bool = false) throws -> [String: BCDEpicCloudRecord] {
        // Flat filenames and Windows separators give the old and new
        // encoders the same starting size, even with no bytes to spare.
        var original = legacyRecord()
        original.config?.folder = rule.replacingOccurrences(of: "/", with: "\\")
        let hash = original.baseline!.device["save.dat"]!
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let limit = BCDEpicCloudStore.maxBytes - slack
        let directory = nested ? "Profiles/Slot1/" : "Profiles-Slot1-"
        func game(_ count: Int, padding: Int = 0) -> BCDEpicCloudRecord {
            var files = [String: String]()
            for i in 0..<count {
                let prefix = i == 0 ? String(repeating: "a", count: padding) : ""
                files[directory + "\(prefix)checkpoint_\(10000 + i).sav"] = hash
            }
            var record = original
            record.baseline = EpicSaveBaseline(device: files, cloud: files, snapshot: original.baseline?.snapshot)
            return record
        }
        func cost(_ record: BCDEpicCloudRecord) throws -> Int {
            try encoder.encode(["Game100": record]).count - 1
        }
        let full = game(1800)
        let block = try cost(full), one = try cost(game(1)), step = try cost(game(2)) - one
        var records = [app: original]
        var size = try encoder.encode(records).count
        while size + block + one <= limit {
            records["Game\(100 + records.count)"] = full
            size += block
        }
        let count = (limit - size - one) / step + 1
        let spare = limit - size - one - (count - 1) * step
        check((1...1800).contains(count) && spare / 2 < 128)
        let key = "Game\(100 + records.count)" + (spare.isMultiple(of: 2) ? "" : "0")
        records[key] = game(count, padding: spare / 2)
        return records
    }

    // Free space without first retrying the original game. A new controller
    // must know which folder was selected before the failed migration.
    static func afterForget(_ forgotten: String, restore: Bool) async throws {
        try prepare("")
        try put("LOCAL", alpha.appendingPathComponent(slot))
        automaticUpload = false
        let url = BCDEpicCloud.storeURL
        let original = try filledStore(slack: 63)
        check(BCDEpicCloudStore.save(original, to: url))
        let before = try Data(contentsOf: url)
        let first = BCDEpicCloud.open()
        await first.check(app)
        check(failed(first) && lists == 0 && writes == 0)
        check(try Data(contentsOf: url) == before)
        first.forget(forgotten)
        let saved = BCDEpicCloudStore.load(url)
        check(saved.count == 15 && saved[forgotten] == nil)
        check(saved.allSatisfy { $0.key == app || original[$0.key] == $0.value })
        if restore {
            event = "restore"
            await hit("restore")
        }
        let next = BCDEpicCloud.open()
        await next.syncNow(app)
        check(next.state(app).verdict == (restore ? .conflict : .inSync))
        check(writes == (restore ? 0 : 2))
        if forgotten != app {
            check(saved[app]?.baselineFolder != nil && saved[app]?.baseline == original[app]?.baseline)
        }
    }

    static func failedForget() async throws {
        try prepare("")
        let original = legacyRecord()
        let url = BCDEpicCloud.storeURL
        check(BCDEpicCloudStore.save([app: original, "Game1": original, "Game2": original], to: url))
        let cloud = BCDEpicCloud.open()
        let hold = LibraryModel.root.appendingPathComponent("hold")
        try fm.moveItem(at: BCDEpic.folder, to: hold)
        try put("busy", BCDEpic.folder)
        await cloud.check(app)
        check(failed(cloud) && lists == 0)
        cloud.forget("Game1")
        try fm.removeItem(at: BCDEpic.folder)
        try fm.moveItem(at: hold, to: BCDEpic.folder)
        check(BCDEpicCloudStore.load(url).count == 3)
        event = "restore"
        await hit("restore")
        cloud.forget("Game2")
        check(BCDEpicCloudStore.load(url).count == 1)
        let next = BCDEpicCloud.open()
        await next.check(app)
        check(next.state(app).verdict == .conflict && writes == 0)
    }

    // For this rule Alpha's digest has a Base64 slash and Beta's has none.
    // Both bindings must fit in 64 bytes, and neither may fit in 63.
    static func profileSpace(_ slack: Int) async throws {
        try prepare("", folder: "{AppData}/Slot")
        let path = "AppData/Local/Slot/save.dat"
        try put("RESTORED", beta.appendingPathComponent(path))
        let zip = try SaveBackup.backup().url
        try fm.removeItem(at: beta)
        try put("LOCAL", alpha.appendingPathComponent(path))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_400_000_000)],
                             ofItemAtPath: alpha.appendingPathComponent("AppData").path)
        let url = BCDEpicCloud.storeURL
        let initial = try filledStore(slack: slack)
        check(BCDEpicCloudStore.save(initial, to: url))
        let before = try Data(contentsOf: url)
        check(before.count == BCDEpicCloudStore.maxBytes - slack)
        let first = BCDEpicCloud.open()
        await first.check(app, automatic: false)
        check(slack == 64 ? first.state(app).verdict == .upload : failed(first))
        let restored = try await BCDGamePageLive().restoreSaves(from: zip)
        check(restored == 1 && SteamCloudPaths.userFolder(drive: drive)?.url.lastPathComponent == "Beta")
        let retry = BCDEpicCloud.open()
        await retry.syncNow(app)
        check(slack == 64 ? retry.state(app).verdict == .conflict : failed(retry))
        let after = try Data(contentsOf: url)
        check(writes == 0 && (slack == 64 ? after.count == before.count + 64 : after == before))
        var saved = BCDEpicCloudStore.load(url)
        saved[app]?.baselineFolder = nil
        check(saved == initial)
    }

    static func rollbackLimit() throws {
        try prepare("")
        let url = BCDEpicCloud.storeURL
        check(BCDEpicCloudStore.save([app: legacyRecord()], to: url))
        let original = try Data(contentsOf: url)
        let nested = try filledStore(slack: 64, nested: true)
        let compact = JSONEncoder()
        compact.outputFormatting = .withoutEscapingSlashes
        check(try compact.encode(nested).count == BCDEpicCloudStore.maxBytes - 64)
        check(try JSONEncoder().encode(nested).count > BCDEpicCloudStore.maxBytes)
        check(!BCDEpicCloudStore.save(nested, to: url))
        check(try Data(contentsOf: url) == original)
    }

    static func storeLimit(_ slack: Int) async throws {
        try prepare("")
        try put("NET", alpha.appendingPathComponent(slot))
        let url = BCDEpicCloud.storeURL
        let records = try filledStore(slack: slack)
        BCDEpicCloudStore.save(records, to: url)
        let initial = try Data(contentsOf: url)
        check(records.count == 16 && initial.count == BCDEpicCloudStore.maxBytes - slack)
        check(BCDEpicCloudStore.load(url) == records)
        let cloud = BCDEpicCloud.open()
        await cloud.check(app)
        let saved = try Data(contentsOf: url)
        let loaded = BCDEpicCloudStore.load(url)
        check(writes == 0 && loaded.count == records.count)
        if slack == 64 {
            check(saved.count == BCDEpicCloudStore.maxBytes && cloud.state(app).verdict == .inSync)
            check(loaded[app]?.baseline == records[app]?.baseline)
        } else {
            check(failed(cloud) && lists == 0 && saved == initial && loaded == records)
            try put("LOCAL", alpha.appendingPathComponent(slot))
            let retry = BCDEpicCloud.open()
            await retry.syncNow(app)
            check(failed(retry) && writes == 0 && lists == 0)
            check(try Data(contentsOf: url) == initial)
        }
    }
}
