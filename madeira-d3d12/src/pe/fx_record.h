/* Calls are synchronous from the guest. Only the operation and validated
 * resources are recorded. No shader guessing or reinterpretation of UI images. */
static int bcd_fx_view(struct mad_resource *r, struct mad_device *d,
                       UINT w, UINT h, UINT x, UINT y) {
    return r && r->vtbl == &g_res_vtbl && r->owner == d && r->texture &&
           r->desc.Dimension == D3D12_RESOURCE_DIMENSION_TEXTURE2D &&
           r->desc.DepthOrArraySize == 1 && r->desc.SampleDesc.Count == 1 &&
           r->width <= 16384 && r->height <= 16384 && w && h &&
           w <= r->width && h <= r->height && x <= r->width-w && y <= r->height-h;
}
static int bcd_fx_2d(struct mad_resource *r) {
    if (!r->bcd_fx_2d) r->bcd_fx_2d=mad_resolve_view(r,r->tex_pf,0,0);
    return r->bcd_fx_2d!=0;
}
static HRESULT bcd_fx_bad(const struct bcd_fx_request *r, const char *reason) {
    static LONG rejected;
    if (InterlockedIncrement(&rejected) <= 8)
        d3d12_log("[fx-reject] %s op=%u src=%ux%u dst=%ux%u flags=%x\n", reason,r->op,r->iw,r->ih,r->ow,r->oh,r->flags);
    return E_INVALIDARG;
}
/* Use only the bound root signature and descriptor heap at execution.
 * UE can populate a volatile table after list_Dispatch returns. */
struct ideck_xess_bindings {
    UINT64 srv[64], uav[64];
    unsigned ns, nu, filtered, short_srv;
};
static int ideck_xess_tables(const struct mad_exec *e, int graphics, struct ideck_xess_bindings *b,
                             const struct ideck_xess_layout *layout, int verify_writes) {
    UINT64 seen = 0;
    int wrote = 0;
    const struct mad_rootsig *rs = graphics ? e->rs : e->crs;
    const UINT64 *tab = graphics ? e->root : e->croot;
    const struct mad_heap *heap = e->srv;
    if (!rs || !rs->ranges || rs->nparams > MAD_ROOT_PARAM_MAX || !heap ||
        heap->owner != e->q->device || !heap->cpu) return 0;
    for (UINT i=0; i<rs->nparams; ++i) {
        const struct madeira_ir_root_param *p=&rs->params[i];
        UINT64 base, run=0;
        if (p->type != MADEIRA_IR_PARAM_TABLE || !tab[i]) continue;
        if (p->first_range > rs->nranges || p->num_ranges > rs->nranges - p->first_range) return 0;
        if (p->num_ranges && rs->ranges[p->first_range].range_type == MADEIRA_IR_RANGE_SAMPLER) continue;
        if (tab[i] < heap->gpu_address || (tab[i]-heap->gpu_address) % sizeof(struct mad_descriptor)) return 0;
        base=(tab[i]-heap->gpu_address) / sizeof(struct mad_descriptor);
        for (UINT j=0; j<p->num_ranges; ++j) {
            const struct madeira_ir_root_range *rg=&rs->ranges[p->first_range+j];
            UINT64 off=rg->table_offset == ~0u ? run : rg->table_offset;
            run=off+rg->num_descriptors;
            if (rg->range_type != MADEIRA_IR_RANGE_SRV && rg->range_type != MADEIRA_IR_RANGE_UAV) continue;
            if (rg->num_descriptors > 64 || base > heap->count) return 0;
            if (!layout && run > heap->count - base) {
                b->short_srv = rg->range_type == MADEIRA_IR_RANGE_SRV;
                return 0;
            }
            int write=rg->range_type == MADEIRA_IR_RANGE_UAV;
            UINT64 *views=write ? b->uav : b->srv;
            unsigned *count=write ? &b->nu : &b->ns;
            for (UINT k=0; k<rg->num_descriptors; ++k) {
                int declared = 0;
                if (layout) {
                    /* Resolve by shader register and space, never by slot order.
                     * APPEND always advances by the full physical range. */
                    const UINT64 reg = (UINT64)rg->base_register + k;
                    declared = rg->register_space == layout->space && reg < 64 &&
                               (write ? reg == layout->write : !!(layout->reads & ((UINT64)1 << reg)));
                    if (!declared && !(verify_writes && write)) {
                        ++b->filtered;
                        continue;
                    }
                    if (off+k >= heap->count - base) return 0;
                    if (write && declared) {
                        if (wrote) return 0;
                        wrote = 1;
                    } else if (!write) {
                        const UINT64 bit = (UINT64)1 << reg;
                        if (seen & bit) return 0;
                        seen |= bit;
                    }
                }
                const struct mad_descriptor *de=&heap->cpu[base+off+k];
                if (declared && (!de->texture_view_id || de->gpu_va || (de->metadata >> 63))) return 0;
                if (!de->texture_view_id || de->gpu_va || (de->metadata >> 63)) continue;
                unsigned n=0;
                while (n < *count && views[n] != de->texture_view_id) ++n;
                if (n != *count) continue;
                if (*count >= 64) return 0;
                views[(*count)++]=de->texture_view_id;
            }
        }
    }
    return !layout || (wrote && seen == layout->reads);
}

