/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef IDECK_HDR_BRIDGE_H
#define IDECK_HDR_BRIDGE_H

#include "DeckHDR10.h"

/* Loaded after winemetal.h. Use the existing command ABI. The only handle
 * is a Metal layer, and all metadata travels inline, including on WOW64.
 * Older hosts leave ret zero and do not advertise PQ. */
static inline int deck_hdr_control(obj_handle_t layer, uint32_t mode, const void *metadata)
{
    struct madeira_ctl_args a;
    memset(&a, 0, sizeof(a));
    a.op = DeckHDRControl;
    a.ptr = layer;
    a.len = mode;
    if (metadata) memcpy(a.name, metadata, sizeof(DeckHDR10));
    MadeiraCtl(&a);
    return a.ret == 1;
}

static inline int deck_hdr_submit(obj_handle_t layer, const DeckHDRState *state)
{
    if (!state->pq) return deck_hdr_control(layer, DeckHDRStandard, NULL);
    return state->hasMetadata
        ? deck_hdr_control(layer, DeckHDRPQWithMetadata, &state->metadata)
        : deck_hdr_control(layer, DeckHDRPQ, NULL);
}
#endif
