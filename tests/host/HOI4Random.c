// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission under GPL-3.0 section 7 applies. See LICENSE-EXCEPTION.md.
#include "hoi4-trial.h"
/* Deterministic test. The guest has released its previous view. The host
 * and other guest mappings may have changed since the cache entry. */
static unsigned random_state = 0x8a773134;
static unsigned draw(void)
{
    random_state = random_state * 1664525u + 1013904223u;
    return random_state ^ (random_state >> 14);
}
static int vacant(uintptr_t a, size_t n)
{
    for (unsigned i = 0; i < nblocks; ++i)
        if (blocks[i].lo < a + n && blocks[i].hi > a)
            return 0;
    return 1;
}
int main(void)
{
    unsigned hits = 0, unavailable = 0, declines = 0, occupied = 0;
    for (unsigned k = 0; k < 50000; ++k)
    {
        uintptr_t base = LOW + (draw() % 15) * G, end = base + (3 + draw() % 283) * G;
        size_t n = (draw() % 2 ? 17 : 33) * G;
        uintptr_t a = base + (draw() % 287) * G;
        if (k % 7 == 0)
            a = base;
        if (k % 13 == 0)
            a += 0x4000;
        if (k % 17 == 0)
            a = base - G;
        if (k % 107 == 0)
            a = UINTPTR_MAX - 65535;
        nblocks = 0;
        for (uintptr_t q = base; q < end;)
        {
            uintptr_t lo = q + (draw() % 51) * G + (draw() % 4) * 0x4000;
            uintptr_t hi = lo + (1 + draw() % 24) * 0x4000;
            blocks[nblocks].lo = lo;
            blocks[nblocks++].hi = hi;
            q = hi + G;
        }
        struct hoi4_recent *s = hoi4_slot(TYPE, DATA, 0, 0, n, G - 1, 0);
        assert(s);
        s->floor = a;
        s->start = base;
        s->end = end;
        s->remaining = HOI4_HIT_LIMIT;
        int busy = (k % 9 == 0);
        occupy(base, end - base, busy, 0);
        fault = (k % 41 == 0) ? 5 : 0;
        if (k % 31 == 0)
        {
            ios_layerkit_lo = base + G;
            ios_layerkit_hi = base + 3 * G;
        }
        else
            ios_layerkit_lo = ios_layerkit_hi = 0;
        unsigned previous = attempts;
        void *r = hoi4_try_recent(s, (void *)base, (void *)end, n, 3, G - 1);
        assert(attempts - previous <= 1);
        int bounded = a >= base && a < end && n <= end - a && !(a & (G - 1));
        int allowed = bounded && !busy && (a == base || !vacant(a - G, G)) &&
                      !(a < ios_layerkit_hi && a + n > ios_layerkit_lo);
        if (!allowed)
            ++declines;
        else if (!vacant(a, n))
            ++occupied;
        /* An independent granule-by-granule search, without using any
         * Wine or Mach jump distances, supplies the expected answer. */
        uintptr_t expected = 0;
        if (allowed && !fault)
            for (uintptr_t q = a; n <= end - q; q += G)
            {
                if (q < ios_layerkit_hi && q + n > ios_layerkit_lo)
                    break;
                if (vacant(q, n))
                {
                    expected = q;
                    break;
                }
            }
        assert((uintptr_t)r == expected);
        if (r)
            ++hits;
        else
            ++unavailable;
        assert(!outstanding && issued == released);
    }
    assert(hits > 50 && occupied > 50 && declines > 50);
    printf("Random 50000 proposals: %u accepted, %u fallback, %u geometry/ownership declines, %u new overlaps, "
           "0 incorrect placements\n",
           hits, unavailable, declines, occupied);
    return 0;
}
