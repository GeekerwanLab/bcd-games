/* BCD MetalFX: opt-in NGX SR API adapter. No NVIDIA code, models, or SDK
 * binaries. The ABI follows published NGX D3D12 headers (Microsoft x64 C++
 * overload order), also callable via C Set/Get exports. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include "bcd_fx_abi.h"
#define API __declspec(dllexport)
#ifdef BCD_FX_DIAGNOSTICS
static void fxmark(const char *text) {
    typedef int (__cdecl *output_fn)(const char *);
    output_fn fn=(output_fn)(uintptr_t)GetProcAddress(GetModuleHandleA("ntdll.dll"),"__wine_dbg_output");
    if (fn) fn(text);
}
#define MARK(msg) fxmark("[fx-ngx] " msg "\n")
BOOL WINAPI DllMain(HINSTANCE inst,DWORD reason,LPVOID data) {
    if (reason==DLL_PROCESS_ATTACH) MARK("attach");
    return TRUE;
}
#else
#define MARK(msg) ((void)0)
#endif
typedef uint32_t Result;
enum { YES=1, NO=0xbad00001u, BAD=0xbad00005u, FAILED_LOOKUP=0xbad00000u,
       NOT_READY=0xbad00007u, OOM=0xbad00000u, SR=1 };
typedef enum { U64_, F32_, F64_, U32_, I32_, PTR_ } Kind;
typedef union { uint64_t u64; float f; double d; uint32_t u; int32_t i; void *ptr; } Datum;
/* The request's 24 per-frame fields have a bounded key space. Resolve
 * each public string on write. Evaluate reads the corresponding typed
 * slot directly. Do not retain guest string addresses. Use the presence
 * mask so Reset can never expose stale resource references or scalars. */
