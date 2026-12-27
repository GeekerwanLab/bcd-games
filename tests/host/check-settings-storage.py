#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run Settings storage and .NET callbacks in a controlled order on a macOS host.

Uses the live backends' methods and Combine publishers with in-memory mounts,
sizes and installation events. No game, real folders, downloads or device.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile


APP = Path(__file__).resolve().parents[2] / 'app/Madeira'


def span(source, start, stop):
    first = source.index(start)
    return source[first:source.index(stop, first)]


def fixture():
    live = (APP / 'BCDSettingsLive.swift').read_text()
    page = (APP / 'BCDSettingsSections.swift').read_text()
    headers = live[:live.index('import SwiftUI')] + page[:page.index('import SwiftUI')]
    rows = (span(page, 'struct BCDStorageItem:', '@MainActor protocol BCDStorageBackend:')
            + span(page, 'struct BCDExternalDrive:', 'extension BCDStorageBackend')
            + span(page, 'enum BCDMonoState:', 'struct BCDDotNetSettings<'))
    storage = (span(live, '@MainActor final class BCDStorageLive:', '    fileprivate static let prefixTools')
               + span(live, '    func setSteamInstallDrive(', '    private func folder(')
               + span(live, '    private let model = StorageModel()', '    @Published private(set) var savesBusy')
               + span(live[live.index('    private var scanToken = 0'):], '    init(', '    /// SaveBackup')
               + '    func refreshDriveFolders() {}\n}\n')
    # Omit the unrelated device volume query. The temporary test does no disk IO here.
    device = span(storage, '        let keys: Set<URLResourceKey>', '\n        }') + '\n        }'
    assert 'NSHomeDirectory()' in device
    storage = storage.replace(device, '')
    dot_net = span(live, '@MainActor final class BCDDotNetLive:', '// MARK: - Visual C++ runtime')
    factory = span(live, 'static func make() -> BCDSettingsBackends', '/// The engine options')
    storage_init = re.search(r'storage:\s*(BCDStorageLive\([^)]*\))', factory)[1]
    assert factory.count('BCDDotNetLive()') == 1
    return headers + STUBS + rows + storage + dot_net + TESTS.replace('NEW_STORAGE', storage_init)


STUBS = r'''
import Foundation
import Combine
import Dispatch
@MainActor protocol BCDStorageBackend: ObservableObject {}
struct Folder { var id = UUID(); let letter = "e"; let name = "Fixture" }
final class ExternalDrives: ObservableObject {
    static let shared = ExternalDrives()
    @Published var mounted: [UUID: URL] = [:]
    @Published var folders: [Folder] = []
    private(set) var steamInstallFolder: Folder?
    func setSteamInstalls(_ id: UUID?) { steamInstallFolder = folders.first { $0.id == id } }
}
extension URL {
    var freeSpace: Int64? { Jobs.value < 0 ? nil : Jobs.value }
    var volumeTotal: Int64? { Jobs.value < 0 ? nil : Jobs.value * 10 }
}
enum WineMonoPin { static let version = "example"; static let tarBytes: Int64 = 100 }
@MainActor final class WineMonoModel: ObservableObject {
    static let shared = WineMonoModel()
    static var downloaded = false
    static var runtime = URL(string: "fixture://mono/first")!
    static let bundled = false
    enum Phase { case idle, downloading(Double), installing(Double) }
    @Published var installed = false
    @Published var phase: Phase = .idle
    var error: String?
    func refresh() { installed = Self.downloaded }
    func remove() { Self.downloaded = false; refresh() }
    func install() { phase = .installing(0) }
    func finish() { Self.downloaded = true; phase = .idle; refresh() }
}
struct LogStore {
    static let shared = LogStore()
    func log(_ message: String) {}
}
final class StorageModel: ObservableObject {
    struct Item { let id: String, title: String, deletable: Bool }
    static var items = [Item]()
    static var cleared = [String]()
    func clear(_ item: Item) { Self.cleared.append(item.id) }
    @Published var busy = false
    var sizes = [String: Int64]()
    func refresh() {}
    static func size(of _: URL) -> Int64 { Jobs.scans += 1; return Jobs.value }
}
// Retain the real DispatchQueue.main, but start background jobs in the requested order.
enum DispatchQueue {
    static let main = Dispatch.DispatchQueue.main
    static func global(qos: DispatchQoS.QoSClass) -> Jobs.Type { Jobs.self }
}
enum Jobs {
    static var scans = 0
    static var value: Int64 = 0
    static var queue: [@Sendable () -> Void] = []
    static func async(execute body: @escaping @Sendable () -> Void) { queue.append(body) }
    @MainActor static func run(_ id: Int, _ result: Int64) async {
        precondition(queue.indices.contains(id))
        let body = queue.remove(at: id)
        await withCheckedContinuation { done in
            Dispatch.DispatchQueue.global(qos: .utility).async {
                value = result; body()
                Dispatch.DispatchQueue.main.async { done.resume() }
            }
        }
    }
    @MainActor static func all(_ result: Int64) async {
        while !queue.isEmpty { await run(0, result) }
    }
}
'''

