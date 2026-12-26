/* Record a first-class GPU operation. No CPU readback, no present-time
 * estimation of motion and no change to command buffer submission cadence. */
static int bcd_fx_plan_locked(struct bcd_fx_cache *c) {
    char values[72], route[24], extra;
    if (__atomic_load_n(&c->config_read,__ATOMIC_RELAXED)) return c->active;
    __atomic_store_n(&c->config_read,1,__ATOMIC_RELAXED);
    if (!mad_cfg_str_pe("bcd-fx-plan", values, sizeof values) ||
        !mad_cfg_str_pe("bcd-fx-backend", route, sizeof route) ||
        (strcmp(route, "ngx") && strcmp(route, "xess") && strcmp(route, "dual") && strcmp(route, "native"))) return 0;
    if (sscanf(values, "%4d,%4d,%4d,%4d,%4d,%4d%c", &c->input_w, &c->input_h, &c->mid_w,
               &c->mid_h, &c->screen_w, &c->screen_h, &extra) != 6) return 0;
    if (c->input_w < 256 || c->input_h < 160 || c->mid_w < c->input_w || c->mid_h < c->input_h ||
        c->mid_w > c->input_w * 2 || c->mid_h > c->input_h * 2 || c->screen_w > 8192 || c->screen_h > 8192 ||
        c->mid_w > c->screen_w || c->mid_h > c->screen_h ||
        c->mid_w * 2 < c->screen_w || c->mid_h * 2 < c->screen_h) return 0;
    c->active = !strcmp(route,"native") ? 2 : 1;
    d3d12_log("[fx-plan] source=%s requested=%dx%d -> %dx%d -> %dx%d\n",route,c->input_w,c->input_h,c->mid_w,c->mid_h,c->screen_w,c->screen_h);
    return c->active;
}
static int bcd_fx_session(struct mad_device *d) {
    struct bcd_fx_cache *c = &d->bcd_fx;
    int mode;
    if (__atomic_load_n(&c->config_read,__ATOMIC_ACQUIRE)==2) return c->active;
    AcquireSRWLockExclusive(&c->lock);
    mode = bcd_fx_plan_locked(c);
    __atomic_store_n(&c->config_read,2,__ATOMIC_RELEASE);
    ReleaseSRWLockExclusive(&c->lock);
    return mode;
}
static int bcd_fx_color_format(enum WMTPixelFormat pf) {
    return pf == WMTPixelFormatRGBA16Float || pf == WMTPixelFormatBGRA8Unorm ||
           pf == WMTPixelFormatRGBA8Unorm || pf == WMTPixelFormatRG11B10Float ||
           pf == WMTPixelFormatRGB10A2Unorm;
}
static int bcd_fx_temporal_locked(struct mad_device *d, const struct bcd_fx_frame *p) {
    struct bcd_fx_cache *c = &d->bcd_fx;
    struct bcd_wmt_info desc;
    struct WMTFXTemporalScalerInfo info;
    obj_handle_t next;
    memset(&info,0,sizeof info);
    info.color_format = p->color->tex_pf;
    info.output_format = p->output->tex_pf;
    info.depth_format = p->depth->tex_pf;
    info.motion_format = p->motion->tex_pf;
    info.input_width = BCD_FX_TAG | p->color->width; info.input_height = p->color->height;
    info.output_width = p->out_w; info.output_height = p->out_h;
    info.auto_exposure = !!(p->flags & 64);
    info.input_content_properties_enabled = true;
    info.input_content_min_scale = 1.0f; info.input_content_max_scale = 2.0f;
    info.requires_synchronous_initialization = true;
    memset(&desc,0,sizeof desc);
    desc.base = info;
    desc.output_motion = !(p->flags & 2);
    desc.jittered = !!(p->flags & 4);
    desc.mask_format = p->mask ? (uint32_t)p->mask->tex_pf : 0;
    if (c->scaler && !memcmp(&c->descriptor,&desc,sizeof desc)) return 1;
    next = MTLDevice_newTemporalScaler(d->mtl_device, &desc.base);
    if (!next) return 0;
    if (c->scaler) NSObject_release(c->scaler);
    c->scaler = next;
    c->descriptor = desc;
    c->has_frame = 0;
    return 1;
}

