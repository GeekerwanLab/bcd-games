// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission under GPL-3.0 section 7 applies. See LICENSE-EXCEPTION.md.

#define VPROT_READ 0x01
#define VPROT_WRITE 0x02
#define VPROT_COMMITTED 0x20
static const uintptr_t granularity_mask = 65535;
static void *owner = (void *)123;
static void *hoi4_owner(void)
{
    return owner;
}

/* Use the production Wine range search on a small sorted tree of guest
 * views. The mock only supplies tree construction and host state. */
struct wine_rb_entry
{
    struct wine_rb_entry *left, *right;
};
struct file_view
{
    void *base;
    size_t size;
    struct wine_rb_entry entry;
};
static struct
{
    struct wine_rb_entry *root;
} views_tree;
#define WINE_RB_ENTRY_VALUE(p, t, f) ((t *)((char *)(p) - offsetof(t, f)))
static struct file_view nodes[128];
static struct wine_rb_entry *balanced(unsigned lo, unsigned hi)
{
    if (lo >= hi)
        return NULL;
    unsigned m = lo + (hi - lo) / 2;
    nodes[m].entry.left = balanced(lo, m);
    nodes[m].entry.right = balanced(m + 1, hi);
    return &nodes[m].entry;
}
static void occupy(uintptr_t start, size_t stride, unsigned count, uintptr_t vacancy)
{
    unsigned used = 0;
    assert(count <= sizeof(nodes) / sizeof(nodes[0]));
    for (unsigned i = 0; i < count; ++i)
    {
        uintptr_t a = start + i * stride;
        if (a == vacancy)
            continue;
        nodes[used].base = (void *)a;
        nodes[used++].size = stride;
    }
    views_tree.root = balanced(0, used);
}
