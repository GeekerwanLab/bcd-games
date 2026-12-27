#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Replay Home/Game Page free-space updates with synthetic drives and ordered callbacks."""
from pathlib import Path
import shutil
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
live = (app / "BCDLiveStore.swift").read_text()
drives = (app / "ExternalDrives.swift").read_text()


def section(source, start, stop):
    begin = source.index(start)
    return source[begin:source.index(stop, begin)]


# Carry each source file's licence and attribution with its extracted code.
def notices(source):
    return source[:source.index("\nimport ")]


# Run the real drive selector and the external-storage portion of refreshSystem.
selector = section(drives, "    var externalInstallTarget:", "    /// Sends BCD's Steam downloads")
refresh = section(live, "        // The drive a Steam game's", "    /// The free room, from a rebuild")
measure = section(live, "    private var storageAsked =", "    private var storageKey =")
swift = r'''
import Foundation

struct ExternalFolder {
    var id = UUID()
    let name: String
    var steamInstalls: Bool?
}
@MainActor final class ExternalDrives {
    static let shared = ExternalDrives()
    var folders: [ExternalFolder] = []
    var mounted: [UUID: URL] = [:]
''' + notices(drives) + selector + r'''
}
enum MadeiraDock {
    static let drive = URL(fileURLWithPath: "/synthetic", isDirectory: true)
}
struct System: Equatable {
    var externalDriveName: String?
    var freeExternalBytes: Int64?
    var installsToExternal = false
}
@MainActor final class Store { var system = System() }

#if TEST_QUEUE
@MainActor final class DispatchQueue {
    enum QoS { case utility }
    static let worker = DispatchQueue(), main = DispatchQueue()
    static func global(qos: QoS) -> DispatchQueue { worker }
    var work: [@MainActor () -> Void] = []
    func async(_ body: @escaping @MainActor () -> Void) { work.append(body) }
    func run(_ index: Int = 0) { if work.indices.contains(index) { work.remove(at: index)() } }
    static var bytes: Int64?
    static var reads: [URL] = []
}
extension URL {
    @MainActor var freeSpace: Int64? {
        DispatchQueue.reads.append(self)
        return DispatchQueue.bytes
    }
}
#else
extension URL { var freeSpace: Int64? { nil } }
#endif

@MainActor final class Panel {
    let store = Store()
    func refreshSystem() {
        var system = store.system
''' + notices(live) + refresh + measure + r'''
}

#if TEST_QUEUE
@main enum Tests {
    @MainActor static func main() {
        let drives = ExternalDrives.shared, worker = DispatchQueue.worker, main = DispatchQueue.main
        let a = ExternalFolder(name: "A"), b = ExternalFolder(name: "B", steamInstalls: true)
        let first = URL(fileURLWithPath: "/synthetic/one", isDirectory: true)
        let second = URL(fileURLWithPath: "/synthetic/two", isDirectory: true)
        var count = 0, failed = 0
        func check(_ value: Bool, _ label: String) {
            count += 1
            if !value { failed += 1 }
            print(value ? "PASS" : "FAIL", label)
        }
        func start() -> Panel {
            worker.work.removeAll()
            main.work.removeAll()
            DispatchQueue.reads = []
            drives.folders = [a,b]
            drives.mounted = [a.id: first]
            let panel = Panel()
            panel.refreshSystem()
            return panel
        }
        func read(_ bytes: Int64?, _ index: Int = 0) {
            DispatchQueue.bytes = bytes
            worker.run(index)
        }
        do {
            let p = start()
            check(p.store.system == System(externalDriveName: "A"), "offline preference falls back to A")
            for _ in 0..<12 { p.refreshSystem() }
            check(worker.work.count == 1 && DispatchQueue.reads.isEmpty, "coalesce A without reading inline")
            drives.mounted[b.id] = second
            p.refreshSystem()
            check(worker.work.count == 2, "B starts while A sleeps")
            read(900,1)
            check(DispatchQueue.reads.last?.path == "/synthetic/External/B/SteamLibrary/steamapps",
                  "measure the selected Steam library on the worker")
            check(p.store.system.freeExternalBytes == nil, "publication waits for main queue")
            main.run()
            check(p.store.system == System(externalDriveName:"B",freeExternalBytes:900,installsToExternal:true),
                  "B publishes without another refresh")
            read(100); main.run()
            check(p.store.system.freeExternalBytes == 900, "late A cannot overwrite B")
            drives.folders[1].steamInstalls = nil
            p.refreshSystem()
            check(p.store.system.freeExternalBytes == 100 && !p.store.system.installsToExternal, "reuse A only on same mount")
            read(nil); main.run()
            check(p.store.system.freeExternalBytes == nil, "unknown capacity clears the cached result")
        }
        do {
            let p = start()
            read(111); main.run()
            drives.mounted[a.id] = second
            p.refreshSystem()
            check(p.store.system.freeExternalBytes == nil, "same registration at new path has no stale bytes")
            read(222); main.run()
            check(p.store.system.freeExternalBytes == 222, "new path publishes")
            let replacement = ExternalFolder(name:"A")
            drives.folders = [replacement]
            drives.mounted = [replacement.id:second]
            p.refreshSystem()
            check(p.store.system.freeExternalBytes == nil, "same name and path with new registration invalidates cache")
        }
        for mode in 0...2 {
            let p = start()
            read(111)
            if mode == 0 { drives.mounted[a.id] = second }
            if mode == 1 {
                let replacement = ExternalFolder(name:"A")
                drives.folders = [replacement]
                drives.mounted = [replacement.id:first]
            }
            if mode == 2 {
                drives.mounted = [:]
                p.refreshSystem()
                check(p.store.system == System(), "disconnect clears selection")
                drives.mounted[a.id] = first
            }
            p.refreshSystem()
            check(worker.work.count == 1, "new measurement after replacement \(mode)")
            main.run()
            check(p.store.system.freeExternalBytes == nil, "reject old callback \(mode)")
            p.refreshSystem()
            check(worker.work.count == 1, "old completion does not release new work \(mode)")
            read(222); main.run()
            check(p.store.system.freeExternalBytes == 222, "replacement returns \(mode)")
        }
        do {
            let p = start()
            read(111)
            drives.mounted[a.id] = second
            main.run()
            check(p.store.system.freeExternalBytes == nil, "mount changed before its refresh notification")
        }
        for reverse in [false, true] {
            let p = start()
            drives.mounted[b.id] = second
            p.refreshSystem()
            drives.folders[1].steamInstalls = nil
            p.refreshSystem()
            check(worker.work.count == 2, "A to B to A coalesces each drive")
            read(100); read(900)
            main.run(reverse ? 1 : 0); main.run()
            check(p.store.system == System(externalDriveName:"A", freeExternalBytes:100),
                  "A wins in either callback order")
            drives.folders[1].steamInstalls = true
            p.refreshSystem()
            check(p.store.system.freeExternalBytes == 900 && worker.work.count == 1,
                  "idle B keeps its own cache and refreshes again")
        }
        do {
            let p = start()
            read(111)
            drives.mounted[a.id] = second
            p.refreshSystem()
            read(222)
            main.run(1); main.run()
            check(p.store.system.freeExternalBytes == 222, "old reply cannot overwrite new reading")
        }
        do {
            var p: Panel? = start()
            let old = { [weak p] in p }
            p = nil
            check(old() == nil, "sleeping drive does not retain the panel")
        }
        print("\(count) checks, \(failed) failures")
        if failed != 0 { exit(1) }
    }
}
#endif
'''

compiler = shutil.which("swiftc")
if not compiler:
    raise SystemExit("swiftc is required for the host checks")
with tempfile.TemporaryDirectory() as folder:
    src = Path(folder) / "Panel.swift"
    test = Path(folder) / "Panel"
    src.write_text(swift)
    args = [compiler, "-j1", "-swift-version", "5", "-parse-as-library", str(src)]
    # Also check real Dispatch types. The deterministic queue only runs synthetic reads.
    sdk = subprocess.run(args + ["-typecheck", "-warnings-as-errors"], timeout=90)
    subprocess.run(args + ["-DTEST_QUEUE", "-o", str(test)], check=True, timeout=90)
    result = subprocess.run([str(test)], timeout=30)
    raise SystemExit(result.returncode or sdk.returncode)