static void ideck_xess_drop(struct mad_queue *q) {
    struct ideck_xess_pair old=q->xess;
    q->xess=(struct ideck_xess_pair){0};
    if (old.motion) ID3D12Resource_Release((ID3D12Resource *)old.motion);
    if (old.depth) ID3D12Resource_Release((ID3D12Resource *)old.depth);
}

/* A last Release decrements refs before removing the view from the device
 * list. Do not resurrect the zero-ref object, even under list_lock. */
static int ideck_xess_retain(struct mad_resource *r) {
    LONG n=InterlockedCompareExchange(&r->refs,0,0);
    while (n > 0 && n < LONG_MAX) {
        LONG old=InterlockedCompareExchange(&r->refs,n+1,n);
        if (old == n) return 1;
        n=old;
    }
    return 0;
}

/* Caller holds view_lock. The bounded UAV-clear registry may evict an
 * entry. The resource's own base id and view cache are authoritative. */
static UINT ideck_xess_view(struct mad_resource *r, UINT64 id) {
    if (r->gpu_resource_id == id) return r->tex_pf;
    for (UINT i=0; i<r->nxview; ++i) {
        if (r->xview[i].id == id && !r->xview[i].lvl0 && !r->xview[i].sl0 && r->xview[i].nsl == 1)
            return r->xview[i].pf;
    }
    return 0;
}

/* Select distinct resources by actual view id, usage, dimensions and
 * format. A padded table can contain unrelated descriptors; two possible
 * motion, velocity or scene-depth images are ambiguous and rejected. */