enum frame_slot {
    slot_color, slot_depth, slot_motion, slot_output, slot_exposure, slot_reactive,
    slot_rx, slot_ry, slot_iw, slot_ih, slot_cx, slot_cy,
    slot_dx, slot_dy, slot_mx, slot_my, slot_ox, slot_oy,
    slot_jitter_x, slot_jitter_y, slot_pre, slot_reset, slot_scale_x, slot_scale_y,
    slot_count
};
_Static_assert(slot_count<=32, "frame presence mask full");
typedef struct Parameter { Kind kind; Datum v; } Parameter;
static inline enum frame_slot frame_index(const char *k) {
    /* The exact comparison is required even for a unique length. */
    switch (strlen(k)) {
    case 5:
        if (!memcmp(k,"Color",5)) return slot_color;
        if (!memcmp(k,"Depth",5)) return slot_depth;
        if (!memcmp(k,"Reset",5)) return slot_reset;
        break;
    case 6:
        if (!memcmp(k,"Output",6)) return slot_output;
        break;
    case 10:
        if (!memcmp(k,"MV.Scale.X",10)) return slot_scale_x;
        if (!memcmp(k,"MV.Scale.Y",10)) return slot_scale_y;
        break;
    case 13:
        if (!memcmp(k,"MotionVectors",13)) return slot_motion;
        break;
    case 15:
        if (!memcmp(k,"ExposureTexture",15)) return slot_exposure;
        if (!memcmp(k,"Jitter.Offset.X",15)) return slot_jitter_x;
        if (!memcmp(k,"Jitter.Offset.Y",15)) return slot_jitter_y;
        break;
    case 17:
        if (!memcmp(k,"DLSS.Pre.Exposure",17)) return slot_pre;
        break;
    case 26:
        if (!memcmp(k,"DLSS.Output.Subrect.Base.X",26)) return slot_ox;
        if (!memcmp(k,"DLSS.Output.Subrect.Base.Y",26)) return slot_oy;
        break;
    case 28:
        if (!memcmp(k,"DLSS.Input.MV.Subrect.Base.X",28)) return slot_mx;
        if (!memcmp(k,"DLSS.Input.MV.Subrect.Base.Y",28)) return slot_my;
        break;
    case 31:
        if (!memcmp(k,"DLSS.Input.Color.Subrect.Base.X",31)) return slot_cx;
        if (!memcmp(k,"DLSS.Input.Color.Subrect.Base.Y",31)) return slot_cy;
        if (!memcmp(k,"DLSS.Input.Depth.Subrect.Base.X",31)) return slot_dx;
        if (!memcmp(k,"DLSS.Input.Depth.Subrect.Base.Y",31)) return slot_dy;
        break;
    case 34:
        if (!memcmp(k,"DLSS.Input.Bias.Current.Color.Mask",34)) return slot_reactive;
        break;
    case 36:
        if (!memcmp(k,"DLSS.Render.Subrect.Dimensions.Width",36)) return slot_iw;
        break;
    case 37:
        if (!memcmp(k,"DLSS.Render.Subrect.Dimensions.Height",37)) return slot_ih;
        break;
    case 44:
        if (!memcmp(k,"DLSS.Input.Bias.Current.Color.Subrect.Base.X",44)) return slot_rx;
        if (!memcmp(k,"DLSS.Input.Bias.Current.Color.Subrect.Base.Y",44)) return slot_ry;
        break;
    }
    return slot_count;
}
typedef struct Pair {
    struct Pair *next;
    Parameter data;
    char key[];
} Pair;
#define BUCKETS 31
typedef struct Params {
    const void *const *vtable;
    uint32_t present, cold;
    Parameter slots[slot_count];
    Pair *b[BUCKETS];
} Params;
_Static_assert(sizeof(Params)<=1024, "parameter block grew");
static const void *const methods[17];
static inline unsigned bucket(const char *k) {
    unsigned h=0;
    while (*k) h=h*31u+(unsigned char)*k++;
    return h%BUCKETS;
}
static void put(Params *p, const char *key, Kind kind, Datum v) {
    if (!p || p->vtable!=methods || !key) return;
    enum frame_slot id=frame_index(key);
    if (id!=slot_count) {
        p->slots[id]=(Parameter){kind,v};
        p->present|=1u<<id;
        return;
    }
    Pair **head=&p->b[bucket(key)], *it=*head;
    while (it && strcmp(it->key,key)) it=it->next;
    if (!it) {
        size_t n=strlen(key)+1;
        if (n>1024) return;
        it=HeapAlloc(GetProcessHeap(),0,sizeof(Pair)+n);
        if (!it) return;
        it->next=*head; *head=it;
        memcpy(it->key,key,n);
    }
    p->cold=1;
    it->data=(Parameter){kind,v};
}
static void reset(Params *p) {
    if (!p || p->vtable!=methods) return;
    p->present=0;
    if (!p->cold) return;
    p->cold=0;
    for (unsigned i=0;i<BUCKETS;i++) {
        Pair *it=p->b[i];
        while (it) {
            Pair *next=it->next;
            HeapFree(GetProcessHeap(),0,it);
            it=next;
        }
        p->b[i]=NULL;
    }
}
static Result convert_value(const Parameter *it,Kind want,Datum *out) {
    if (it->kind==want) { *out=it->v; return YES; }
    if (it->kind==PTR_ && want==U64_) {out->u64=(uintptr_t)it->v.ptr;return YES;}
    if (it->kind==U64_ && want==PTR_) {out->ptr=(void *)(uintptr_t)it->v.u64;return YES;}
    if (want==PTR_ || it->kind==PTR_) return FAILED_LOOKUP;
    if (want==U32_ && it->kind==I32_) {out->u=(uint32_t)it->v.i;return YES;}
    if (want==I32_ && it->kind==U32_) {out->i=(int32_t)it->v.u;return YES;}
    double n=0;
    switch (it->kind) {
        case U32_:n=it->v.u;break;
        case I32_:n=it->v.i;break;
        case U64_:n=(double)it->v.u64;break;
        case F32_:n=it->v.f;break;
        case F64_:n=it->v.d;break;
        default:return FAILED_LOOKUP;
    }
    if (!isfinite(n)) return FAILED_LOOKUP;
    switch (want) {
        case U32_:if(n<0||n>UINT32_MAX)return BAD;out->u=(uint32_t)n;break;
        case I32_:if(n<INT32_MIN||n>INT32_MAX)return BAD;out->i=(int32_t)n;break;
        case U64_:if(n<0||n>=0x1p64)return BAD;out->u64=(uint64_t)n;break;
        case F32_:out->f=(float)n;break;
        case F64_:out->d=n;break;
        default:return FAILED_LOOKUP;
    }
    return YES;
}
static Result get(const Params *p,const char *k,Kind want,Datum *out) {
    if (!p || p->vtable!=methods || !k || !out) return BAD;
    enum frame_slot id=frame_index(k);
    if (id!=slot_count) return (p->present&(1u<<id))
        ? convert_value(&p->slots[id],want,out) : FAILED_LOOKUP;
    if (!p->cold) return FAILED_LOOKUP;
    const Pair *it=p->b[bucket(k)];
    while (it && strcmp(it->key,k)) it=it->next;
    return it ? convert_value(&it->data,want,out) : FAILED_LOOKUP;
}
#define DECL(C,T,ID,member) \
API void NVSDK_NGX_Parameter_Set##C(Params *p,const char *k,T v) { \
   put(p,k,ID,(Datum){ .member=v }); } \
