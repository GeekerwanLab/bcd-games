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
__declspec(dllexport) HRESULT WINAPI MadeiraD3D12MetalFXV1(struct bcd_fx_request *r) {
    struct mad_device *d;
    struct mad_list *l;
    struct mad_cmd *packet;
    struct bcd_fx_frame p;
    struct WMTFXTemporalScalerProps *a;
    int ready;
    if (!r || r->size != sizeof *r) return E_INVALIDARG;
    d = (struct mad_device *)(uintptr_t)r->device;
    if (!d || d->vtbl != &g_device_vtbl) return bcd_fx_bad(r,"foreign device");
    if (r->op == BCD_FX_QUERY) {
        if (bcd_fx_session(d) != 1 || !MTLDevice_supportsFXTemporalScaler(d->mtl_device)) return E_NOTIMPL;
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
    if (!bcd_fx_view(p.depth,d,r->iw,r->ih,r->dx,r->dy)) return bcd_fx_bad(r,"depth");
    if (!bcd_fx_view(p.motion,d,(r->flags & 2)?r->iw:r->ow,(r->flags & 2)?r->ih:r->oh,r->mx,r->my))
        return bcd_fx_bad(r,"motion");
    if (!bcd_fx_view(p.output,d,r->ow,r->oh,r->ox,r->oy) ||
        !(p.output->desc.Flags & D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS) ||
        p.output==p.color || p.output==p.depth || p.output==p.motion || p.output==p.exposure)
        return bcd_fx_bad(r,"output");
    if (!bcd_fx_color_format(p.color->tex_pf) || !bcd_fx_color_format(p.output->tex_pf) ||
        (p.depth->tex_pf != WMTPixelFormatDepth32Float && p.depth->tex_pf != WMTPixelFormatDepth32Float_Stencil8 &&
         p.depth->tex_pf != WMTPixelFormatR32Float && p.depth->tex_pf != WMTPixelFormatDepth16Unorm) ||
        (p.motion->tex_pf != WMTPixelFormatRG16Float && p.motion->tex_pf != WMTPixelFormatRG32Float)) {
        static LONG said;
        if (InterlockedIncrement(&said)<=4) d3d12_log("[fx-reject] formats=%u/%u/%u/%u\n",
            (UINT)p.color->tex_pf,(UINT)p.depth->tex_pf,(UINT)p.motion->tex_pf,(UINT)p.output->tex_pf);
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
    ready=bcd_fx_plan_locked(&d->bcd_fx)==1 && bcd_fx_2d(p.color) && bcd_fx_2d(p.depth) && bcd_fx_2d(p.motion) &&
          bcd_fx_2d(p.output) && (!p.exposure || bcd_fx_2d(p.exposure)) &&
          (!p.mask || bcd_fx_2d(p.mask)) && bcd_fx_temporal_locked(d,&p);
    ReleaseSRWLockExclusive(&d->bcd_fx.lock);
    if (!ready) return bcd_fx_bad(r,"MetalFX unavailable");
    packet=mad_list_push(l,MC_BCD_FX);
    if (!packet) return E_OUTOFMEMORY;
    if (p.mask) p.props.mask=p.mask->bcd_fx_2d;
    packet->u.bcd_fx=p;
    mad_list_note_used(l,p.color); mad_list_note_used(l,p.depth);
    mad_list_note_used(l,p.motion); mad_list_note_used(l,p.output);
    mad_list_note_used(l,p.exposure);
    if (p.mask) mad_list_note_used(l,p.mask);
    return S_OK;
}