static const char *ideck_xess_pair_views(struct mad_queue *q, const struct ideck_xess_bindings *b,
                                         UINT w, UINT h, UINT *serial, UINT *velocity_pf,
                                         struct ideck_xess_pair *candidate) {
    struct mad_device *d=q->device;
    struct mad_resource *m=NULL, *depth=NULL, *undo=NULL;
    struct { UINT width, height, pf; } velocities[64];
    UINT real=0, constants=0, constant_pf=0;
    const char *why=NULL;
    UINT64 view=0;
    AcquireSRWLockShared(&d->list_lock);
    EnterCriticalSection(&d->view_lock);
    for (UINT i=0; i<d->nuav && !why; ++i) {
        struct mad_resource *t=d->uav_res[i];
        if (!bcd_fx_view(t,d,w,h,0,0) || !(t->desc.Flags & D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS) ||
            (t->tex_pf != WMTPixelFormatRG16Float && t->tex_pf != WMTPixelFormatRG32Float)) continue;
        for (UINT k=0; k<b->nu; ++k) {
            if (ideck_xess_view(t,b->uav[k]) != (UINT)t->tex_pf) continue;
            if (m && m != t) { why="multiple-motion"; break; }
            m=t; view=b->uav[k]; *serial=t->serial;
        }
    }
    if (!m) why="motion-view";
    for (UINT i=0; i<d->nsrv && !why; ++i) {
        struct mad_resource *t=d->srv_res[i];
        if (!t || !t->texture || t->owner != d) continue;
        int constant=t->width == 1 && t->height == 1 && !t->is_depth;
        if (!bcd_fx_view(t,d,constant ? 1 : (w+1)/2,constant ? 1 : (h+1)/2,0,0)) continue;
        for (UINT k=0; k<b->ns; ++k) {
            UINT pf=ideck_xess_view(t,b->srv[k]);
            if (t->is_depth && pf == (UINT)t->tex_pf && (pf == WMTPixelFormatDepth32Float ||
                pf == WMTPixelFormatDepth32Float_Stencil8 || pf == WMTPixelFormatDepth16Unorm)) {
                if (depth && t != depth) { why="multiple-depth"; break; }
                depth=t;
            } else if (!t->is_depth && (pf == WMTPixelFormatRG16Unorm || pf == WMTPixelFormatRGBA16Unorm ||
                       (constant && pf == WMTPixelFormatRGBA8Unorm))) {
                if (constant) { ++constants; constant_pf=pf; }
                else {
                    if (real >= 64) { why="multiple-velocity"; break; }
                    velocities[real].width=t->width;
                    velocities[real].height=t->height;
                    velocities[real++].pf=pf;
                }
                break; /* Count each resource only once, even with multiple SRVs. */
            }
        }
    }
    /* UE can pad the SRV table with 1x1 constants. A real GBuffer velocity
     * image must match the unique scene depth, irrespective of table order.
     * This only identifies the pass. MetalFX consumes the verified motion UAV. */
    if (!why && !depth) why="missing-depth";
    if (!why && real) {
        for (UINT i=0; i<real; ++i) {
            if (velocities[i].width != depth->width || velocities[i].height != depth->height) continue;
            if (*velocity_pf) { why="multiple-velocity"; break; }
            *velocity_pf=velocities[i].pf;
        }
        if (!*velocity_pf) why="velocity-extent";
        else if (!why && constants) ++q->xess_stats.ignored_constants;
    } else if (!why) {
        if (!constants) why="missing-velocity";
        else if (constants != 1) why="multiple-velocity";
        else { *velocity_pf=constant_pf; ++q->xess_stats.constant_only; }
    }
    if (!why) {
        if (!ideck_xess_retain(m)) why="retired-motion";
        else if (!ideck_xess_retain(depth)) { undo=m; why="retired-depth"; }
        else {
            /* Transfer this candidate only after both pins succeeded. A later
             * mask MainCS may also match our tile sizes and carry unused SRV
             * slots. It must not erase a proven, non-overlapping producer. */
            *candidate=(struct ideck_xess_pair){m,depth,
                __atomic_load_n(&d->xess_gpu_frame,__ATOMIC_ACQUIRE),view};
        }
    }
    LeaveCriticalSection(&d->view_lock);
    ReleaseSRWLockShared(&d->list_lock);
    if (undo) ID3D12Resource_Release((ID3D12Resource *)undo);
    return why;
}

/* Cumulative counts are queue-local under submit_lock. Recording can run
 * concurrently, so the device counter is atomic. Present also reports if
 * the client stopped submitting XeSS frames altogether. */
static void ideck_xess_report(struct mad_queue *q, const char *event, UINT64 frame) {
    const struct ideck_xess_stats *s=&q->xess_stats;
    d3d12_log("[fx-xess-stats] %s q=%p frame=%llu recorded=%u execute=%u encoded=%u absent=%u expired=%u wrong=%u invalidDepth=%u encodeFailed=%u "
              "candidates=%u bound=%u incomplete=%u table=%u noMotion=%u noDepth=%u noVelocity=%u ambiguous=%u retired=%u "
              "writes=%u unknown=%u replaced=%u presentDrop=%u ignored1x1=%u only1x1=%u multiVelocity=%u psv=%u filtered=%u checkedTails=%u last=%s\n",
              event,(void *)q,(unsigned long long)frame,(UINT)InterlockedCompareExchange(&q->device->xess_recorded,0,0),
              s->execute,s->encoded,s->absent,s->expired,s->wrong,s->bad_depth,s->encode_failed,
              s->candidates,s->bound,s->incomplete,s->bad_table,s->no_motion,s->no_depth,s->no_velocity,s->ambiguous,s->retired,
              s->writes,s->unknown,s->replaced,s->presented,s->ignored_constants,s->constant_only,s->multiple_velocity,
              s->reflected,s->filtered_slots,s->checked_tails,s->last ? s->last : "-");
}

