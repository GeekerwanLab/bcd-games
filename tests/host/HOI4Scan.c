// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission under GPL-3.0 section 7 applies. See LICENSE-EXCEPTION.md.
/* Stitch the primary scan in map_view to the actual Wine view walk and
 * the existing host mock. No implicit seeding between calls. */
#include "hoi4-trial.h"
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
static void *ios_scan_base, *ios_scan_end;
static unsigned ios_scan_views;
static size_t ios_scan_maxgap, ios_scan_tailgap;
static int ios_scan_stop;
static struct ios_af_rec
{
    int stage;
} ios_af;
static unsigned long long ios_place_now_ns(void)
{
    return 1;
}

static struct wine_rb_entry *neighbor(struct wine_rb_entry *p, int right)
{
    struct file_view *v = WINE_RB_ENTRY_VALUE(p, struct file_view, entry);
    struct wine_rb_entry *q = views_tree.root, *best = NULL;
    while (q)
    {
        struct file_view *w = WINE_RB_ENTRY_VALUE(q, struct file_view, entry);
        if (right ? w->base > v->base : w->base < v->base)
        {
            best = q;
            q = right ? q->left : q->right;
        }
        else
            q = right ? q->right : q->left;
    }
    return best;
}
#define rb_prev(p) neighbor(p, 0)
#define rb_next(p) neighbor(p, 1)
#include "hoi4-walk.h"
static unsigned fallback_tries;
static uintptr_t window_end = HIGH;
static void *place(size_t host_size, unsigned alloc_type, unsigned vprot)
{
    void *start = (void *)LOW, *end = (void *)window_end, *ptr;
    unsigned long limit_low = 0, limit_high = 0, align_mask = G - 1;
    int top_down = alloc_type & MEM_TOP_DOWN, unix_prot = 3;
    struct ios_va_scan details, *scan = NULL;
    attempts = asked = 0;
    fallback_tries = 0;
#include "hoi4-branch.h"
    fallback_tries = ios_va_scan_tries - tries0;
    assert(ios_va_scan_skips - skips0 <= fallback_tries);
    assert(ios_va_scan_below_floor == below0 && ios_va_scan_above_ceiling == above0);
done:
    if (hint)
        assert(hint->searches == hint->hits + hint->cold + hint->stale + hint->guarded +
               hint->host_error + hint->conflicts + hint->exhausted);
    assert(!outstanding && issued == released);
    return ptr;
}
static void prefix(unsigned count)
{
    for (nblocks = 0; nblocks < count; ++nblocks)
    {
        blocks[nblocks].lo = LOW + nblocks * G;
        blocks[nblocks].hi = LOW + (nblocks + 1) * G;
    }
}
static void exercise(size_t size)
{
    struct hoi4_recent *s = hoi4_slot(TYPE, DATA, 0, 0, size, G - 1, 0);
    assert(s && !s->floor);
    prefix(1023);
    assert(place(size, TYPE, DATA) == (void *)(LOW + 1023 * G));
    assert(!s->floor && fallback_tries == 1023);
    prefix(1024);
    uintptr_t first = LOW + 1024 * G;
    assert(place(size, TYPE, DATA) == (void *)first);
    assert(s->floor == first && fallback_tries == 1024 && attempts == 1025);
    errno = EDOM;
    assert(place(size, TYPE, DATA) == (void *)first);
    assert(errno == EDOM && s->hits == 1 && attempts == 1 && !fallback_tries);
    /* Even a view wholly inside the request must be skipped. */
    occupy(first + G, G, 1, 0);
    assert(place(size, TYPE, DATA) == (void *)(first + 2 * G));
    assert(!fallback_tries && attempts == 1 && s->hits == 2);
    occupy(first + size - G, G, 1, 0);
    assert(place(size, TYPE, DATA) == (void *)(first + size));
    assert(!fallback_tries && attempts == 1 && s->hits == 3);
    occupy(0, 0, 0, 0);
    /* Advance past newly occupied host ranges without speculative maps. */
    prefix(1027);
    uintptr_t next = first + 3 * G;
    assert(place(size, TYPE, DATA) == (void *)next);
    assert(!fallback_tries && attempts == 1 && asked == 5 && s->floor == first && s->hits == 4);
    prefix(1024);
    assert(place(size, TYPE, DATA) == (void *)first && attempts == 1);
    /* A host race forces one stale attempt and the unmodified scan. */
    prefix(1025);
    fault = 1;
    assert(place(size, TYPE, DATA) == (void *)(first + G));
    assert(fallback_tries == 1025 && attempts == 1027 && ios_scan_fail_addr == (void *)LOW);
    assert(ios_scan_fail_errno == EEXIST && s->hits == 5 && s->floor == first + G);
    fault = 0;
    prefix(1024);
    assert(place(size, TYPE, DATA) == (void *)first && attempts == 1025 && s->floor == first);
    /* Limit the number of separate non-Wine obstacles on any shortcut. */
    prefix(1024 + HOI4_HOST_LIMIT);
    assert(place(size, TYPE, DATA) == (void *)(first + HOI4_HOST_LIMIT * G));
    assert(!fallback_tries && attempts == 1);
    prefix(1024 + HOI4_HOST_LIMIT + 1);
    assert(place(size, TYPE, DATA) == (void *)(first + (1 + HOI4_HOST_LIMIT) * G));
    assert(fallback_tries == 1024 + HOI4_HOST_LIMIT + 1 && attempts == fallback_tries + 1);
    prefix(1024);
    assert(place(size, TYPE, DATA) == (void *)first && attempts == 1025 && s->floor == first);
    /* A short hole before a guest view should not permanently disable
     * reuse of the lower boundary when that view disappears. */
    occupy(first + G, 2 * G, 1, 0);
    s->floor = 0;
    assert(place(size, TYPE, DATA) == (void *)(first + 3 * G));
    /* Depending on the size, the first truncated gap may be below the
     * threshold. Directly exercise the rewind using the same result. */
    hoi4_remember(s, (void *)LOW, (void *)HIGH, (void *)(first + 3 * G));
    assert(s->floor == first);
    assert(place(size, TYPE, DATA) == (void *)(first + 3 * G) && attempts == 1);
    occupy(0, 0, 0, 0);
    assert(place(size, TYPE, DATA) == (void *)first && attempts == 1);
    s->floor = 0;
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 1024);
    for (unsigned i = 0; i < HOI4_HIT_LIMIT; ++i)
        assert(place(size, TYPE, DATA) == (void *)first && attempts == 1);
    assert(!s->remaining && !s->floor);
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 1024);
    /* A host release well below the boundary is invisible to Wine.
     * Bound the resulting first-fit difference. The first full search
     * after the hit limit must pick the new lower hole. */
    assert(s->floor == first);
    unsigned hole = 640;
    unsigned width = size / G;
    for (unsigned i = hole; i + width < nblocks; ++i)
        blocks[i] = blocks[i + width];
    nblocks -= width;
    for (unsigned i = 0; i < HOI4_HIT_LIMIT; ++i)
        assert(place(size, TYPE, DATA) == (void *)first && attempts == 1);
    assert(!s->floor);
    assert(place(size, TYPE, DATA) == (void *)(LOW + hole * G) && fallback_tries == hole);
    prefix(1024);
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 1024);
    struct file_view released = {.base = (void *)(LOW - G), .size = G};
    hoi4_forget_lower(&released);
    assert(s->floor == first);
    released.base = (void *)first;
    hoi4_forget_lower(&released);
    assert(s->floor == first);
    released.base = (void *)(first - G);
    hoi4_forget_lower(&released);
    assert(!s->floor);
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 1024);
    released.base = (void *)(LOW - G);
    released.size = G + 1;
    hoi4_forget_lower(&released);
    assert(!s->floor);
    unsigned long searches = s->searches;
    setenv("MADEIRA_VA_SCAN_INTERIOR", "1", 1);
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 1024);
    unsetenv("MADEIRA_VA_SCAN_INTERIOR");
    assert(place(size, TYPE, DATA | VPROT_EXEC) == (void *)first && fallback_tries == 1024);
    assert(place(size, TYPE | MEM_TOP_DOWN, DATA) == (void *)(HIGH - size));
    assert(s->searches == searches);
    owner = NULL;
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 1024);
    owner = (void *)123;
    assert(s->searches == searches);
}
/* Reuse mixed holes under pressure. Compare every return (including NULL)
 * to the ordinary bottom-up search. Favoring recently used addresses can
 * fragment these windows even if every individual placement is valid. */
