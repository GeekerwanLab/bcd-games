// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission under GPL-3.0 section 7 applies. See LICENSE-EXCEPTION.md.
#include "hoi4-trial.h"
#define BASE ((void *)LOW)
#define END ((void *)HIGH)
#define SIZE (33 * G)
static void *trial(struct hoi4_recent *s)
{
    return hoi4_try_recent(s, BASE, END, SIZE, 3, G - 1);
}
static void *normal(void)
{
    return try_map_free_area(BASE, END, G, BASE, SIZE, 3, NULL);
}
static struct hoi4_recent *slot(void)
{
    return hoi4_slot(TYPE, DATA, 0, 0, SIZE, G - 1, 0);
}
int main(void)
{
    struct hoi4_recent *s = slot();
    assert(s && !trial(s));
    assert(hoi4_slot(MEM_COMMIT, DATA, 0, 0, SIZE, G - 1, 0));
    errno = EDOM;
    assert(!hoi4_slot(0, DATA, 0, 0, SIZE, G - 1, 0));
    assert(errno == EDOM && strstr(line, "[hoi4-va] first excluded size=0x210000"));
    line[0] = 0;
    assert(!hoi4_slot(0, DATA, 0, 0, SIZE, G - 1, 0) && !line[0]);
    assert(!hoi4_slot(TYPE, DATA, 0, 0, 32 * G, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA, 0, 0, 16 * G, G - 1, 0));
    struct hoi4_recent *other = hoi4_slot(TYPE, DATA, 0, 0, 17 * G, G - 1, 0);
    assert(other && other != s && other->size == 17 * G);
    assert(!hoi4_slot(TYPE, DATA | SEC_FILE, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, VPROT_READ, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA, 0, 0, SIZE, G - 1, 2));
    assert(!hoi4_slot(TYPE, DATA, 0, 0, (16u << 20) + G, G - 1, 0));
    assert(!hoi4_slot(MEM_RESERVE, VPROT_READ | VPROT_WRITE | VPROT_ARM64EC, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA | VPROT_PLACEHOLDER, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA | VPROT_SYSTEM, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE | MEM_TOP_DOWN, DATA, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA | VPROT_EXEC, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA | SEC_IMAGE, 0, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA, 1, 0, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA, 0, 1, SIZE, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA, 0, 0, SIZE, G - 1, 1));
    assert(!hoi4_slot(TYPE, DATA, 0, 0, 0, G - 1, 0));
    assert(!hoi4_slot(TYPE, DATA, 0, 0, SIZE, 4095, 0));
    ios_alloc_ec_code = 1;
    assert(!slot());
    ios_alloc_ec_code = 0;
    owner = NULL;
    assert(!slot());
    owner = (void *)123;
    for (nblocks = 0; nblocks < 1024; ++nblocks)
    {
        blocks[nblocks].lo = LOW + G * nblocks;
        blocks[nblocks].hi = LOW + G * (nblocks + 1);
    }
    for (int i = 0; i < 200; i++)
        assert(normal() == (void *)(LOW + G * nblocks));
    printf("Linear 200 requests, 1024 occupied intervals: %u mappings, %u queries\n", attempts, asked);
    attempts = asked = 0;
    for (int i = 0; i < 200; i++)
    {
        void *r = trial(s);
        if (!r)
        {
            r = normal();
            hoi4_remember(s, BASE, END, r);
        }
        assert(r == (void *)(LOW + G * nblocks));
    }
    printf("Repeat after release, same placements: %u mappings, %u queries\n", attempts, asked);
    assert(attempts == 4 * 1024 + 200 && asked == 4 * 1024 + 4 + 196 * 2);
    uintptr_t cached = LOW + nblocks * G;
    assert(s->floor == cached);
    occupy(cached - G, G, 1, 0);
    assert(trial(s) == (void *)cached);
    occupy(cached + SIZE, G, 1, 0);
    assert(trial(s) == (void *)cached);
    /* The new candidate is always above the view, even for a partial page overlap.
     * Truncating the window to one candidate prevents a mapping altogether. */
    const uintptr_t starts[] = {cached - G + 0x4000, cached, cached + G, cached + SIZE - 0x4000};
    for (unsigned i = 0; i < sizeof(starts) / sizeof(starts[0]); ++i)
    {
        occupy(starts[i], G, 1, 0);
        uintptr_t expected = (starts[i] + 2 * G - 1) & ~(G - 1);
        assert(trial(s) == (void *)expected);
        void *bound = (void *)(cached + SIZE);
        unsigned before = attempts;
        hoi4_remember(s, (void *)cached, bound, (void *)cached);
        assert(!hoi4_try_recent(s, (void *)cached, bound, SIZE, 3, G - 1) && !s->floor && attempts == before);
        occupy(0, 0, 0, 0);
        hoi4_remember(s, BASE, END, (void *)cached);
    }
    assert(!hoi4_try_recent(s, (void *)(cached + G), END, SIZE, 3, G - 1) && !s->floor);
    hoi4_remember(s, BASE, END, (void *)cached);
    assert(!hoi4_try_recent(s, BASE, (void *)(cached + SIZE - 1), SIZE, 3, G - 1) && !s->floor);
    hoi4_remember(s, BASE, END, (void *)cached);
    assert(!hoi4_try_recent(s, BASE, END, SIZE - 1, 3, G - 1));
    ios_jit_pool_size_global = 2 * SIZE;
    ios_jit_rx_base_global = (void *)cached;
    assert(!trial(s) && !s->floor);
    ios_jit_pool_size_global = 0;
    hoi4_remember(s, BASE, END, (void *)cached);
    ios_layerkit_lo = cached;
    ios_layerkit_hi = cached + SIZE;
    assert(!trial(s) && !s->floor);
    assert(ios_layerkit_enforce);
    /* A wider preference can cover the entire task address window. Once
     * lifted by the normal scanner, keep every other exclusion in force. */
    ios_layerkit_lo = LOW - G;
    ios_layerkit_hi = HIGH + G;
    ios_layerkit_enforce = 0;
    assert(!ios_va_interior_clear(cached, cached + SIZE));
    assert(hoi4_candidate_clear(cached, cached + SIZE));
    hoi4_remember(s, BASE, END, (void *)cached);
    assert(normal() == (void *)cached && trial(s) == (void *)cached);
    assert(!ios_layerkit_enforce);
    /* Protected ranges and uninitialized exclusions must decline before mapping. */
    unsigned guarded_attempts = attempts;
    for (unsigned k = 0; k < 6; ++k)
    {
        hoi4_remember(s, BASE, END, (void *)cached);
        switch (k)
        {
        case 0:
            ios_exe_win_state = -1;
            break;
        case 1:
            ios_exe_win_base = cached;
            ios_exe_win_size = G;
            break;
        case 2:
            ios_fex_arena_base_unix = cached + G;
            ios_fex_arena_end_unix = cached + 2 * G;
            break;
        case 3:
            ios_jumbo_hold_base = cached + G;
            ios_jumbo_hold_size = G;
            break;
        case 4:
            ios_soft_n = 1;
            ios_soft[0].base = cached;
            ios_soft[0].size = G;
            break;
        case 5:
            nr = 1;
            areas[0].base = (void *)(cached + SIZE - G);
            areas[0].size = G;
            break;
        }
        assert(!trial(s) && !s->floor && attempts == guarded_attempts);
        ios_exe_win_state = ios_soft_n = nr = 0;
        ios_exe_win_base = ios_exe_win_size = 0;
        ios_fex_arena_base_unix = ios_fex_arena_end_unix = 0;
        ios_jumbo_hold_base = ios_jumbo_hold_size = 0;
    }
    hoi4_remember(s, BASE, END, (void *)cached);
    blocks[nblocks].lo = cached + G;
    blocks[nblocks].hi = blocks[nblocks].lo + SIZE;
    nblocks++;
    assert(trial(s) == (void *)blocks[nblocks - 1].hi);
    assert(normal() == (void *)blocks[nblocks - 1].hi);
    /* The second region query sees a hole, then the host wins the race.
     * The mapper must refuse it without replacement or another attempt. */
    asked = attempts = 0;
    fault = 1;
    assert(!trial(s) && !s->floor && attempts == 1 && s->conflicts == 1);
    assert(s->guarded == 8 && s->stale >= 2 && s->cold >= 1);
    assert(!ios_layerkit_enforce);
    ios_layerkit_lo = ios_layerkit_hi = 0;
    ios_layerkit_enforce = 1;
    /* A bad count in the candidate query or an impossible length at
     * the boundary must cause fallback without any mapping. */
    for (unsigned failure = 3; failure <= 4; ++failure)
    {
        fault = 0;
        hoi4_remember(s, BASE, END, (void *)cached);
        asked = attempts = 0;
        fault = failure;
        assert(!trial(s) && !s->floor && !attempts);
    }
    fault = 0;
    hoi4_remember(s, BASE, END, (void *)cached);
    nblocks = 0;
    assert(!trial(s) && !s->floor);
    uintptr_t pool = LOW + 0x10000000;
    attempts = asked = 0;
    for (unsigned k = 0; k < 4096; ++k)
    {
        uintptr_t vacancy = pool + (k % 128) * SIZE;
        occupy(pool, SIZE, 128, vacancy);
        if (!s->floor)
            hoi4_remember(s, (void *)pool, END, (void *)vacancy);
        assert(s->floor == pool);
        assert(hoi4_try_recent(s, (void *)pool, END, SIZE, 3, G - 1) == (void *)vacancy);
    }
    assert(attempts == 4096 && asked == 4096);
    printf("Rotating vacancy across 128 sites: 4096 hits, %u host mappings, %u region queries\n", attempts,
           asked);
    occupy(0, 0, 0, 0);
    hoi4_remember(s, BASE, END, BASE);
    fault = 5;
    attempts = 0;
    assert(!trial(s) && attempts == 1 && !s->floor);
    fault = 0;
    hoi4_remember(s, BASE, END, BASE);
    owner = (void *)124;
    assert(!slot()->floor);
    hoi4_remember(s, BASE, END, (void *)UINTPTR_MAX);
    assert(!s->floor && !trial(s));
    hoi4_remember(s, BASE, END, (void *)(LOW + 1));
    assert(!s->floor && !trial(s));
    /* Reproduce the number of failed probes, without device addresses.
     * 14,932 was the median of the sampled slow 2,112 KiB scans. */
    for (nblocks = 0; nblocks < 14932; ++nblocks)
    {
        blocks[nblocks].lo = LOW + G * nblocks;
        blocks[nblocks].hi = LOW + G * (nblocks + 1);
    }
    attempts = asked = 0;
    void *expected = normal();
    assert(expected == (void *)(LOW + G * nblocks));
    assert(attempts == 14933 && asked == 14932);
    hoi4_remember(s, BASE, END, expected);
    attempts = asked = 0;
    assert(trial(s) == expected && attempts == 1 && asked == 2);
    puts("14,932 occupied ranges: 14,933 mapping attempts for a cold scan, 1 and two region queries on a hit");
    assert(!outstanding && issued == released);
    puts("Site, bounds, occupancy, aliases, owner and original fallback checks passed.");
}
