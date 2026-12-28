// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "madeira_ir_abi.h"

typedef uint8_t  UINT8;
typedef uint16_t UINT16;
typedef uint32_t UINT, UINT32;
typedef int32_t  LONG;
typedef uint64_t UINT64, obj_handle_t;
typedef void IID, ID3D12RootSignatureVtbl;
#include "layout.h"

struct mad_heap { UINT64 gpu_address; struct mad_descriptor *cpu; UINT count; };
struct mad_exec {
    struct mad_heap *srv, *smp;
    UINT32 cconsts[64][64], consts[64][64];
    UINT64 cconsts_mask, consts_mask;
};
#define MAD_ARG_ALIGN_CBV 256u
static const UINT32 g_mad_zero_const[64];
static UINT32 ring[64];
static int ring_fail;
static int exec_ring_alloc_bytes(struct mad_exec *e, size_t bytes, unsigned align, size_t clear,
                                 obj_handle_t *cb, UINT64 *off, void **cpu, UINT64 *gpu) {
    assert(e && bytes == sizeof ring && align == MAD_ARG_ALIGN_CBV && clear == bytes);
    if (ring_fail) return 0;
    memset(ring, 0, sizeof ring);
    *cb = 1; *off = 0x100; *cpu = ring; *gpu = 0x40000;
    return 1;
}
static long long mad_cfg_int_pe(const char *key, long long fallback) {
    assert(!strcmp(key, "d3d12-air-index") && !fallback);
    return 1;
}
#include "resolve.h"
static struct mad_exec ctx;
static struct mad_rootsig rs;
static struct mad_air_index index_data;
static struct madeira_ir_root_range ranges[256];
static struct mad_descriptor storage[2][1200], samplers[32];
static struct mad_heap heaps[2];
static UINT64 roots[MAD_ROOT_PARAM_MAX];
static unsigned checks, hits, failures;
static uint32_t seed = UINT32_C(14176013);
static uint32_t pick(unsigned bound) {
    seed = seed * 1664525u + 1013904223u;
    return (seed >> 7) % bound;
}
static void build(void) {
    memset(&index_data, 0, sizeof index_data);
    mad_air_index_build(&rs, &index_data);
    rs.air_index = &index_data;
}
static void compare(struct madeira_ir_air_range rg, unsigned vis, unsigned cs) {
    const UINT32 (*consts)[64] = cs ? ctx.cconsts : ctx.consts;
    struct mad_descriptor a, b;
    UINT64 av = 0, bv = 0;
    const char *reason_a = "", *reason_b = "";
    UINT32 snapshot[64];
    rs.air_index = NULL;
    memset(ring, 0x55, sizeof ring);
    int plain = mad_air_resolve(&ctx, &rs, roots, consts, &rg, vis, &a, &av, &reason_a);
    memcpy(snapshot, ring, sizeof ring);
    rs.air_index = &index_data;
    memset(ring, 0x55, sizeof ring);
    int fast = mad_air_resolve(&ctx, &rs, roots, consts, &rg, vis, &b, &bv, &reason_b);
    assert(plain == fast && av == bv && !memcmp(&a, &b, sizeof a));
    assert(!strcmp(reason_a, reason_b) && !memcmp(snapshot, ring, sizeof ring));
    hits += mad_air_index_lookup(rs.air_index, &rg, vis) != 0;
    failures += !fast;
    checks++;
}
static void reset(void) {
    memset(&rs, 0, sizeof rs);
    rs.ranges = ranges;
    rs.stab_cpu = samplers;
    for (unsigned i = 0; i < 2; ++i) {
        heaps[i] = (struct mad_heap){ 0x100000, storage[i], 1200 };
        for (unsigned k = 0; k < 1200; ++k)
            storage[i][k] = (struct mad_descriptor){ k+1, (i+1)*10000+k, k+33 };
    }
    for (unsigned i = 0; i < 64; ++i) {
        roots[i] = heaps[0].gpu_address + i * sizeof(struct mad_descriptor);
        ctx.consts[i][0] = 100 + i;
        ctx.cconsts[i][0] = 200 + i;
    }
    ctx.srv = &heaps[0]; ctx.smp = &heaps[1];
    ctx.consts_mask = ~0ull; ctx.cconsts_mask = 0xaaaaull;
}
static void edges(void) {
    reset();
    rs.nparams = 64; rs.nranges = 4;
    struct madeira_ir_air_range rg = { .type = MADEIRA_IR_AIR_SRV, .lower_bound = 31 };
    rs.params[63] = (struct madeira_ir_root_param){ .type=MADEIRA_IR_PARAM_TABLE, .num_ranges=4 };
    ranges[0] = (struct madeira_ir_root_range){ MADEIRA_IR_RANGE_SRV, 1, 0, 7, 1020, 0 };
    ranges[1] = (struct madeira_ir_root_range){ MADEIRA_IR_RANGE_SRV, 1, 31, 0, ~0u, 0 };
    ranges[2] = (struct madeira_ir_root_range){ MADEIRA_IR_RANGE_SRV, 1, 31, 0, 0, 0 };
    ranges[3] = (struct madeira_ir_root_range){ MADEIRA_IR_RANGE_SAMPLER, ~0u, 0, 0, 1, 0 };
    build();
    assert(mad_air_index_lookup(&index_data, &rg, ~0u) == 65534);
    compare(rg, ~0u, 0);
    storage[0][1084].metadata = 0x9876;
    struct mad_descriptor observed;
    UINT64 direct = 0;
    const char *why = "";
    assert(mad_air_resolve(&ctx, &rs, roots, ctx.consts, &rg, ~0u, &observed, &direct, &why));
    assert(observed.metadata == 0x9876 && !direct);
    compare(rg, ~0u, 1);
    ctx.srv = &heaps[1];
    for (unsigned i = 0; i < 10; ++i) {
        roots[63] = heaps[1].gpu_address + i * sizeof(struct mad_descriptor);
        compare(rg, ~0u, 1);
    }
    const UINT64 bad[] = { 1, 0, 0x100001, 0x100000 + 1200*24, ~0ull };
    for (unsigned i = 0; i < sizeof bad / sizeof *bad; ++i) {
        roots[63] = bad[i];
        assert(!mad_air_resolve(&ctx, &rs, roots, ctx.consts, &rg, ~0u, &observed, &direct, &why));
        compare(rg, ~0u, 0);
    }
    roots[63] = 0x100000;
    for (unsigned off = 1022; off <= 1024; ++off) {
        ranges[1].table_offset = off;
        build();
        assert(!mad_air_index_lookup(&index_data, &rg, ~0u));
        compare(rg, ~0u, 0);
    }
    rs.params[0] = (struct madeira_ir_root_param){ .type=MADEIRA_IR_PARAM_SRV,
        .shader_register=31, .visibility=MADEIRA_IR_VIS_PIXEL };
    ranges[1].table_offset = 0;
    build();
    for (unsigned i = 0; i < 3; ++i) {
        assert((mad_air_index_lookup(&index_data, &rg, mad_air_index_masks[i]) != 0) == (i==2));
        compare(rg, mad_air_index_masks[i], 1);
    }
    rg.type = MADEIRA_IR_AIR_CBV;
    rs.params[0].type = MADEIRA_IR_PARAM_CONSTANTS;
    rs.params[0].num_constants = 64;
    ranges[1].range_type = MADEIRA_IR_RANGE_CBV;
    build();
    for (ring_fail = 0; ring_fail < 2; ++ring_fail) {
        for (unsigned c = 0; c < 2; ++c)
            for (unsigned i = 0; i < 3; ++i) compare(rg, mad_air_index_masks[i], c);
    }
    ring_fail = 0;
}
static void randomized(unsigned rounds) {
    const unsigned counts[] = { 0, 1, 2, 3, 4, 16, ~0u, 0xfffffffeu };
    const unsigned offsets[] = { 0, 1, 5, 12, 1021, 1022, 1024, ~0u, ~0u, 0xfffffffeu };
    const unsigned masks[] = {~0u, 33, 19, 3, 5, 9, 0, 33, 19, ~0u};
    for (unsigned rep = 0; rep < rounds; ++rep) {
        reset();
        rs.nparams = 1 + pick(64); rs.nsamplers = 5;
        for (unsigned i = 0; i < rs.nsamplers; ++i) {
            rs.samplers[i].shader_register = i;
            samplers[i].gpu_va = pick(2) ? i+1 : 0;
        }
        for (unsigned i = 0; i < rs.nparams; ++i) {
            struct madeira_ir_root_param *p = &rs.params[i];
            p->type = pick(3) ? MADEIRA_IR_PARAM_TABLE : 1 + pick(4);
            p->visibility = pick(4) ? pick(6) : 32;
            p->shader_register = pick(33);
            p->register_space = pick(7) ? 0 : 1;
            p->num_constants = pick(80);
            if (pick(8)==0) roots[i] = pick(3);
            if (p->type != MADEIRA_IR_PARAM_TABLE) continue;
            p->first_range = rs.nranges;
            p->num_ranges = pick(5);
            for (unsigned j = 0; j < p->num_ranges; ++j) {
                struct madeira_ir_root_range *r = &ranges[rs.nranges++];
                r->base_register = pick(33); r->register_space = pick(6) ? 0 : 1;
                r->range_type = pick(4); r->num_descriptors = counts[pick(8)];
                r->table_offset = offsets[pick(10)];
            }
        }
        assert(rs.nranges <= 256);
        build();
        for (unsigned j = 0; j < 384; ++j) {
            struct madeira_ir_air_range rg = { .type=pick(4), .space=pick(8) ? 0 : 1,
                                               .lower_bound=pick(36) };
            ctx.srv = pick(16) ? &heaps[pick(2)] : NULL;
            ctx.smp = pick(16) ? &heaps[pick(2)] : NULL;
            compare(rg, masks[pick(10)], pick(2));
        }
    }
}
int main(void) {
    assert(mad_air_index_on() && mad_air_index_on());
    assert(sizeof(struct mad_air_index) == 768);
    edges();
    randomized(512);
    assert(hits > 1000 && failures > 1000);
    printf("AIR index: %u comparisons, %u indexed, %u rejected equally\n", checks, hits, failures);
    return 0;
}
