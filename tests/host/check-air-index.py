# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Exercise the restored binding resolver with and without a per-signature index."""
from pathlib import Path
import subprocess
import tempfile

native = Path(__file__).resolve().parents[2]
src = native / "madeira-d3d12/src"
source = (src / "pe/madeira_d3d12.c").read_text()


def block(start, end):
    offset = source.index(start)
    return source[offset:source.index(end, offset)]


# Capture the actual immutable layout, builder, visibility filters, fallbacks and heap checks.
declarations = block("#define MAD_ROOT_PARAM_MAX ", "#define MAD_SCBV_MAX_EXT ")
declarations += block("struct mad_descriptor {", "static enum WMTCompareFunction mad_compare(")
resolver = block("static UINT mad_air_range_type(", "#define MAD_AIR_VB_TABLE_INDEX ")
assert "mad_air_index_build(r, index);" in source
assert "if (!r && want_index)" in source
with tempfile.TemporaryDirectory() as directory:
    tmp = Path(directory)
    (tmp / "layout.h").write_text(declarations)
    (tmp / "resolve.h").write_text(resolver)
    out = tmp / "air-index"
    flags = ["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror"]
    flags.extend(["-fsanitize=address,undefined", "-fno-sanitize-recover=all"])
    subprocess.run(["cc", *flags, "-I", str(tmp), "-I", str(src), str(Path(__file__).with_name("AirIndex.c")),
                    "-o", str(out)], check=True)
    subprocess.run([str(out)], check=True)
