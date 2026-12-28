// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
/* Include the restored formatter. The fixture is single-threaded. */
#include <assert.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef int32_t LONG;
typedef int64_t LONG64;
static unsigned frequency;
static unsigned mad_tick_freq(void) { return frequency; }
#define InterlockedExchange64(ptr, v) __atomic_exchange_n((ptr), (v), __ATOMIC_RELAXED)
#define InterlockedExchange(ptr, v)   __atomic_exchange_n((ptr), (v), __ATOMIC_RELAXED)

static unsigned lines;
static char logged[3][768];
static void d3d12_log(const char *format, ...) {
    assert(lines < 3);
    va_list args;
    va_start(args, format);
    int n = vsnprintf(logged[lines], sizeof logged[lines], format, args);
    va_end(args);
    assert(n > 0 && (size_t)n < sizeof logged[lines]);
    lines++;
}
#include "replay_spikes.h"

static void check(unsigned hz) {
    frequency = hz;
    lines = 0;
    g_replay_split = 0;
    g_rs_n[RS_DRAW] = 100;
    g_rs_t[RS_DRAW] = hz / 100;
    g_rs_over[RS_DRAW] = 6;
    g_rs_max[RS_DRAW] = hz / 4000;
    g_rs_n[RS_STATE] = 60;
    g_rs_over[RS_STATE] = 2;
    g_rs_max[RS_STATE] = hz / 1000;
    for (int i = 0; i < RS_N; ++i)
        if (i < RS_DRAW || i > RS_STATE) g_rs_n[i] = 50;
    mad_rs_report(2);
    assert(lines == 0);
    g_replay_split = 1;
    mad_rs_report(2);
    assert(lines == 2);
    assert(strstr(logged[0], " draw 5.00 ms (50)"));
    assert(strstr(logged[1], " state max 1000 us 2 of 60 (3.3%) draw max 250 us 6 of 100 (6.0%)"));
    assert(strstr(logged[1], " | all commands over: 8 of 160 (5.00%)\n"));
    for (int i = 0; i < RS_N; ++i)
        assert(!g_rs_t[i] && !g_rs_n[i] && !g_rs_max[i] && !g_rs_over[i]);
    mad_rs_report(0);
    assert(lines == 3 && !strcmp(logged[2], "[perf] replay split per frame:\n"));
}

int main(void) {
    check(24000000);
    check(10000000);
    puts("D3D12 replay spikes: units, counts, opt-in and resets passed");
    return 0;
}
