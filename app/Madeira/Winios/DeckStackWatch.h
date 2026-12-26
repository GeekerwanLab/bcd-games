// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#include "../BCDFrameRing.h"
#include "../BCDPauseGate.h"
#include "../WineProcessBridge.h"

// The compositor's 20 s timer survives a wedged guest. Sampling every thread
// on a healthy frame stream is expensive. Consult the existing session clock
// here so that Present never needs to call the watchdog or wake a timer.
static inline int ideck_needs_thread_dump(int background, int diagnostics, uint64_t now) {
    if (background || !wine_process_is_running() || bcd_pause_requested()) return 0;
    if (diagnostics) return 1;
    bcd_frame_summary frames;
    bcd_frame_stats_read(&frames);
    // Keep startup diagnostics before the first frame and for non-3D apps.
    if (!frames.last_ticks) return 1;
    // A concurrent Present can be newer than the timer's timestamp.
    return now > frames.last_ticks && bcd_frame_ticks_to_seconds(now - frames.last_ticks) >= 5.0;
}
