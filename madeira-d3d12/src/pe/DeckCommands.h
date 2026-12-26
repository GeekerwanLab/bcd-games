/* SPDX-License-Identifier: GPL-3.0-only
 * GLaDiOS CPU command storage. Nothing in these pages is GPU-addressable.
 * Lifetime follows the owning list, including a detached execution snapshot.
 * The first four targets, depth and all subviews live in the hot record.
 * Extra targets cost 64 bytes per set (5-8). Temporal descriptors use 144.
 */
#ifndef IDECK_COMMANDS_H
#define IDECK_COMMANDS_H

struct ideck_half {
    struct mad_resource *rt[4];
    struct mad_rtvp v[4];
};
struct ideck_targets {
    struct ideck_half first;
    struct mad_resource *depth;
    struct mad_rtvp dv;
    struct ideck_half *other;
};
struct ideck_cmd_page {
    struct ideck_cmd_page *next;
    unsigned cap;
    unsigned reserved;
};
struct ideck_cmd_pool {
    struct ideck_cmd_page *head, *page;
    unsigned next;
};
_Static_assert(sizeof(struct ideck_half)==64,"color targets ABI");
_Static_assert(sizeof(struct ideck_targets)==88,"hot targets ABI");
_Static_assert(sizeof(struct bcd_fx_frame)==144,"temporal payload ABI");
_Static_assert(_Alignof(struct bcd_fx_frame)<=_Alignof(struct ideck_cmd_page),"temporal payload alignment");
_Static_assert(_Alignof(struct ideck_half)<=_Alignof(struct ideck_cmd_page),"attachment payload alignment");

static inline void *ideck_cmd_append(struct ideck_cmd_pool *pool, unsigned bytes) {
    struct ideck_cmd_page *page = pool->page;
    /* Only two internal sizes are possible. Never advance a cursor on failure. */
    if (bytes != sizeof(struct ideck_half) && bytes != sizeof(struct bcd_fx_frame)) return NULL;
    if (!page || page->cap - pool->next < bytes) {
        struct ideck_cmd_page **link = page ? &page->next : &pool->head;
        if (!*link) {
            unsigned cap=page ? (page->cap < 4096 ? page->cap*2 : 4096) : 256;
            struct ideck_cmd_page *p=(struct ideck_cmd_page *)malloc(sizeof(*p)+cap);
            if (!p) return NULL;
            p->next=NULL;
            p->cap=cap;
            *link=p;
        }
        pool->page=page=*link;
        pool->next=0;
    }
    unsigned off=pool->next;
    pool->next+=bytes;
    return (unsigned char *)(page+1)+off;
}
static inline void ideck_cmd_rewind(struct ideck_cmd_pool *pool) {
    pool->page=pool->head;
    pool->next=0;
}
static inline void ideck_cmd_exchange(struct ideck_cmd_pool *dst, struct ideck_cmd_pool *src) {
    struct ideck_cmd_pool empty=*dst;
    *dst=*src;
    *src=empty;
    ideck_cmd_rewind(src);
}
static inline void ideck_cmd_destroy(struct ideck_cmd_pool *pool) {
    struct ideck_cmd_page *p=pool->head;
    while (p) {
        struct ideck_cmd_page *next=p->next;
        free(p);
        p=next;
    }
    pool->head=NULL;
    ideck_cmd_rewind(pool);
}
/* Use the existing count's 4 bytes in the padding following mad_ck.
 * There is no request to allocate for an empty set. */
static inline int ideck_cmd_targets(struct ideck_cmd_pool *pool, struct ideck_targets *t, UINT n) {
    if (n>8) return 0;
    if (n<=4) { t->other=NULL; return 1; }
    t->other=ideck_cmd_append(pool,sizeof(*t->other));
    if (!t->other) return 0;
    memset(t->other,0,sizeof(*t->other));
    return 1;
}
static inline int ideck_cmd_clone_targets(struct ideck_cmd_pool *pool, struct ideck_targets *t) {
    if (!t->other) return 1;
    const struct ideck_half *source=t->other;
    t->other=ideck_cmd_append(pool,sizeof(*t->other));
    if (!t->other) return 0;
    *t->other=*source;
    return 1;
}
/* Bounds of the primary and overflow segments are fixed by OMSetRenderTargets.
 * Both destinations are always initialized, including stale view slots. */
static inline void ideck_cmd_load(const struct ideck_targets *t,struct mad_resource **rt,struct mad_rtvp *v) {
    memcpy(rt,t->first.rt,sizeof(t->first.rt));
    memcpy(v,t->first.v,sizeof(t->first.v));
    if (t->other) {
        memcpy(rt+4,t->other->rt,sizeof(t->other->rt));
        memcpy(v+4,t->other->v,sizeof(t->other->v));
    } else {
        memset(rt+4,0,sizeof(t->first.rt));
        memset(v+4,0,sizeof(t->first.v));
    }
}
#define IDECK_RT_VIEW(t,j) ((j)<4 ? &(t).first : (t).other)
#define IDECK_RT_SLOT(t,j) (IDECK_RT_VIEW(t,j)->rt[(j)&3])
#define IDECK_RT_PART(t,j) (IDECK_RT_VIEW(t,j)->v[(j)&3])
#endif
