/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef IDECK_AUDIO_SESSION_H
#define IDECK_AUDIO_SESSION_H

#import <AVFAudio/AVFAudio.h>
#include <stdio.h>
#include <stdlib.h>
#include "DeckSurround.h"

extern void ideck_audio_route(enum DeckRoute route, int reset);

static inline BOOL deck_surround_allowed(void)
{
    const char *spatial = getenv("MADEIRA_AUDIO_SPATIAL");
    const char *downmix = getenv("MADEIRA_AUDIO_DOWNMIX");
    return !(spatial && !strcmp(spatial, "0")) && !(downmix && !strcmp(downmix, "0"));
}

/* Run on the session queue, never inside the audio render callback. The
 * physical channel count of a spatial speaker/headphone route can be two. */
static inline enum DeckRoute deck_audio_route(AVAudioSession *session)
{
    if (!deck_surround_allowed()) return DeckStereo;
    AVAudioSessionPortDescription *port = session.currentRoute.outputs.firstObject;
    if (!port) return DeckStereo;
    if (session.maximumOutputNumberOfChannels >= DeckChannels) {
        if (session.outputNumberOfChannels != DeckChannels &&
            session.preferredOutputNumberOfChannels != DeckChannels)
            [session setPreferredOutputNumberOfChannels:DeckChannels error:NULL];
        if (session.outputNumberOfChannels >= DeckChannels) return DeckDiscrete;
    }
    if ([port.portType isEqualToString:AVAudioSessionPortBuiltInSpeaker])
        return port.isSpatialAudioEnabled ? DeckSpeakers : DeckStereo;
    if ([port.portType isEqualToString:AVAudioSessionPortHeadphones] ||
        (port.isSpatialAudioEnabled && ([port.portType isEqualToString:AVAudioSessionPortBluetoothA2DP] ||
                                        [port.portType isEqualToString:AVAudioSessionPortBluetoothLE])))
        return DeckHeadphones;
    return DeckStereo;
}

static inline void deck_refresh_audio(AVAudioSession *session, BOOL reset)
{
    enum DeckRoute route = deck_audio_route(session);
    AVAudioSessionPortDescription *port = session.currentRoute.outputs.firstObject;
    fprintf(stderr, "[iDeck-audio] port=%s system_spatial=%d surround_allowed=%d hardware_channels=%ld\n",
            port.portType.UTF8String ?: "none", (int)port.isSpatialAudioEnabled,
            (int)deck_surround_allowed(), (long)session.outputNumberOfChannels);
    ideck_audio_route(route, reset);
}
#endif