static int bcd_fx_encode_payload(struct mad_exec *e, const struct bcd_fx_frame *p) {
    struct mad_device *d = e->q->device;
    struct bcd_fx_cache *cache = &d->bcd_fx;
    struct bcd_wmt_props data = p->props;
    struct WMTFXTemporalScalerProps a = data.base;
    obj_handle_t fence;
    LONG number;
    /* Like a resolve, the operation consumes the latest image, including
     * deferred clears. End any open encoder first, then join parallel work
     * on the very command buffer being encoded, including a split replay. */
    while (e->npend) exec_flush_clear(e, 0);
    exec_end(e);
    fence = e->mode ? mad_enc_fence_obj(d) : 0;
    if (e->q->f6_npend && fence) {
        obj_handle_t sync = MTLCommandBuffer_blitCommandEncoder(e->cb);
        if (!sync) { d3d12_log("[fx-temporal] fence join failed\n"); MAD_SKIP(e); return 0; }
        f6_drain(e, F6_BLIT, sync);
        f6_encode(sync, F6_BLIT, NULL, 0, fence);
        MTLCommandEncoder_endEncoding(sync);
    }
    AcquireSRWLockExclusive(&cache->lock);
    if (!bcd_fx_temporal_locked(d,p)) {
        ReleaseSRWLockExclusive(&cache->lock);
        d3d12_log("[fx-temporal] scaler unavailable during replay\n");
        MAD_SKIP(e); return 0;
    }
    if (!cache->has_frame || cache->history != p->history) a.reset = true;
    cache->history = p->history;
    cache->has_frame = 1;
    data.base = a; data.base.input_content_width |= BCD_FX_TAG;
    MTLCommandBuffer_encodeTemporalScale(e->cb,cache->scaler,p->color->bcd_fx_2d,p->output->bcd_fx_2d,p->depth->bcd_fx_2d,
                                         p->motion->bcd_fx_2d,p->exposure ? p->exposure->bcd_fx_2d : 0,fence,&data.base);
    number = InterlockedIncrement(&cache->frame_count);
    UINT provider=(p->history & 0x80000000u) ? 2u : 1u;
    int first=!(d->fx_providers & provider);
    d->fx_providers|=provider;
    ReleaseSRWLockExclusive(&cache->lock);
    if (first) d3d12_log("[fx-provider] source=%s frame=%ld history=%u\n",
                        provider == 2 ? "xess" : "ngx",(long)number,p->history);
    e->fence_needed = 1;
    if (e->mode == 5) InterlockedExchange(&d->f5_nonrender,1);
    if (e->mode == 6) {
        e->f6_sync_needed = 1; e->f6_list_start = 1; e->f6_enc_synced = 0;
        e->f7_all = 1; e->f7_reason = 2; e->f7_open = 0; e->f7_mask = 0;
    }
    if (number <= 3 || number % 600 == 0)
        d3d12_log("[fx-temporal] frame=%ld input=%ux%u out=%ux%u mv=%ux%u reset=%d reversed=%d jitter=%.3f,%.3f scale=%.2f,%.2f pre=%.3f mask=%u fmt=%u/%u/%u/%u fence=%d\n",
          (long)number,a.input_content_width,a.input_content_height,p->out_w,p->out_h,
          p->motion->width,p->motion->height,(int)a.reset,(int)a.depth_reversed,a.jitter_offset_x,a.jitter_offset_y,
          a.motion_vector_scale_x,a.motion_vector_scale_y,a.pre_exposure,(UINT)(p->mask!=NULL),(UINT)p->color->tex_pf,(UINT)p->depth->tex_pf,
          (UINT)p->motion->tex_pf,(UINT)p->output->tex_pf,e->mode);
    return 1;
}

static void bcd_fx_encode(struct mad_exec *e, const struct mad_cmd *packet) {
    const struct bcd_fx_frame *p = packet->u.fx;
    if (p->depth) {
        bcd_fx_encode_payload(e,p);
        if (e->q->xess.motion) ideck_xess_drop(e->q);
    } else ideck_xess_encode(e,p);
}
