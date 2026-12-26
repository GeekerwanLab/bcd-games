/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef IDECK_SURROUND_H
#define IDECK_SURROUND_H

#include <stdint.h>
#include <string.h>

/* Windows 5.1 (back or side surrounds) and MPEG_5_1_A share this order. */
enum { DeckFL, DeckFR, DeckCenter, DeckLFE, DeckLS, DeckRS, DeckChannels };
enum DeckRoute { DeckStereo, DeckSpeakers, DeckHeadphones, DeckDiscrete };
typedef enum {
    DeckAudioIdle, DeckAudioStereo, DeckAudioSpatial, DeckAudioDiscrete, DeckAudioDownmix
} DeckAudioOutput;
/* One callback's result. Multiple clients share the output, so report the
 * widest input format, never the sum of their channels. */
typedef struct {
    DeckAudioOutput output;
    uint32_t inputChannels;
} DeckAudioStatus;
DeckAudioStatus ideck_audio_status(void);
DeckAudioOutput ideck_audio_output(void);
enum { DeckMask51 = 0x60f, DeckMaxInputs = 12 };
typedef struct {
    uint8_t first, second;
    float gain;
} DeckSend;

static inline void deck_channel_map(DeckSend sends[DeckMaxInputs], unsigned count, uint32_t mask)
{
    /* dwChannelMask enumerates samples from the least significant set bit. */
    static const uint32_t defaults[] = {
        0, 4, 3, 7, 0x33, 0x37, 0x3f, 0x70f, 0x63f,
        0xe3f, 0x563f, 0x5e3f, 0x2d63f
    };
    if (count > DeckMaxInputs) count = DeckMaxInputs;
    if (!mask || __builtin_popcount(mask) != count || (mask & ~0x3ffffu))
        mask = defaults[count];
    const float halfPower = 0.70710678f;
    const int twoPairs = (mask & 0x630) == 0x630;
    for (unsigned i = 0; i < count; ++i) {
        uint32_t speaker = mask & (0u - mask);
        mask &= mask - 1;
        DeckSend send = {DeckCenter, DeckChannels, 1.0f};
        switch (speaker) {
            case 0x1: send.first = DeckFL; break;
            case 0x2: send.first = DeckFR; break;
            case 0x4: break;
            case 0x8: send.first = DeckLFE; break;
            case 0x10: case 0x200:
                send.first = DeckLS; send.gain = twoPairs ? halfPower : 1; break;
            case 0x20: case 0x400:
                send.first = DeckRS; send.gain = twoPairs ? halfPower : 1; break;
            case 0x40: case 0x1000: send.first = DeckFL; send.gain = halfPower; break;
            case 0x80: case 0x4000: send.first = DeckFR; send.gain = halfPower; break;
            case 0x100: case 0x10000:
                send.first = DeckLS; send.second = DeckRS; send.gain = halfPower; break;
            case 0x8000: send.first = DeckLS; send.gain = halfPower; break;
            case 0x20000: send.first = DeckRS; send.gain = halfPower; break;
            default: send.gain = halfPower; break; /* top centre / top front centre */
        }
        sends[i] = send;
    }
}

static inline void deck_send(float *frame, DeckSend send, float value)
{
    const float sample = value * send.gain;
    frame[send.first] += sample;
    if (send.second < DeckChannels) frame[send.second] += sample;
}

/* A failed render must use the very same samples. Never read a ring twice. */
static inline void deck_fold_51(const float *bed, float *out, unsigned frames)
{
    for (unsigned i = 0; i < frames; ++i, bed += DeckChannels, out += 2) {
        float common = 0.70710678f * bed[DeckCenter] + 0.316f * bed[DeckLFE];
        out[0] += bed[DeckFL] + common + 0.70710678f * bed[DeckLS];
        out[1] += bed[DeckFR] + common + 0.70710678f * bed[DeckRS];
    }
}
#endif