static void ideck_xess_dispatched(struct mad_exec *e, const struct mad_cmd *c) {
    struct mad_queue *q=e->q;
    UINT w=q->device->bcd_fx.mid_w, h=q->device->bcd_fx.mid_h;
    if (!w || !h || c->u.dispatch.z != 1 || !e->cpso || !e->cpso->is_compute) return;
    /* The producer writes one motion texel per thread. The independent
     * mask pass can have the same entry name but covers only the input. */
    const UINT *tg=e->cpso->tg;
    if (!tg[0] || !tg[1] || tg[2] != 1 ||
        c->u.dispatch.x != (w-1)/tg[0]+1 || c->u.dispatch.y != (h-1)/tg[1]+1 ||
        strcmp(e->cpso->vs_name,"MainCS")) return;
    struct ideck_xess_bindings b={0};
    const char *why=NULL;
    UINT serial=0, vpf=0;
    static LONG hits, misses;
    struct ideck_xess_stats *s=&q->xess_stats;
    struct ideck_xess_pair candidate={0};
    ++s->candidates;
    const struct ideck_xess_layout *layout = &e->cpso->xess_layout;
    if (!layout->reads) layout = NULL;
    if (layout) ++s->reflected;
    if (!ideck_xess_tables(e,0,&b,layout,0)) { why="table-bounds"; ++s->bad_table; }
    else if (!b.nu || b.ns<2) { why="binding-count"; ++s->incomplete; }
    else {
        why=ideck_xess_pair_views(q,&b,w,h,&serial,&vpf,&candidate);
        if (!why) {
            if (q->xess.motion) { ++s->replaced; ideck_xess_drop(q); }
            q->xess=candidate;
            ++s->bound;
        } else if (!strcmp(why,"motion-view")) ++s->no_motion;
        else if (!strcmp(why,"missing-depth")) ++s->no_depth;
        else if (!strcmp(why,"missing-velocity") || !strcmp(why,"velocity-extent")) ++s->no_velocity;
        else if (!strncmp(why,"retired-",8)) ++s->retired;
        else {
            ++s->ambiguous;
            if (!strcmp(why,"multiple-velocity")) ++s->multiple_velocity;
        }
    }
    s->filtered_slots += b.filtered;
    if (s->candidates == 1 && layout)
        d3d12_log("[fx-xess-psv] space=%u reads=%llx write=%u srv=%u uav=%u filtered=%u\n",
                  layout->space,(unsigned long long)layout->reads,layout->write,b.ns,b.nu,b.filtered);
    if (!why || !q->xess.motion) s->last=why ? why : "bound";
    if (InterlockedIncrement(why ? &misses : &hits) <= (why ? 8 : 4))
        d3d12_log("[fx-xess-producer] replay=%s q=%p type=%u cmd=%u frame=%llu groups=%ux%u srv=%u uav=%u serial=%u view=%llx depth=%ux%u/pf%u velocity=%u\n",
                 why ? why : "bound",(void *)q,(UINT)q->type,e->cur,
                 (unsigned long long)__atomic_load_n(&q->device->xess_gpu_frame,__ATOMIC_ACQUIRE),
                 c->u.dispatch.x,c->u.dispatch.y,b.ns,b.nu,serial,(unsigned long long)q->xess.view,
                 q->xess.depth ? q->xess.depth->width : 0,q->xess.depth ? q->xess.depth->height : 0,
                 q->xess.depth ? (UINT)q->xess.depth->tex_pf : 0,vpf);
}

/* Never consume an earlier writer after a clear, an overlapping blit, a
 * new dispatch/draw writing that UAV, or another untraceable write. */
