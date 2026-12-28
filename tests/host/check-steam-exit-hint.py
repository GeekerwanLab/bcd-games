#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Offline check for a late Steam hint after a different alert was dismissed."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--require-swift", action="store_true")
args = parser.parse_args()
swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
if sys.platform != "darwin" or not swiftc:
    sys.exit("swiftc on macOS required" if args.require_swift else 0)

source = (Path(__file__).resolve().parents[2] / "app/Madeira/Library.swift").read_text()


def between(start, end):
    at = source.index(start)
    return source[at:source.index(end, at)]


# Replay the actual read and publication closures in order, without relying on a slow disk.
fixture = r"""
import Foundation
import Combine
final class Step {
    static let read = Step(), main = Step()
    static func global(qos: DispatchQoS.QoSClass) -> Step { precondition(qos == .utility); return read }
    private var work: (() -> Void)?
    func async(_ action: @escaping () -> Void) { precondition(work == nil); work = action }
    func run() { let action = work; work = nil; action?() }
}
final class LogStore {
    static let shared = LogStore()
    let logFileURL = URL(fileURLWithPath: CommandLine.arguments[1])
    func log(_ message: String) {}
}
final class LibraryModel: ObservableObject {
    typealias DispatchQueue = Step
""" + between("@Published var error: String?", "@Published var sessionMessage") + between(
    "static var sessionsThisRun =", "/// CS_DEBUGGED") + between(
    "private func sayNoSteam(", "private func finish()") + r"""
    static func check() throws {
        var failures = 0, total = 0
        for local in [false, true] {
            let start = local ? "[bcd] library launch A.exe:" : "[steam-start] app=1 direct source=steam"
            try Data((start + "\nSteamAPI_Init() failed.\n").utf8).write(to: LogStore.shared.logFileURL)
            let hint = local ? SteamStartHint.localText : SteamStartHint.text
            func test(_ name: String, report: String? = nil, expect: String?,
                      prepare: (LibraryModel) -> Void = { _ in }, change: (LibraryModel) -> Void = { _ in }) {
                for beforeRead in [true, false] {
                    let model = LibraryModel()
                    model.error = report
                    prepare(model)
                    model.sayNoSteam(replacing: report, local: local)
                    if beforeRead { change(model) }
                    Step.read.run()
                    if !beforeRead { change(model) }
                    Step.main.run()
                    total += 1
                    if model.error != expect {
                        print("FAIL: \(name), local=\(local), beforeRead=\(beforeRead)")
                        failures += 1
                    }
                }
            }
            test("no exit report", expect: hint)
            test("original report", report: "Game closed", expect: hint)
            test("dismissed report", report: "游戏已退出", expect: nil, change: { $0.error = nil })
            test("new error", expect: "Offline", change: { $0.error = "Offline" })
            test("dismissed error", expect: nil, change: { $0.error = "Offline"; $0.error = nil })
            test("restart required", expect: nil, change: { $0.restartNotice = restartMessage })
            test("restart deferred", expect: nil, change: { $0.restartNotice = restartMessage; $0.restartNotice = nil })
            test("error already open", expect: nil,
                 prepare: { $0.error = "Offline" }, change: { $0.error = nil })
            test("restart already open", expect: nil,
                 prepare: { $0.restartNotice = restartMessage }, change: { $0.restartNotice = nil })
            // Defensive check for a fresh assignment with the same text, independent of Play policy.
            test("same wording", report: "游戏已退出", expect: "游戏已退出", change: { $0.error = "游戏已退出" })
            try Data(start.utf8).write(to: LogStore.shared.logFileURL)
            test("no matching line", report: "Game closed", expect: "Game closed")
        }
        print("Steam exit hints: \(total - failures)/\(total)")
        if failures != 0 { exit(1) }
    }
}
@main struct Main { static func main() throws { try LibraryModel.check() } }
""" + between("enum SteamStartHint {", "enum LibraryError:")

with tempfile.TemporaryDirectory(prefix="steam-exit-hint-") as tmp:
    file, exe = Path(tmp) / "Fixture.swift", Path(tmp) / "check"
    file.write_text(fixture)
    subprocess.run([swiftc, "-O", "-j1", "-num-threads", "1", "-parse-as-library", file, "-o", exe], check=True)
    sys.exit(subprocess.run([exe, Path(tmp) / "session.log"], timeout=30).returncode)
