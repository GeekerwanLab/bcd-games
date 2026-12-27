# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run AutoTune's file methods on macOS with deterministic, single-threaded I/O interleavings."""
import os
from pathlib import Path
import subprocess
import tempfile

host = Path(__file__).resolve().parent
app = host.parents[1] / "app/Madeira"
glue = (app / "AutoTune.swift").read_text()
core = (app / "AutoTuneCore.swift").read_text()
# Keep the actual Codable fields without pulling in the scanner, rules or UI.
models = (core[core.index("struct AutoTuneReport:"):core.index("enum AutoTuneEngine {")] +
          core[core.index("struct AutoTuneAttempt:"):core.index("    var asksSuggestion:")] + "}\n")
files = glue[glue.index("    // MARK: Files"):glue.index("\n    }", glue.index("    static func reset(")) + 6]
# Route only the two I/O calls through the one-shot callbacks in the test.
for call, wrapper in (("Data(contentsOf: u)", "Probe.read(u)"), ("d.write(to: u,", "Probe.write(d, to: u,")):
    if files.count(call) != 1:
        raise RuntimeError(f"Update the AutoTune I/O probe for {call}")
    files = files.replace(call, wrapper)

with tempfile.TemporaryDirectory(prefix="autotune-state-") as tmp:
    work = Path(tmp)
    source, exe = work / "Files.swift", work / "check"
    notices = glue.split("//\n", 1)[0] + core.split("//\n", 1)[0]
    source.write_text(notices + "import Foundation\nimport Darwin\n" + models +
                      "\nenum AutoTune {\n" + files + "\n}\n")
    subprocess.run(["nice", "-n", "17", "swiftc", "-O", "-j1", "-num-threads", "1", "-swift-version", "5",
                    source, host / "autotune_glue_stubs.swift", host / "autotune_state_checks.swift",
                    "-o", exe], check=True)
    result = subprocess.run(["nice", "-n", "17", exe], timeout=30,
                            env=dict(os.environ, AUTOTUNE_TEST_CONFIGS=str(work / "configs")))
    raise SystemExit(result.returncode)
