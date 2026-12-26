#include "bcd_fx_abi.h"
#include "fx_wmt_v1.h"
struct bcd_fx_frame {
    struct mad_resource *color, *depth, *motion, *exposure, *output, *mask;
    struct bcd_wmt_props props;
    UINT out_w, out_h;
    UINT history, flags;
};
struct bcd_fx_cache {
    SRWLOCK lock;
    obj_handle_t scaler;
    struct bcd_wmt_info descriptor;
    UINT history, has_frame;
    LONG frame_count, spatial_count;
    int config_read, active, input_w, input_h, mid_w, mid_h, screen_w, screen_h;
};