static int compare_view(const void *a, const void *b)
{
    uintptr_t left = (uintptr_t)((const struct file_view *)a)->base;
    uintptr_t right = (uintptr_t)((const struct file_view *)b)->base;
    return (left > right) - (left < right);
}

static void mixed(unsigned shuffled)
{
    enum
    {
        DEPTH = 32,
        REQUESTS = 768
    };
    void *expected[REQUESTS];
    uintptr_t first = LOW + 1152 * G;
    unsigned failures = 0;
    unsigned long probes[2] = {0};
    prefix(1152);
    window_end = first + (33 * DEPTH + 3) * G;
    for (unsigned mode = 0; mode < 2; mode++)
    {
        struct file_view live[DEPTH] = {0};
        unsigned seed = 0x345a810u;
        owner = mode ? (void *)(uintptr_t)(234 + shuffled) : NULL;
        for (unsigned j = 0; j < REQUESTS; ++j)
        {
            seed = seed * 1664525u + 1013904223u;
            unsigned hole = j < DEPTH ? j : (shuffled ? (seed >> 12) % DEPTH : j % DEPTH);
            if (live[hole].base)
                hoi4_forget_lower(&live[hole]);
            live[hole].base = NULL;
            unsigned used = 0;
            for (unsigned i = 0; i < DEPTH; ++i)
                if (live[i].base)
                    nodes[used++] = live[i];
            qsort(nodes, used, sizeof(nodes[0]), compare_view);
            views_tree.root = balanced(0, used);
            unsigned units = (seed >> 24) % 11 == 0 ? 17 : 33;
            if (j % 59 == 13)
                units = 5;
            size_t n = units * G;
            void *ptr = place(n, TYPE, DATA);
            probes[mode] += attempts;
            if (!mode)
                expected[j] = ptr;
            else
                assert(ptr == expected[j]);
            if (!ptr)
            {
                if (!mode)
                    ++failures;
                continue;
            }
            uintptr_t a = (uintptr_t)ptr;
            assert(a >= first && a + n <= window_end && !(a & (G - 1)));
            assert(!find_view_range(ptr, n));
            live[hole].base = ptr;
            live[hole].size = n;
        }
    }
    assert(probes[1] < probes[0] && failures > 0);
    printf("Mixed %s: %u identical placements including %u failures, probes %lu vs %lu\n",
           shuffled ? "shuffled" : "cyclic", REQUESTS, failures, probes[0], probes[1]);
    owner = (void *)123;
    window_end = HIGH;
    occupy(0, 0, 0, 0);
    nblocks = 0;
}

