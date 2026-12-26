/* Private x64 <-> ARM64EC C ABI. All handles are in-process D3D12 COM objects.
 * Pointers are consumed synchronously, never stashed in an asynchronous IPC packet. */
#pragma once
#include <stdint.h>
enum { BCD_FX_QUERY = 1, BCD_FX_FRAME = 2, BCD_FX_TEST = 3 };
struct bcd_fx_request {
    uint32_t size, op, history, flags;
    uint64_t device, list, color, depth, motion, exposure, output;
    uint32_t iw, ih, ow, oh, sw, sh;
    float jitter_x, jitter_y, scale_x, scale_y, pre_exposure;
    uint32_t reset;
    uint32_t cx, cy, dx, dy, mx, my, ox, oy;
    uint64_t mask;
    uint32_t rx, ry;
};
typedef HRESULT (WINAPI *bcd_fx_call)(struct bcd_fx_request *);
#ifdef __cplusplus
static_assert(sizeof(bcd_fx_request)==168, "incompatible FX ABI");
#else
_Static_assert(sizeof(struct bcd_fx_request)==168, "incompatible FX ABI");
#endif

