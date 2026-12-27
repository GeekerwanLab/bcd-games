#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Exercise the EA action hook up to enqueue, without an account, game files or network."""
import os
from pathlib import Path
from string import Template
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "app/Madeira"
store = (app / "BCDEA/BCDLiveStoreEA.swift").read_text()
library = (app / "SwiftEA/EALibrary.swift").read_text()


def declaration(source, signature):
    start = source.index(signature)
    depth = 0
    for i in range(source.index("{", start), len(source)):
        depth += (source[i] == "{") - (source[i] == "}")
        if depth == 0:
            return source[start:i + 1]
    raise ValueError(signature)


# Use the real download type and install/repair decisions. Record the request
# before the queue starts any work.
program = Template(r"""
import Foundation
$action
struct EADownloadProgress: Equatable {}
final class EALibrary {
    static let shared = EALibrary()
    static let enabled = true
    let installed = ["installed": true]
    var downloads: [String: Download] = [:]
    var requests: [(String, Download.Kind)] = []
    $download
    $install
    $repair
    func enqueue(_ id: String, kind: Download.Kind) { requests.append((id, kind)) }
    func pause(_ id: String) { fatalError() }
    func cancel(_ id: String) { fatalError() }
    func uninstall(_ id: String) { fatalError() }
}
struct BCDLiveStore {
    $game
    $dispatch
}

typealias Download = EALibrary.Download
var failures = 0
func check(_ action: BCDEAAction, _ id: String, _ prior: Download?, _ expected: Download.Kind) {
    let ea = EALibrary.shared
    ea.downloads = ["other": Download(kind: .repair, state: .paused)]
    ea.downloads[id] = prior
    ea.requests = []
    let handled = BCDLiveStore().ea(action, "ea." + id)
    let ok = handled && ea.requests.count == 1 && ea.requests[0] == (id, expected)
    if !ok { failures += 1 }
    let before = prior.map { job in "\(job.kind) \(job.state)" } ?? "none"
    print(ok ? "PASS" : "FAIL", action, id, before, "expected", expected, "got", ea.requests)
}

for state in [Download.State.paused, .failed("fixture")] {
    check(.resume, "installed", Download(kind: .repair, state: state), .repair)
    check(.resume, "installed", Download(kind: .update, state: state), .update)
    check(.resume, "new", Download(kind: .install, state: state), .install)
}
check(.resume, "new", nil, .install)
check(.resume, "installed", nil, .update)
check(.install, "new", nil, .install)
check(.update, "installed", Download(kind: .repair, state: .paused), .update)
check(.repair, "installed", nil, .repair)
exit(failures == 0 ? 0 : 1)
""").substitute(
    action=declaration(store, "enum BCDEAAction"),
    download=declaration(library, "struct Download:"),
    install=declaration(library, "func install(_ id:"),
    repair=declaration(library, "func repair(_ id:"),
    game=declaration(store, "static func eaGame("),
    dispatch=declaration(store, "func ea(_ action:"),
)

with tempfile.TemporaryDirectory(prefix="ea-resume-") as folder:
    main = Path(folder) / "main.swift"
    exe = Path(folder) / "check"
    main.write_text(program)
    subprocess.run(["nice", "-n", "17", os.environ.get("SWIFTC") or "swiftc", "-O", "-j1", "-num-threads", "1",
                    "-swift-version", "5", main, "-o", exe], check=True)
    raise SystemExit(subprocess.run(["nice", "-n", "17", exe]).returncode)
