/* SPDX-License-Identifier: GPL-3.0-only
 * Included by the iOS WASAPI driver. All endpoint changes hold g_dev_lock.
 * A route change replaces the output, never the clients or their clocks. */
#ifndef IDECK_AUDIO_ENDPOINT_H
#define IDECK_AUDIO_ENDPOINT_H

static enum DeckRoute deck_requested_route;
static _Atomic int deck_surround_enabled;
static _Atomic int deck_endpoint_ready;

/* Read only from the existing client-side diagnostics, never from the audio
 * callback. The two counters cover the lifetime of this endpoint. */
static void deck_log_output(void)
{
    DeckAudioStatus status = ideck_audio_status();
    const char *output = "idle";
    switch (status.output) {
        case DeckAudioSpatial: output = "spatial"; break;
        case DeckAudioDiscrete: output = "discrete"; break;
        case DeckAudioDownmix: output = "downmix"; break;
        case DeckAudioStereo: output = "stereo"; break;
        case DeckAudioIdle: break;
    }
    fprintf(stderr, "[iDeck-audio] input=%u output=%s spatial_frames=%llu fallback_frames=%llu last_error=%d\n",
            status.inputChannels, output,
            (unsigned long long)atomic_load_explicit(&deck_spatial_frames, memory_order_relaxed),
            (unsigned long long)atomic_load_explicit(&deck_fallback_frames, memory_order_relaxed),
            (int)atomic_load_explicit(&deck_render_error, memory_order_relaxed));
}

static void deck_dispose_locked(void)
{
    if (g_dev.au) {
        if (g_dev.running) AudioOutputUnitStop(g_dev.au);
        AudioUnitUninitialize(g_dev.au);
        AudioComponentInstanceDispose(g_dev.au);
        g_dev.au = NULL;
    }
    g_dev.running = 0;
    g_dev.failed = 0;
    atomic_store(&deck_spatial_frames, 0);
    atomic_store(&deck_fallback_frames, 0);
    atomic_store(&deck_render_error, 0);
    deck_spatial_close(&deck_mixer);
}

static int ios_dev_create_locked(const struct ios_stream *s)
{
    if (g_dev.au) return 0;
    if (g_dev.failed) return -1;
    enum DeckRoute route = deck_requested_route;
    int failed = ios_dev_open_locked(s, route == DeckDiscrete ? DeckChannels : 2);
    if (failed && route == DeckDiscrete) {
        route = DeckStereo;
        g_dev.failed = 0;
        failed = ios_dev_open_locked(s, 2);
    }
    if (!failed && (route == DeckHeadphones || route == DeckSpeakers)) {
        OSStatus status = deck_spatial_open(&deck_mixer, route, g_dev.rate);
        if (status) {
            fprintf(stderr, "[iDeck] Spatial Mixer unavailable (%d), using stereo\n", (int)status);
            route = DeckStereo;
        }
    }
    atomic_store(&deck_surround_enabled, !failed && route != DeckStereo);
    atomic_store(&deck_endpoint_ready, !failed);
    if (!failed) {
        const char *path = route == DeckHeadphones ? "headphones" : route == DeckSpeakers ? "speakers" :
                           route == DeckDiscrete ? "discrete" : "stereo";
        fprintf(stderr, "[iDeck-audio] endpoint=%s mix_channels=%u device_channels=%u\n",
                path, route == DeckStereo ? 2u : (unsigned)DeckChannels, g_dev.channels);
    }
    return failed;
}

static OSStatus deck_start_locked(void)
{
    atomic_store(&deck_output, (DeckAudioStatus){0});
    OSStatus status = AudioOutputUnitStart(g_dev.au);
    if (status && g_dev.channels == DeckChannels) {
        /* Some receivers accept the 5.1 ASBD but reject it at start. */
        struct ios_stream fmt = {0};
        fmt.sample_rate = g_dev.rate;
        deck_dispose_locked();
        atomic_store(&deck_surround_enabled, 0);
        fprintf(stderr, "[iDeck-audio] discrete start failed (%d), retrying stereo\n", (int)status);
        int failed = ios_dev_open_locked(&fmt, 2);
        atomic_store(&deck_endpoint_ready, !failed);
        if (!failed) status = AudioOutputUnitStart(g_dev.au);
    }
    /* A retry on a stereo unit may have disposed a running receiver. */
    g_dev.running = status == noErr;
    return status;
}

void ideck_audio_route(enum DeckRoute route, int reset)
{
    pthread_mutex_lock(&g_dev_lock);
    if (!reset && route == deck_requested_route && !g_dev.failed) {
        pthread_mutex_unlock(&g_dev_lock);
        return;
    }
    deck_requested_route = route;
    if (!g_dev.au && !g_dev.failed) {
        atomic_store(&deck_surround_enabled, route != DeckStereo);
    } else {
        struct ios_stream fmt = {0};
        fmt.sample_rate = g_dev.rate;
        int active = g_dev.running || g_bg_keepalive;
        for (unsigned i = 0; i < IOS_MAX_STREAMS && !active; ++i) {
            struct ios_stream *s = atomic_load_explicit(&g_mix[i], memory_order_acquire);
            if (s && s->started) active = 1;
        }
        int restart = active && !g_bg_halt && !atomic_load(&g_dev_suspended);
        deck_dispose_locked();
        if (!ios_dev_create_locked(&fmt) && restart) {
            OSStatus status = deck_start_locked();
            if (status) fprintf(stderr, "[iDeck] audio route restart: %d\n", (int)status);
        }
    }
    pthread_mutex_unlock(&g_dev_lock);
}

static UINT32 deck_mix_channels(EDataFlow flow)
{
    return flow == eRender && atomic_load(&deck_surround_enabled) ? DeckChannels : IOS_AUDIO_CHANNELS;
}

static HRESULT deck_speaker_property(EDataFlow flow, const void *key, void *value, size_t bytes)
{
    /* PKEY_AudioEndpoint_PhysicalSpeakers, including PID 3. A VT_UI4
     * PROPVARIANT has the same value offset in the 32- and 64-bit ABIs. */
    static const uint8_t speakers[20] = {
        0x03,0xd8,0xa5,0x1d, 0x92,0xd4, 0xdd,0x4e, 0x8c,0x23,0xe0,0xc0,0xff,0xee,0x7f,0x0e, 3,0,0,0
    };
    if (flow != eRender || !value || !key || memcmp(key, speakers, sizeof(speakers))) return E_FAIL;
    uint32_t mask = deck_mix_channels(flow) == DeckChannels ? DeckMask51 : 3;
    memset(value, 0, bytes);
    *(uint8_t *)value = 19; /* VT_UI4 */
    memcpy((uint8_t *)value + 8, &mask, sizeof(mask));
    return S_OK;
}
#endif
