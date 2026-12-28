# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run the downloader's real file preparation, journal and local verification offline."""
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1] / "app/Madeira"
CONTENT = APP / "SwiftSteam/Content"


def section(source, begin, end):
    start = source.index(begin)
    return source[start:source.index(end, start)]


def fixture():
    depot = (CONTENT / "DepotDownloader.swift").read_text()
    manifest = (CONTENT / "DepotManifest.swift").read_text()
    install = (APP / "SteamInstall.swift").read_text()
    pieces = [
        section(manifest, "struct DepotManifest {", "    // MARK: - Parsing") + "}",
        "enum SteamInstallFiles {",
        section(install, "    nonisolated static func safeRelativePath(", "    /// The `AppState`"),
        "}",
    ]
    for signature in ("struct SteamDownloadProgress:", "final class JournalWriter {", "final class ChunkDigestCheck:"):
        pieces.append(section(depot, signature, "\n}") + "\n}")
    pieces.extend([
        "final class DepotDownloader {",
        section(depot, "    struct DepotPlan:", "    // MARK: - Chunks"),
        "}",
    ])
    return (HERE / "steam_resume_checks.swift").read_text() + "\n".join(pieces)


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    source = root / "Resume.swift"
    source.write_text(fixture())
    binary = root / "Resume"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-j1",
                    "-O", source, "-o", binary], cwd=root, check=True)
    subprocess.run([binary], cwd=root, env=dict(os.environ, TMPDIR=work + "/"), check=True, timeout=90)
