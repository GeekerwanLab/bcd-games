/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef IDECK_HDR10_H
#define IDECK_HDR10_H

#include <stdint.h>
#include <string.h>

/* DXGI_HDR_METADATA_HDR10 / WMTHDRMetadata. Keep this wire layout identical
 * for i386, Arm64EC and the native side of WineMetal. */
typedef struct {
    uint16_t red[2], green[2], blue[2], white[2];
    uint32_t maxNits, minUnits;
    uint16_t maxCLL, maxFALL;
} DeckHDR10;

typedef struct {
    uint32_t pq, hasMetadata;
    DeckHDR10 metadata;
} DeckHDRState;

enum {
    DeckHDRControl = 0x49444831, /* IDH1, MadeiraCtl (slot 138) */
    DeckHDRQuery = 0,
    DeckHDRStandard,
    DeckHDRPQ,
    DeckHDRPQWithMetadata
};

static inline void deck_hdr_set_space(DeckHDRState *state, int pq)
{
    if (!pq) memset(state, 0, sizeof(*state));
    else state->pq = 1;
}

static inline void deck_hdr_set_metadata(DeckHDRState *state, const void *metadata)
{
    state->hasMetadata = metadata != NULL;
    if (metadata) memcpy(&state->metadata, metadata, sizeof(state->metadata));
    else memset(&state->metadata, 0, sizeof(state->metadata));
}

static inline int deck_hdr_same(const DeckHDRState *a, const DeckHDRState *b)
{
    return a->pq == b->pq && (!a->pq || (a->hasMetadata == b->hasMetadata &&
        (!a->hasMetadata || !memcmp(&a->metadata, &b->metadata, sizeof(a->metadata)))));
}

static inline int deck_hdr_valid_xy(const uint16_t xy[2])
{
    return xy[0] && xy[1] && (uint32_t)xy[0] + xy[1] <= 50000;
}

static inline void deck_hdr_be16(uint8_t *out, uint16_t v)
{
    out[0] = (uint8_t)(v >> 8);
    out[1] = (uint8_t)v;
}

static inline void deck_hdr_be32(uint8_t *out, uint32_t v)
{
    deck_hdr_be16(out, (uint16_t)(v >> 16));
    deck_hdr_be16(out + 2, (uint16_t)v);
}

/* ISO/IEC 23008-2 MDCV and CLLI SEI payloads for CAEDRMetadata. The SEI
 * primaries are G,B,R. DXGI's maximum alone is expressed in whole nits.
 * Unknown/invalid blocks are omitted independently for system defaults. */
enum { DeckMDCV = 1, DeckCLLI = 2 };
static inline unsigned deck_hdr_sei(const DeckHDR10 *in, uint8_t display[24], uint8_t light[4])
{
    unsigned valid = 0;
    if (!in) return valid;
    if (deck_hdr_valid_xy(in->red) && deck_hdr_valid_xy(in->green) &&
        deck_hdr_valid_xy(in->blue) && deck_hdr_valid_xy(in->white) &&
        in->maxNits && in->maxNits <= 10000 && in->minUnits < 10000u * in->maxNits) {
        const uint16_t *xy[] = {in->green, in->blue, in->red, in->white};
        for (int i = 0; i < 4; ++i) {
            deck_hdr_be16(display + 4*i, xy[i][0]);
            deck_hdr_be16(display + 4*i + 2, xy[i][1]);
        }
        deck_hdr_be32(display + 16, 10000u * in->maxNits);
        deck_hdr_be32(display + 20, in->minUnits);
        valid |= DeckMDCV;
    }
    if (in->maxCLL && in->maxCLL <= 10000 && in->maxFALL <= in->maxCLL) {
        deck_hdr_be16(light, in->maxCLL);
        deck_hdr_be16(light + 2, in->maxFALL);
        valid |= DeckCLLI;
    }
    return valid;
}
#endif
