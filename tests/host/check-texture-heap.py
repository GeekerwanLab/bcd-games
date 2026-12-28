# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Exercise the restored PE allocator with synthetic Metal handles, completion and allocation failures."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[2] / "madeira-d3d12/src/pe/madeira_d3d12.c").read_text()


def function(signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2]


assert "MTLHeap_newTextureAtOffset(heap_handle, &ti, hoff)" in source
assert "MTLHeap_newTextureAtOffset(d->theaps" not in source
release = function("static ULONG STDMETHODCALLTYPE res_Release(ID3D12Resource *This) {")
assert release.index("mad_release_after_gpu(r->owner, r->texture);") < release.index("mad_hp_release(r->owner, r);")
with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "texture_heap.h").write_text("\n".join([
        source[source.index("#define MAD_HP_HEAP_BYTES "):source.index("#define MAD_HP_MAX_TEX ")],
        function("static int mad_grow("),
        function("static int mad_hp_free_locked("),
        function("static void mad_hp_reclaim_locked(struct mad_device *d, int allocating) {"),
        function("static UINT64 mad_hp_heap_bytes("),
        function("static int mad_hp_alloc("),
        function("static void mad_hp_release(")
    ]))
    tool = tmp / "texture_heap"
    subprocess.run(["xcrun", "clang", "-std=c11", "-O1", "-Wall", "-Wextra", "-Werror",
                    "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-I", str(tmp),
                    str(Path(__file__).with_name("TextureHeap.c")), "-o", str(tool)], check=True)
    for setting in ["unset", "0", "-1", "7", "8", "16", "32", "64", "128", "4294967304"]:
        subprocess.run([str(tool), setting], check=True)
print("PASS texture heaps: sizes, failed allocations, splitting, pressure reuse, retirement OOM and GPU completion")