static void ideck_xess_writes(struct mad_exec *e, const struct mad_cmd *c) {
    struct mad_queue *q=e->q;
    struct mad_resource *m=q->xess.motion, *z=q->xess.depth, *target=NULL;
    struct ideck_xess_stats *s=&q->xess_stats;
    switch (c->kind) {
    case MC_DISPATCH: case MC_DRAW: case MC_DRAW_INDEXED: {
        int draw=c->kind != MC_DISPATCH;
        struct ideck_xess_bindings b={0};
        if (draw && e->depth == z) goto overwrite;
        for (UINT i=0; draw && i<e->nrt && i<8; ++i)
            if (e->rt[i] == m || e->rt[i] == z) goto overwrite;
        /* Keep the original write check. Only a short, read-only table
         * in a direct compute pass can be retried. Discard partial results,
         * prove every declared input fits, and still scan ALL UAV slots. */
        if (!ideck_xess_tables(e,draw,&b,NULL,1)) {
            if (!b.short_srv || draw || !e->cpso || !e->cpso->is_compute ||
                !e->cpso->xess_layout.reads) goto unknown;
            b=(struct ideck_xess_bindings){0};
            if (!ideck_xess_tables(e,0,&b,&e->cpso->xess_layout,1)) goto unknown;
            ++s->checked_tails;
        }
        int writes=0;
        EnterCriticalSection(&q->device->view_lock);
        for (UINT i=0; i<b.nu; ++i)
            if (ideck_xess_view(m,b.uav[i]) || ideck_xess_view(z,b.uav[i])) { writes=1; break; }
        LeaveCriticalSection(&q->device->view_lock);
        if (writes) goto overwrite;
        return;
    }
    case MC_DISPATCH_INDIRECT: case MC_DRAW_INDIRECT: case MC_DRAW_INDEXED_INDIRECT:
        goto unknown;
    case MC_CLEAR_RT: case MC_CLEAR_DS: target=c->u.clear.res; break;
    case MC_FILL_TEX: target=c->u.filltex.res; break;
    case MC_COPY_B2T: target=c->u.bt.tex; break;
    case MC_COPY_T2T: case MC_RESOLVE: target=c->u.tt.dst; break;
    case MC_DISCARD: target=c->u.discard.res; break;
    default: return;
    }
    if (target != m && target != z) return;
overwrite:
    ++s->writes; s->last="overwrite"; ideck_xess_drop(q); return;
unknown:
    ++s->unknown; s->last="untraceable"; ideck_xess_drop(q);
}

static void ideck_xess_encode(struct mad_exec *e, const struct bcd_fx_frame *packet) {
    struct mad_queue *q=e->q;
    struct mad_device *d=q->device;
    struct bcd_fx_frame p=*packet;
    UINT64 frame=__atomic_load_n(&d->xess_gpu_frame,__ATOMIC_ACQUIRE);
    const char *why=NULL;
    static LONG hits, misses;
    struct ideck_xess_stats *s=&q->xess_stats;
    ++s->execute;
    if (!q->xess.depth) { why="no-producer"; ++s->absent; }
    else if (q->xess.frame != frame) { why="expired"; ++s->expired; }
    else if (p.motion != q->xess.motion) { why="wrong-motion"; ++s->wrong; }
    else if (!bcd_fx_view(q->xess.depth,d,p.props.base.input_content_width,p.props.base.input_content_height,
                          p.props.dx,p.props.dy)) { why="depth-extent"; ++s->bad_depth; }
    else {
        p.depth=q->xess.depth;
        AcquireSRWLockExclusive(&d->bcd_fx.lock);
        if (!bcd_fx_2d(p.depth)) { why="depth-view"; ++s->bad_depth; }
        ReleaseSRWLockExclusive(&d->bcd_fx.lock);
    }
    if (InterlockedIncrement(why ? &misses : &hits) <= (why ? 8 : 4))
        d3d12_log("[fx-xess-queue] %s reason=%s q=%p type=%u frame=%llu need=%u producer=%u last=%s\n",
                  why ? "rejected" : "ordered",why ? why : "bound",(void *)q,(UINT)q->type,
                  (unsigned long long)frame,p.motion->serial,q->xess.motion ? q->xess.motion->serial : 0,
                  s->last ? s->last : "-");
    if (s->reset) p.props.base.reset=true;
    if (why) { MAD_SKIP(e); s->reset=1; }
    else if (bcd_fx_encode_payload(e,&p)) { ++s->encoded; s->reset=0; }
    else { ++s->encode_failed; s->reset=1; }
    ideck_xess_drop(q);
    if (s->execute%600 == 0) ideck_xess_report(q,"execute",frame);
}

