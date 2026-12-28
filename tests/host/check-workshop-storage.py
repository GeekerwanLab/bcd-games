#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Offline Swift host check. Keep the queue and storage guards, substitute network and disk work."""
import os
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
model = (app / "BCDSteamWorkshop/SteamWorkshopModel.swift").read_text(encoding="utf-8")
owned = (app / "SteamOwnedLibrary.swift").read_text(encoding="utf-8")


def section(text, start, end=None):
    i = text.index(start)
    if end is not None:
        return text[i:text.index(end, i)]
    return text[i:text.index("\n    }", i)] + "\n    }\n"


queue_methods = "".join(section(model, name) for name in (
    "    func download(_ item:", "    func cancel(", "    private func runQueue()"))
source = """
import Combine
import Darwin
@MainActor var failures = 0
@MainActor func expect(_ ok: Bool, _ message: String) {
    if !ok {
        print("FAIL", message)
        failures += 1
    }
}
struct SteamWorkshopItem {
    let id: UInt64
    var appID: UInt32 = 0
    let downloadable = true
}
typealias SteamDownloadProgress = Int
@MainActor enum Storage {
    struct Cloud { enum Phase { case checking }; let phase: Phase }
    static var hasActiveDownload = false
    static let cloudBusy = [Int](), deleting = [Int](), cloud = [Int: Cloud]()
""" + "    static " + section(owned, "var hasStorageWork: Bool") + """
}
@MainActor final class SteamWorkshopModel {
    static let shared = SteamWorkshopModel()
    func steamApps(_ id: UInt32) -> UInt32? { id }
""" + section(model, "    enum Job:", "    /// Subscribe and unsubscribe") + """
    private var current: UInt64?
""" + queue_methods + """
    private func run(_ item: SteamWorkshopItem) async {
        jobs[item.id] = .active(0)
        expect(Storage.hasStorageWork, "active")
        if item.id == 1 {
            jobs[item.id] = .failed("offline")
        } else {
            cancel(item.id)
            expect(jobs.isEmpty && Storage.hasStorageWork, "worker still draining")
        }
    }
""" + section(model, "    func remove(_ item:", "        do {") + """
        expect(steamApps == appID && Storage.hasStorageWork, "removal before disk work")
    }
    func check() async {
        let a = SteamWorkshopItem(id: 1), b = SteamWorkshopItem(id: 2)
        download(a, appID: 42)
        expect(Storage.hasStorageWork, "queued")
        await worker?.value
        expect(jobs[1] == .failed("offline") && !Storage.hasStorageWork, "failed row is idle")
        cancel(1)
        download(b, appID: 42)
        await worker?.value
        expect(!Storage.hasStorageWork, "stopped")
        await remove(a, appID: 42)
        expect(!Storage.hasStorageWork, "removed")
        Storage.hasActiveDownload = true
        expect(Storage.hasStorageWork, "unrelated download")
    }
}
@main enum Test {
    @MainActor static func main() async {
        await SteamWorkshopModel.shared.check()
        if failures > 0 { exit(1) }
    }
}
"""

with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "Probe.swift"
    path.write_text(source, encoding="utf-8")
    exe = path.with_suffix("")
    subprocess.run([os.getenv("SWIFTC", "swiftc"), "-swift-version", "5", "-parse-as-library",
                    str(path), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True, timeout=15)
print("Workshop storage checks passed")
