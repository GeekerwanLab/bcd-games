# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Test the restored D3D12 reporter with deterministic counters, without a Metal device."""
from pathlib import Path
import re
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[2] / "madeira-d3d12/src/pe/madeira_d3d12.c").read_text()
assert "(spikes v2: us, command counts)" in source
begin = source.index("enum { RS_LOCK,")
end = source.index("static int mad_rs_on(", begin)
buckets = source[source.index("static int mad_rs_bucket(", end):source.index("static inline void mad_rs_step(", end)]
assert set(re.findall(r"return (RS_[A-Z]+);", buckets)) == {
    "RS_DRAW", "RS_INDIRECT", "RS_DISPATCH", "RS_COPY", "RS_CLEAR", "RS_BARRIER",
    "RS_RTS", "RS_QUERY", "RS_STATE",
}
start = source.index("static void mad_rs_report(", end)
stop = source.index("\n}", start) + 2
with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    header = tmp / "replay_spikes.h"
    header.write_text(source[begin:end] + source[start:stop] + "\n")
    tool = tmp / "report"
    subprocess.run(["cc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
                    "-I", str(tmp), str(Path(__file__).with_name("ReplaySpikes.c")),
                    "-o", str(tool)], check=True)
    subprocess.run([str(tool)], check=True)