__declspec(dllexport) HRESULT WINAPI MadeiraD3D12MetalFXV1(struct bcd_fx_request *r) {
    struct mad_device *d;
    struct mad_list *l;
    struct mad_cmd *packet;
    struct bcd_fx_frame p;
    struct WMTFXTemporalScalerProps *a;
    int ready, deferred;
    if (!r || r->size != sizeof *r) return E_INVALIDARG;
    d = (struct mad_device *)(uintptr_t)r->device;
    if (!d || d->vtbl != &g_device_vtbl) return bcd_fx_bad(r,"foreign device");
    if (r->op == BCD_FX_QUERY) {
        if (bcd_fx_session(d) != 1 || !MTLDevice_supportsFXTemporalScaler(d->mtl_device)) return E_NOTIMPL;
        char route[24];
        /* The XeSS adapter reserves the history high bit. An NGX probe
         * in a dual session must never enable dispatch tracking by itself. */
        int xe=r->history == 0x80000000u;
        if (!mad_cfg_str_pe("bcd-fx-backend",route,sizeof route) ||
            (strcmp(route,"dual") && strcmp(route,xe ? "xess" : "ngx"))) return E_NOTIMPL;
        if (xe) __atomic_store_n(&d->xess_on,1,__ATOMIC_RELEASE);
        r->iw = d->bcd_fx.input_w; r->ih = d->bcd_fx.input_h;
        r->ow = d->bcd_fx.mid_w; r->oh = d->bcd_fx.mid_h;
        r->sw = d->bcd_fx.screen_w; r->sh = d->bcd_fx.screen_h;
        return S_OK;
    }
    if (r->op != BCD_FX_FRAME || !r->history) return E_INVALIDARG;
    l = (struct mad_list *)(uintptr_t)r->list;
    if (!l || l->vtbl != &g_list_vtbl || l->closed || l->device != d ||
        (l->type != D3D12_COMMAND_LIST_TYPE_DIRECT && l->type != D3D12_COMMAND_LIST_TYPE_COMPUTE))
        return bcd_fx_bad(r,"foreign or closed command list");
    if (!r->iw || !r->ih || r->ow < r->iw || r->oh < r->ih || r->ow > 8192 || r->oh > 8192 ||
        r->ow > 2*r->iw || r->oh > 2*r->ih) return bcd_fx_bad(r,"unsupported scale");
    if (!isfinite(r->jitter_x) || !isfinite(r->jitter_y) || !isfinite(r->scale_x) || !isfinite(r->scale_y) ||
        !isfinite(r->pre_exposure) || r->pre_exposure <= 0 || !r->scale_x || !r->scale_y)
        return bcd_fx_bad(r,"invalid frame parameters");
    memset(&p,0,sizeof p);
    p.color = (struct mad_resource *)(uintptr_t)r->color;
    p.depth = (struct mad_resource *)(uintptr_t)r->depth;
    p.output = (struct mad_resource *)(uintptr_t)r->output;
    p.motion = (struct mad_resource *)(uintptr_t)r->motion;
    if (!(r->flags & 64)) p.exposure = (struct mad_resource *)(uintptr_t)r->exposure;
    if (!bcd_fx_view(p.color,d,r->iw,r->ih,r->cx,r->cy)) return bcd_fx_bad(r,"color");
    /* Only the high-resolution, inverted-Z XeSS route can omit depth.
     * Volatile SRV/UAV tables are not final until queue execution. */
    deferred = !p.depth && (r->history & 0x80000000u) && !(r->flags & 2) && (r->flags & 8) &&
               __atomic_load_n(&d->xess_on,__ATOMIC_ACQUIRE) &&
               r->ow == (UINT)d->bcd_fx.mid_w && r->oh == (UINT)d->bcd_fx.mid_h;
    if (!deferred && !bcd_fx_view(p.depth,d,r->iw,r->ih,r->dx,r->dy)) return bcd_fx_bad(r,"depth");
    if (!bcd_fx_view(p.motion,d,(r->flags & 2)?r->iw:r->ow,(r->flags & 2)?r->ih:r->oh,r->mx,r->my))
        return bcd_fx_bad(r,"motion");
    if (!bcd_fx_view(p.output,d,r->ow,r->oh,r->ox,r->oy) ||
        !(p.output->desc.Flags & D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS) ||
        p.output==p.color || p.output==p.depth || p.output==p.motion || p.output==p.exposure)
        return bcd_fx_bad(r,"output");
    if (!bcd_fx_color_format(p.color->tex_pf) || !bcd_fx_color_format(p.output->tex_pf) ||
        (!deferred && p.depth->tex_pf != WMTPixelFormatDepth32Float && p.depth->tex_pf != WMTPixelFormatDepth32Float_Stencil8 &&
         p.depth->tex_pf != WMTPixelFormatR32Float && p.depth->tex_pf != WMTPixelFormatDepth16Unorm) ||
        (p.motion->tex_pf != WMTPixelFormatRG16Float && p.motion->tex_pf != WMTPixelFormatRG32Float)) {
        static LONG said;
        if (InterlockedIncrement(&said)<=4) d3d12_log("[fx-reject] formats=%u/%u/%u/%u\n",
            (UINT)p.color->tex_pf,p.depth ? (UINT)p.depth->tex_pf : 0,(UINT)p.motion->tex_pf,(UINT)p.output->tex_pf);
        return bcd_fx_bad(r,"formats");
    }
    if (p.exposure && (!bcd_fx_view(p.exposure,d,1,1,0,0) || p.exposure->width!=1 || p.exposure->height!=1 ||
        (p.exposure->tex_pf != WMTPixelFormatR16Float && p.exposure->tex_pf != WMTPixelFormatR32Float)))
        return bcd_fx_bad(r,"exposure");
    p.out_w=r->ow; p.out_h=r->oh;
    if (r->mask) {
        struct mad_resource *m=(struct mad_resource *)(uintptr_t)r->mask;
        if (m==p.output || !bcd_fx_view(m,d,r->iw,r->ih,r->rx,r->ry))
            return bcd_fx_bad(r,"reactive mask");
        /* Only single-channel masks with values in [0,1] have the
         * semantics of the MetalFX reactive input. */
        if (m->tex_pf==WMTPixelFormatR8Unorm || m->tex_pf==WMTPixelFormatR16Float ||
            m->tex_pf==WMTPixelFormatR32Float) {
            p.mask=m;p.props.rx=r->rx;p.props.ry=r->ry;
        } else {
            static LONG skipped;
            if (InterlockedIncrement(&skipped)==1)
                d3d12_log("[fx-temporal] unsupported mask format %u, running without mask\n",(UINT)m->tex_pf);
        }
    }
    p.history=r->history; p.flags=r->flags;
    p.props.cx=r->cx; p.props.cy=r->cy; p.props.dx=r->dx; p.props.dy=r->dy;
    p.props.mx=r->mx; p.props.my=r->my; p.props.ox=r->ox; p.props.oy=r->oy;
    a=&p.props.base;
    a->input_content_width=r->iw; a->input_content_height=r->ih;
    a->motion_vector_scale_x=r->scale_x; a->motion_vector_scale_y=r->scale_y;
    a->jitter_offset_x=r->jitter_x; a->jitter_offset_y=r->jitter_y;
    a->depth_reversed=!!(r->flags & 8); a->pre_exposure=r->pre_exposure;
    a->reset=!!r->reset;
    AcquireSRWLockExclusive(&d->bcd_fx.lock);
    ready=bcd_fx_plan_locked(&d->bcd_fx)==1 && bcd_fx_2d(p.color) && (deferred || bcd_fx_2d(p.depth)) && bcd_fx_2d(p.motion) &&
          bcd_fx_2d(p.output) && (!p.exposure || bcd_fx_2d(p.exposure)) &&
          (!p.mask || bcd_fx_2d(p.mask)) && (deferred || bcd_fx_temporal_locked(d,&p));
    ReleaseSRWLockExclusive(&d->bcd_fx.lock);
    if (!ready) return bcd_fx_bad(r,"MetalFX unavailable");
    packet=mad_list_push(l,MC_BCD_FX);
    if (!packet) return E_OUTOFMEMORY;
    if (p.mask) p.props.mask=p.mask->bcd_fx_2d;
    *packet->u.fx=p;
    if (deferred) InterlockedIncrement(&d->xess_recorded);
    mad_list_note_used(l,p.color); mad_list_note_used(l,p.depth);
    mad_list_note_used(l,p.motion); mad_list_note_used(l,p.output);
    mad_list_note_used(l,p.exposure);
    if (p.mask) mad_list_note_used(l,p.mask);
    return S_OK;
}
