#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
# Modified 2026-12-27 for GLaDiOS. Exercise the live conflict confirmation hook.
"""Run the game page's cloud buttons against the offline sync fixture."""
import argparse
from contextlib import nullcontext
import os
from pathlib import Path
import subprocess
import tempfile

HOST = Path(__file__).resolve().parent
APP = HOST.parents[1] / "app/Madeira"
EPIC = APP / "BCDEpic"


def part(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


def replace(text, old, new):
    if text.count(old) != 1:
        raise SystemExit(f"Expected one occurrence of {old!r} in the host sources")
    return text.replace(old, new)


def prepare(work):
    # Use the production rules, row type and cloud menu right up to the view layout.
    page = (APP / "BCDGamePage.swift").read_text()
    rules = part(page, "// MARK: - The page's rules", "// MARK: - Opening the page")
    row = part(page, "struct BCDGameRow:", "struct BCDGameSection:")
    menu = part(page, "    private func cloudPage(", "        let files = d.cloudConflicts")
    (work / "Page.swift").write_text(page[:page.index("import Combine")] +
        "import Combine\nimport Foundation\nimport SwiftUI\n" + rules + row +
        "@MainActor func rows(_ model: BCDGamePageModel, _ cloud: BCDCloudSaves) -> [BCDGameRow] {" +
        menu.split("{", 1)[1] + "return rows\n}\n")

    # Let the existing host page backend forward cloud settings through the live hook.
    backend = (HOST / "bcd_game_page_checks.swift").read_text()
    backend = backend[:backend.index("@MainActor final class Recorder")] + part(
        backend, "@MainActor final class Backend", "var failures = 0")
    live = (APP / "BCDGamePageLive.swift").read_text()
    hook = part(live, "if storeCloudSet(", "\n").split("//")[0].rstrip()
    backend = replace(backend, "var d = shown", "var d = shown\n        storeCloudDetails(game, entry(for: game)!, into: &d)")
    backend = replace(backend, "func set(_ setting:", part(live, "func setLine(", "// MARK: What the page shows") +
                      "func set(_ setting:")
    log = part(backend, 'calls.append("set ', " }")
    backend = replace(backend, log, log + "\n        " + hook)
    keep = part(live, "if storeCloudKeep(", "\n").rstrip()
    log = part(backend, 'calls.append("keep ', " }")
    backend = replace(backend, log, log + "\n        " + keep)
    (work / "Backend.swift").write_text(backend)

    # Reuse the sync tests' in-memory service and installation with actual setting precedence.
    runs = (HOST / "epic-cloud/runs.swift").read_text()
    runs = replace(runs, "@main @MainActor enum Runs", "@MainActor enum Runs")
    runs = replace(runs, "struct LibraryEntry {", "struct LibraryEntry { var gameConfigText: String?;")
    flag = part((EPIC / "BCDEpicStart.swift").read_text(), "    static func flag(", "    func record(forEntry")
    (work / "Fixture.swift").write_text(replace(runs, part(runs, "    static func flag(", "    let api ="), flag))

    # Redirect all on-disk state, including config and backup roots, into the scratch directory.
    docs = "FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)"
    support = "FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first"
    scratch = "URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()"
    caller = (EPIC / "BCDEpicCloud.swift").read_text()
    (work / "Controller.swift").write_text(replace(caller, docs + "[0]", "BCDEpic.folder"))
    profile = (APP / "GameProfiles.swift").read_text().split("// MARK: The curated switches")[0] + "}\n"
    (work / "Profile.swift").write_text(replace(profile, support, f"Optional({scratch})"))
    config = (APP / "MadeiraConfig.swift").read_text()
    config = config[:config.index("    static func get(")] + config[config.index("    static func flag("):]
    (work / "Config.swift").write_text(replace(config, docs + ".first", scratch))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keep", action="store_true", help="keep generated sources and test data")
    keep = parser.parse_args().keep
    with (nullcontext(tempfile.mkdtemp()) if keep else tempfile.TemporaryDirectory()) as tmp:
        work = Path(tmp).resolve()
        if keep:
            print(f"Scratch: {work}", flush=True)
        prepare(work)
        exe = work / "switch"
        subprocess.run([os.environ.get("SWIFTC") or "swiftc", "-parse-as-library", "-swift-version", "5",
                        "-D", "IDECK_PREVIEW", "-o", exe, *sorted(work.glob("*.swift")),
                        APP / "BCDStore.swift", APP / "BCDGameDLC.swift", EPIC / "BCDGamePageLiveCloud.swift",
                        EPIC / "BCDEpicCloudCore.swift", EPIC / "EpicFormats.swift", EPIC / "EpicCloudSaves.swift",
                        HOST / "epic-cloud/switch.swift"], check=True)
        env = {k: v for k, v in os.environ.items() if k not in ("BCD_EPIC_CLOUD", "BCD_EPIC_CLOUD_AUTO_UPLOAD")}
        subprocess.run([exe, work], cwd=work, env=env, check=True, timeout=90)


if __name__ == "__main__":
    main()
