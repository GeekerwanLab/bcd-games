#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run the Workshop queue, disk writes and card status against a synthetic two-chunk item."""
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

here = Path(__file__).resolve().parent
app = here.parents[1] / "app/Madeira"
shop = app / "BCDSteamWorkshop"


def part(body, first, end):
    start = body.index(first)
    return body[start:body.index(end, start)]


def block(body, signature):
    return part(body, signature, "\n}") + "\n}\n"


depot = (app / "SwiftSteam/Content/DepotDownloader.swift").read_text()
manifest = (app / "SwiftSteam/Content/DepotManifest.swift").read_text()
install = (app / "SteamInstall.swift").read_text()
proto = (app / "SwiftSteam/Proto/SteamProtoMessages.swift").read_text()
store = (app / "BCDStore.swift").read_text()
page = (app / "BCDGamePage.swift").read_text()

# Substitute the service lookup. Keep prepare, checkExisting, journal I/O and the task group.
run = depot[depot.index("// MARK: - Steam Workshop items"):]
run = run.replace(part(run, "        depotCache = nil", "        let plan = DepotPlan"), """
        let key = Data(), pool = [String](), auth = [String: String]()
        let manifest = Fixture.manifest(depot: appID, version: manifestGID)
""")
logic = "import CommonCrypto\nimport Foundation\nimport Combine\n"
logic += part(proto, "enum ProtoWireType:", "// MARK: - CMsgProtoBufHeader")
logic += part(manifest, "struct DepotManifest {", "    // MARK: - Parsing") + "}\n"
logic += "enum SteamInstallFiles {\n" + part(install, "    nonisolated static func safeRelativePath(", "    /// The `AppState`") + "}\n"
logic += block(page, "struct BCDGameQuestion:") + block(page, "struct BCDGameError:")
logic += part(store, "enum BCDFormat {", "    static func ago(") + "}\n"
logic += block(depot, "struct SteamDownloadProgress:") + block(depot, "final class JournalWriter {")
logic += block(depot, "final class ChunkDigestCheck:") + block(depot, "extension URL {")
logic += "@MainActor final class DepotDownloader {\n" + part(depot, "    struct DepotPlan:", "    // MARK: - Chunks") + "}\n" + run
logic += (shop / "SteamWorkshopModel.swift").read_text()
logic += """
extension SteamWorkshopModel {
    func settled() async {
        while let task = worker { await task.value }
    }
}
"""
with tempfile.TemporaryDirectory(prefix="workshop-resume-") as tmp:
    work = Path(tmp)
    source = work / "Logic.swift"
    source.write_text(logic)
    exe = work / "check"
    subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", "-O", "-whole-module-optimization",
                    "-j", "1", "-num-threads", "1", source, shop / "BCDWorkshopLive.swift", shop / "SteamWorkshopFiles.swift",
                    app / "BCDWorkshop.swift", app / "SteamKeyValues.swift", app / "SwiftSteam/Core/SteamError.swift",
                    here / "steam_workshop_resume_checks.swift", "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=60)
