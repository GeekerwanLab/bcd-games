// SPDX-License-Identifier: GPL-3.0-only
#ifndef IDECK_XESS_BINDINGS_H
#define IDECK_XESS_BINDINGS_H

#include <stdint.h>
#include <stddef.h>
#include <string.h>

/* Only for the optional UE motion-producer lookup. No descriptor, address
 * or resource is cached. Volatile resources are still read during replay.
 * A zero mask selects the original conservative table walk. */
struct ideck_xess_layout {
    uint64_t reads;
    uint32_t space, write;
};

static inline uint32_t ideck_xess_u32(const unsigned char *p) {
    uint32_t word;
    memcpy(&word, p, sizeof word);
    return word; /* both supported targets are little-endian */
}

/* DXC DxilPipelineStateValidation.h, PSVResourceBindInfo0 / 1.
 * Only accept a small, fully described register set: bounded typed SRVs,
 * exactly one typed UAV and a single texture register space. An unknown
 * shader never gets a partial mask. SFI0 bit 25 is direct resource-heap
 * indexing, for which table declarations alone would be insufficient. */
static inline struct ideck_xess_layout ideck_xess_layout_read(
    const unsigned char *psv, size_t len, const unsigned char *features, size_t flen) {
    const struct ideck_xess_layout none = {0};
    struct ideck_xess_layout layout = {0};
    if (!features || flen != 8 || (ideck_xess_u32(features) & 0x02000000u)) return none;
    if (!psv || len < 12) return none;
    uint32_t rt = ideck_xess_u32(psv);
    if (rt < 24 || (rt & 3) || rt > len - 12) return none;
    size_t off = 4 + (size_t)rt;
    uint32_t count = ideck_xess_u32(psv + off);
    uint32_t stride = ideck_xess_u32(psv + off + 4);
    off += 8;
    if ((stride != 16 && stride != 24) || !count || count > 128 || count > (len - off) / stride)
        return none;
    int output = 0;
    for (uint32_t i = 0; i < count; ++i, off += stride) {
        const unsigned char *r = psv + off;
        uint32_t kind = ideck_xess_u32(r);
        if (kind == 1 || kind == 2) continue; /* samplers and constant buffers */
        if (kind != 3 && kind != 6) return none;
        uint32_t space = ideck_xess_u32(r + 4);
        uint32_t lo = ideck_xess_u32(r + 8), hi = ideck_xess_u32(r + 12);
        if (lo > hi || hi >= 64) return none;
        if ((output || layout.reads) && space != layout.space) return none;
        layout.space = space;
        if (kind == 6) {
            if (output || lo != hi) return none;
            layout.write = lo;
            output = 1;
        } else {
            uint64_t mask = (UINT64_MAX << lo) & (UINT64_MAX >> (63 - hi));
            if (mask & layout.reads) return none;
            layout.reads |= mask;
        }
    }
    /* A later mask pass may have a single input. A motion producer still
     * requires at least two distinct input views in ideck_xess_dispatched. */
    if (!output || !layout.reads) return none;
    return layout;
}
#endif