TESTS = r'''
@main @MainActor struct Check {
    static var bad = 0
    static func check(_ condition: Bool, _ name: String, _ detail: String = "") {
        if !condition { bad += 1 }
        print(condition ? "ok" : "FAIL", name, detail)
    }
    static func main() async {
        let drives = ExternalDrives.shared, mono = WineMonoModel.shared
        let a = Folder(), b = Folder(), one = URL(string: "fixture://one/folder")!, two = URL(string: "fixture://two/folder")!
        let dotNet = BCDDotNetLive()
        let storage = NEW_STORAGE
        check(Jobs.queue.isEmpty, "constructing settings starts no scans")
        StorageModel.items = [
            .init(id: "logs", title: "logs", deletable: true),
            .init(id: "drive", title: "drive", deletable: false),
        ]
        for key in ["logs", "drive", "mono", "unknown"] { storage.clear(key) }
        check(StorageModel.cleared == ["logs"], "only clearable items are forwarded")
        StorageModel.items = []

        drives.folders = [a]; drives.mounted = [a.id: one]
        storage.refresh()
        drives.folders.append(b); drives.mounted[b.id] = two
        storage.setSteamInstallDrive(b.id.uuidString)
        storage.refresh()
        await Jobs.run(1, 200)
        check(storage.externalDrives.map(\.free) == [200, 200], "current two drives")
        await Jobs.run(0, 100)
        check(
            storage.externalDrives.map(\.free) == [200, 200], "older one-drive result arrives last",
            "\(storage.externalDrives.map { $0.free ?? -1 })")
        drives.mounted.removeValue(forKey: a.id)
        storage.refresh()
        check(!storage.externalDrives[0].connected && storage.externalDrives[0].free == nil, "detached one of two drives")
        drives.mounted[a.id] = one
        storage.refresh()
        check(
            storage.externalDrives[0].free == nil, "same volume reconnected while another remains",
            "\(storage.externalDrives[0].free ?? -1)")
        await Jobs.run(1, 222); await Jobs.run(0, 110)
        check(storage.externalDrives.map(\.free) == [222, 222], "partial detach completion ignored")
        check(storage.steamInstallDrive == b.id.uuidString, "measurement preserves selected install drive")
        storage.setSteamInstallDrive("")
        check(storage.steamInstallDrive.isEmpty, "install target can return to this device")
        drives.mounted[a.id] = two
        check(storage.externalDrives.first?.free == nil, "same registration moved before refresh")
        storage.refresh()
        drives.folders = []; drives.mounted = [:]; storage.refresh()
        await Jobs.all(345)
        check(storage.externalDrives.isEmpty, "all removed")
        drives.folders = [a]; drives.mounted[a.id] = one; storage.refresh()
        check(storage.externalDrives.first?.free == nil, "reopened drive has no removed reading")
        await Jobs.all(444)
        check(storage.externalDrives.first?.total == 4440, "reopened measured")
        storage.refresh(); storage.refresh()
        await Jobs.run(1, 678); await Jobs.run(0, 555)
        check(storage.externalDrives.first?.free == 678, "newest refresh of same drive")
        storage.refresh()
        await Jobs.all(-1)
        check(
            storage.externalDrives[0].free == nil && storage.externalDrives[0].total == nil,
            "unavailable capacity clears old values")
        drives.folders = []; drives.mounted = [:]; storage.refresh()

        WineMonoModel.downloaded = true; mono.refresh()
        dotNet.refresh(); storage.refresh()
        dotNet.remove()
        await Jobs.all(111)
        check(
            dotNet.installedBytes == nil && storage.items.isEmpty, "removed runtime rejects old result",
            "\(dotNet.installedBytes ?? -1)")
        dotNet.install(); mono.finish()
        check(dotNet.state == .installed(version: "example"), "installed state")
        check(
            dotNet.installedBytes == nil && storage.items.first?.bytes == nil, "reinstall hides removed size",
            "\(dotNet.installedBytes ?? -1),\(storage.items.first?.bytes ?? -1)")
        await Jobs.all(222)
        check(dotNet.installedBytes == 222 && storage.items.first?.bytes == 222, "finished install measures without page switch")
        check(Jobs.queue.isEmpty, "freshly installed size settled")
        var updates = 0
        let watch = storage.objectWillChange.sink { _ in updates += 1 }
        mono.phase = .installing(0.5); mono.phase = .idle
        check(Jobs.queue.isEmpty, "progress alone does not measure again")
        let old = Jobs.scans
        dotNet.refresh(); storage.refresh(); dotNet.refresh(); storage.refresh()
        check(Jobs.queue.count == 1, "concurrent pages share measurement", "scheduled=\(Jobs.queue.count)")
        await Jobs.all(333)
        check(
            dotNet.installedBytes == 333 && storage.items.first?.bytes == 333 && Jobs.scans - old == 1,
            "one traversal during four refreshes", "scans=\(Jobs.scans-old)")
        check(updates > 0, "storage page notified when shared measurement finishes")
        watch.cancel()
        dotNet.refresh(); dotNet.remove(); dotNet.install(); mono.finish(); dotNet.refresh()
        await Jobs.run(Jobs.queue.count - 1, 555); await Jobs.all(444)
        check(
            dotNet.installedBytes == 555 && storage.items.first?.bytes == 555, "same path after reinstall rejects old completion",
            "\(dotNet.installedBytes ?? -1),\(storage.items.first?.bytes ?? -1)")
        dotNet.refresh(); WineMonoModel.runtime = URL(string: "fixture://mono/second")!; dotNet.refresh()
        await Jobs.run(Jobs.queue.count - 1, 777); await Jobs.all(666)
        check(dotNet.installedBytes == 777, "different path rejects old completion", "\(dotNet.installedBytes ?? -1)")
        dotNet.refresh()
        WineMonoModel.downloaded = false
        await Jobs.all(891)
        check(dotNet.installedBytes == nil, "missing runtime rejects in-flight result before status notification")
        WineMonoModel.downloaded = true
        weak var retainedStorage: BCDStorageLive?
        weak var retainedMono: BCDDotNetLive?
        do {
            let dotNet = BCDDotNetLive()
            let storage = NEW_STORAGE
            retainedStorage = storage; retainedMono = dotNet
            drives.folders = [a]; drives.mounted = [a.id: one]; storage.refresh(); dotNet.refresh()
        }
        check(retainedStorage == nil && retainedMono == nil, "pending work does not retain backends")
        let scans = Jobs.scans
        await Jobs.all(888)
        check(Jobs.scans == scans, "discarded page starts no queued traversal")
        print("failed", bad)
        if bad != 0 { exit(1) }
    }
}
'''

def main():
    if sys.platform != 'darwin':
        print('Settings capacity test needs macOS and Combine')
        return
    with tempfile.TemporaryDirectory() as folder:
        driver = Path(folder) / 'Storage.swift'
        binary = Path(folder) / 'check'
        driver.write_text(fixture())
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-j', '1',
                        '-num-threads', '1', str(driver), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True, timeout=30)


if __name__ == '__main__':
    main()