/* Match the iPad layout without hard-coding any device addresses.
 * Let the stock scanner decide how to place the first request. */
static void full_span(size_t size)
{
    owner = (void *)(uintptr_t)(900 + size / G);
    struct hoi4_recent *s = hoi4_slot(TYPE, DATA, 0, 0, size, G - 1, 0);
    uintptr_t first = LOW + 14864 * G;
    prefix(14864);
    assert(first + size < HIGH);
    window_end = first + size + 2 * G;
    ios_layerkit_lo = LOW - G;
    ios_layerkit_hi = HIGH + G;
    ios_layerkit_enforce = 1;
    unsigned long before = ios_layerkit_skips;
    assert(place(size, TYPE, DATA) == (void *)first);
    assert(ios_layerkit_skips > before && !ios_layerkit_enforce && s->floor == first);
    assert(!ios_va_interior_clear(first, first + size));
    for (unsigned j = 0; j < HOI4_HIT_LIMIT; j++)
        assert(place(size, TYPE, DATA) == (void *)first && attempts == 1);
    assert(s->hits == HOI4_HIT_LIMIT && s->cold == 1 && !s->floor && !s->guarded);
    assert(place(size, TYPE, DATA) == (void *)first && fallback_tries == 14864);
    assert(s->cold == 2 && !ios_layerkit_enforce);
    /* Reinstating the preference must immediately stop reuse. */
    ios_layerkit_enforce = 1;
    assert(!hoi4_try_recent(s, (void *)LOW, (void *)window_end, size, 3, G - 1));
    assert(ios_layerkit_enforce && !s->floor && s->guarded == 1);
    ios_layerkit_lo = ios_layerkit_hi = 0;
    window_end = HIGH;
    nblocks = 0;
}

int main(void)
{
    unsetenv("MADEIRA_VA_SCAN_INTERIOR");
    exercise(33 * G);
    exercise(17 * G);
    mixed(0);
    mixed(1);
    full_span(33 * G);
    full_span(17 * G);
    puts("Whole-window preference: stock first placement, 63 identical hits, rescan and reinstatement per size.");
    puts("Primary scan passed: 1023/1024 threshold, Wine walk, stale mappings, lower releases, expiry and "
         "fallback accounting.");
}