API Result NVSDK_NGX_Parameter_Get##C(const Params *p,const char *k,T *v) { \
   if (!v) return BAD; Datum tmp; Result r=get(p,k,ID,&tmp);if (r==YES)*v=tmp.member;return r; }
DECL(ULL,uint64_t,U64_,u64)
DECL(F,float,F32_,f)
DECL(D,double,F64_,d)
DECL(UI,uint32_t,U32_,u)
DECL(I,int32_t,I32_,i)
DECL(D3d11Resource,void *,PTR_,ptr)
DECL(D3d12Resource,void *,PTR_,ptr)
DECL(VoidPointer,void *,PTR_,ptr)
#undef DECL
#define SET(T) (const void *)NVSDK_NGX_Parameter_Set##T
#define GET(T) (const void *)NVSDK_NGX_Parameter_Get##T
static const void *const methods[17]={
    SET(VoidPointer),SET(D3d12Resource),SET(D3d11Resource),SET(I),SET(UI),SET(D),SET(F),SET(ULL),
    GET(VoidPointer),GET(D3d12Resource),GET(D3d11Resource),GET(I),GET(UI),GET(D),GET(F),GET(ULL),
    (const void *)reset
};
#define setu NVSDK_NGX_Parameter_SetUI
#define setf NVSDK_NGX_Parameter_SetF
#define setp NVSDK_NGX_Parameter_SetVoidPointer
static unsigned u(const Params *p,const char *k,unsigned alt) {
    uint32_t v;
    return NVSDK_NGX_Parameter_GetUI(p,k,&v)==YES?v:alt;
}
static inline uint32_t frame_u(const Params *p,enum frame_slot id,uint32_t alt) {
    if (!(p->present&(1u<<id))) return alt;
    const Parameter *a=&p->slots[id];
    if (a->kind==U32_) return a->v.u;
    Datum x;
    return convert_value(a,U32_,&x)==YES?x.u:alt;
}
static inline float frame_f(const Params *p,enum frame_slot id,float alt) {
    if (!(p->present&(1u<<id))) return alt;
    const Parameter *a=&p->slots[id];
    if (a->kind==F32_) return a->v.f;
    Datum x;
    return convert_value(a,F32_,&x)==YES?x.f:alt;
}
static inline uint64_t frame_ptr(const Params *p,enum frame_slot id) {
    if (!(p->present&(1u<<id))) return 0;
    const Parameter *a=&p->slots[id];
    if (a->kind==PTR_) return (uintptr_t)a->v.ptr;
    return a->kind==U64_ ? a->v.u64 : 0;
}
typedef struct bcd_fx_request Request;
typedef struct Session { bcd_fx_call call; Request plan; } Session;
static SRWLOCK session_lock=SRWLOCK_INIT;
static Session state;
static volatile LONG next_id;
static Session current(void) {
    AcquireSRWLockShared(&session_lock);
    Session s=state;
    ReleaseSRWLockShared(&session_lock);
    return s;
}
static Result initialize(void *device) {
    MARK("init");
    if (!device) return BAD;
    const char *libs[]={"d3d12.dll","madeira_d3d12.dll"};
    for (size_t i=0;i<2;i++) {
        HMODULE mod=GetModuleHandleA(libs[i]);
        if (!mod) continue;
        Session s={0};
        s.call=(bcd_fx_call)(uintptr_t)GetProcAddress(mod,"MadeiraD3D12MetalFXV1");
        if (!s.call) continue;
        s.plan.size=sizeof(Request);s.plan.op=BCD_FX_QUERY;s.plan.device=(uintptr_t)device;
        if (s.call(&s.plan)!=S_OK) continue;
        AcquireSRWLockExclusive(&session_lock);
        state=s;
        MARK("init-ok");
        ReleaseSRWLockExclusive(&session_lock);
        return YES;
    }
    return NO;
}
API Result NVSDK_NGX_D3D12_Init(uint64_t id,const WCHAR *path,void *device,...) {
    return initialize(device);
}
API Result NVSDK_NGX_D3D12_Init_Ext(uint64_t id,const WCHAR *path,void *device,...) {
    return initialize(device);
}
API Result NVSDK_NGX_D3D12_Init_ProjectID(const char *id,unsigned engine,const char *version,const WCHAR *path,void *device,...) {
    return initialize(device);
}
API Result NVSDK_NGX_D3D12_Init_with_ProjectID(const char *id,unsigned engine,const char *version,const WCHAR *path,void *device,...) {
    return initialize(device);
}
API Result NVSDK_NGX_D3D12_Shutdown1(void *device) {
    AcquireSRWLockExclusive(&session_lock);
    if (!device || (uintptr_t)device==state.plan.device) memset(&state,0,sizeof state);
    ReleaseSRWLockExclusive(&session_lock);
    return YES;
}
API Result NVSDK_NGX_D3D12_Shutdown(void) { return NVSDK_NGX_D3D12_Shutdown1(NULL); }
static unsigned adapt(unsigned requested,unsigned src,unsigned dst) {
    if (requested==dst) return src;
    unsigned n=(requested*src+dst/2)/dst;
    n=(n+1)&~1u;
    if (n < (requested+1)/2) n=(requested+1)/2;
    return n>requested?requested:n;
}
static Result optimal(Params *p) {
    MARK("optimal");
    Session s=current();
    if (!s.call) return NOT_READY;
    unsigned w=u(p,"Width",0),h=u(p,"Height",0);
    if (!w || !h || w>8192 || h>8192) return BAD;
    unsigned rw=adapt(w,s.plan.iw,s.plan.ow),rh=adapt(h,s.plan.ih,s.plan.oh);
    setu(p,"OutWidth",rw); setu(p,"OutHeight",rh);
    setf(p,"Scale",(float)rw/w);setf(p,"SuperSampling.ScaleFactor",(float)rw/w);
    setf(p,"Sharpness",0.f);
    /* A user-specified render target stays fixed; engines that elect to
       change size at Evaluate are checked separately, never overwritten. */
    setu(p,"DLSS.Get.Dynamic.Max.Render.Width",rw);
    setu(p,"DLSS.Get.Dynamic.Max.Render.Height",rh);
    setu(p,"DLSS.Get.Dynamic.Min.Render.Width",rw);
    setu(p,"DLSS.Get.Dynamic.Min.Render.Height",rh);
    static const char *const presets[]={"DLAA","Quality","Balanced","Performance","UltraPerformance","UltraQuality"};
    for (unsigned i=0;i<6;i++) {
        char key[96];
        snprintf(key,sizeof key,"DLSS.Hint.Render.Preset.%s",presets[i]);
        setu(p,key,0);
    }
    return YES;
}
static Result stats(Params *p) {
    if (!p) return BAD;
    NVSDK_NGX_Parameter_SetULL(p,"SizeInBytes",0);
    return YES;
}
API Result NVSDK_NGX_D3D12_AllocateParameters(Params **out) {
    if (!out) return BAD;
    Params *p=HeapAlloc(GetProcessHeap(),HEAP_ZERO_MEMORY,sizeof(Params));
    *out=p;
    if (!p) return OOM;
    p->vtable=methods;
    return YES;
}
API Result NVSDK_NGX_D3D12_DestroyParameters(Params *p) {
    if (!p || p->vtable!=methods) return BAD;
    reset(p); HeapFree(GetProcessHeap(),0,p);
    return YES;
}
API Result NVSDK_NGX_D3D12_GetCapabilityParameters(Params **out) {
    MARK("get-caps");
    if (!current().call) return NOT_READY;
    Result res=NVSDK_NGX_D3D12_AllocateParameters(out);
    if (res!=YES) return res;
    Params *p=*out;
    setu(p,"SuperSampling.Available",1);setu(p,"#\x01",1);
    setu(p,"SuperSampling.FeatureInitResult",YES);
    setu(p,"SuperSampling.MinDriverVersionMajor",0);setu(p,"SuperSampling.MinDriverVersionMinor",0);
    setu(p,"SuperSampling.NeedsUpdatedDriver",0);
    setu(p,"Snippet.OptLevel",0);setu(p,"Snippet.IsDevBranch",0);
    setu(p,"CreationNodeMask",1);setu(p,"VisibilityNodeMask",1);
    setu(p,"DLSS.Enable.Output.Subrects",1);setu(p,"RTXValue",0);
    setu(p,"PerfQualityValue",2);setf(p,"Sharpness",0.f);
    setf(p,"MV.Scale.X",1.f);setf(p,"MV.Scale.Y",1.f);
    setf(p,"MV.Offset.X",0.f);setf(p,"MV.Offset.Y",0.f);
    setf(p,"DLSS.Exposure.Scale",1.f);
    setp(p,"DLSSOptimalSettingsCallback",(void *)optimal);
    setp(p,"DLSSGetStatsCallback",(void *)stats);
    return YES;
}
API Result NVSDK_NGX_D3D12_GetParameters(Params **out) {
    return NVSDK_NGX_D3D12_GetCapabilityParameters(out);
}
API Result NVSDK_NGX_D3D12_GetScratchBufferSize(unsigned feature,const Params *p,size_t *required) {
    if (!required) return BAD;
    *required=0; return feature==SR?YES:NO;
}
typedef struct Feature {
    unsigned id, flags, iw, ih, ow, oh;
    uint64_t device;
    bcd_fx_call call;
} Feature;
API Result NVSDK_NGX_D3D12_CreateFeature(void *list,unsigned feature,const Params *p,Feature **out) {
    MARK("create");
    if (!out) return BAD;
    *out=NULL;
    if (feature!=SR) return NO;
    if (!list || !p || p->vtable!=methods) return BAD;
    Session s=current();
    if (!s.call) return NOT_READY;
    unsigned iw=u(p,"Width",0), ih=u(p,"Height",0), ow=u(p,"OutWidth",0), oh=u(p,"OutHeight",0);
    if (!iw || !ih || iw>ow || ih>oh || ow>8192 || oh>8192 || iw*2<ow || ih*2<oh) return BAD;
    Feature *a=HeapAlloc(GetProcessHeap(),HEAP_ZERO_MEMORY,sizeof(Feature));
    if (!a) return OOM;
    a->id=(uint32_t)InterlockedIncrement(&next_id);
    a->flags=u(p,"DLSS.Feature.Create.Flags",2);
    a->device=s.plan.device;a->call=s.call;
    a->iw=iw;a->ih=ih;a->ow=ow;a->oh=oh;
    *out=a;
    return YES;
}
API Result NVSDK_NGX_D3D12_EvaluateFeature(void *list,const Feature *a,const Params *p,void *progress) {
    if (!list || !a || !p || p->vtable!=methods) return BAD;
    Request r={0};
    r.size=sizeof r;r.op=BCD_FX_FRAME;r.flags=a->flags;r.history=a->id;
    r.device=a->device;r.list=(uintptr_t)list;
    r.color=frame_ptr(p,slot_color);r.depth=frame_ptr(p,slot_depth);r.motion=frame_ptr(p,slot_motion);
    r.output=frame_ptr(p,slot_output);r.exposure=frame_ptr(p,slot_exposure);
    r.mask=frame_ptr(p,slot_reactive);
    r.rx=frame_u(p,slot_rx,0);
    r.ry=frame_u(p,slot_ry,0);
    r.iw=frame_u(p,slot_iw,0);
    r.ih=frame_u(p,slot_ih,0);
    if (!r.iw) r.iw=a->iw;
    if (!r.ih) r.ih=a->ih;
    r.ow=a->ow;r.oh=a->oh;
    r.cx=frame_u(p,slot_cx,0);r.cy=frame_u(p,slot_cy,0);
    r.dx=frame_u(p,slot_dx,0);r.dy=frame_u(p,slot_dy,0);
    r.mx=frame_u(p,slot_mx,0);r.my=frame_u(p,slot_my,0);
    r.ox=frame_u(p,slot_ox,0);r.oy=frame_u(p,slot_oy,0);
    r.jitter_x=frame_f(p,slot_jitter_x,0.f);r.jitter_y=frame_f(p,slot_jitter_y,0.f);
    r.pre_exposure=frame_f(p,slot_pre,1.f);r.reset=frame_u(p,slot_reset,0);
    r.scale_x=frame_f(p,slot_scale_x,1.f);r.scale_y=frame_f(p,slot_scale_y,1.f);
    if (!r.pre_exposure) r.pre_exposure=1.f;
    if (!r.scale_x) r.scale_x=1.f;
    if (!r.scale_y) r.scale_y=1.f;
    HRESULT hr=a->call(&r);
    if (hr==E_OUTOFMEMORY) return OOM;
    return (hr==S_OK)?YES:BAD;
}
API Result NVSDK_NGX_D3D12_ReleaseFeature(Feature *a) {
    if (!a) return BAD;
    HeapFree(GetProcessHeap(),0,a);
    return YES;
}
typedef struct {unsigned version,feature;} Discovery;
typedef struct {unsigned result,min_arch;char min_os[255];} Requirement;
API Result NVSDK_NGX_D3D12_GetFeatureRequirements(void *adapter,const Discovery *desc,Requirement *req) {
    MARK("requirements");
    if (!desc || !req) return BAD;
    memset(req,0,sizeof *req);
    if (desc->feature!=SR) {req->result=1;return NO;}
    return YES;
}
API Result NVSDK_NGX_UpdateFeature(const void *app,unsigned feature) { return NO; }
