/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef IDECK_SPATIAL_MIXER_H
#define IDECK_SPATIAL_MIXER_H

#include <AudioToolbox/AudioToolbox.h>
#include <stddef.h>
#include "DeckSurround.h"

/* One pull per RemoteIO slice. The stereo game/UI bus bypasses this unit.
 * All storage belongs to the endpoint, and is reused on the render thread. */
enum { DeckMaxSlice = 4096 };
typedef struct {
    AudioUnit unit;
    float bed[DeckMaxSlice * DeckChannels];
    float output[2][DeckMaxSlice];
    UInt32 frames, consumed;
    Float64 sampleTime;
} DeckSpatialMixer;

typedef struct {
    UInt32 count;
    AudioBuffer buffers[2];
} DeckStereoBuffers;

static OSStatus deck_pull_bed(void *context, AudioUnitRenderActionFlags *flags,
                              const AudioTimeStamp *timestamp, UInt32 bus,
                              UInt32 frames, AudioBufferList *data)
{
    (void)flags; (void)timestamp; (void)bus;
    DeckSpatialMixer *m = context;
    if (!data || data->mNumberBuffers != DeckChannels ||
        m->consumed > m->frames || frames > m->frames - m->consumed)
        return kAudio_ParamError;
    for (unsigned c = 0; c < DeckChannels; ++c) {
        AudioBuffer *b = &data->mBuffers[c];
        if (!b->mData || b->mDataByteSize < frames * sizeof(float))
            return kAudio_ParamError;
        float *plane = b->mData;
        const float *src = m->bed + m->consumed * DeckChannels + c;
        /* The Apple speaker renderer drops LFE, while some headphone
         * renderers include it. Keep one route-independent bass path. */
        if (c == DeckLFE) memset(plane, 0, frames * sizeof(float));
        else for (UInt32 i = 0; i < frames; ++i) plane[i] = src[i * DeckChannels];
        b->mDataByteSize = frames * sizeof(float);
    }
    m->consumed += frames;
    return noErr;
}

static inline OSStatus deck_set_layout(AudioUnit unit, AudioUnitScope scope, AudioChannelLayoutTag tag)
{
    AudioChannelLayout layout = {0};
    layout.mChannelLayoutTag = tag;
    return AudioUnitSetProperty(unit, kAudioUnitProperty_AudioChannelLayout, scope, 0,
                                &layout, (UInt32)offsetof(AudioChannelLayout, mChannelDescriptions));
}

static inline void deck_spatial_close(DeckSpatialMixer *m)
{
    if (m->unit) {
        AudioUnitUninitialize(m->unit);
        AudioComponentInstanceDispose(m->unit);
        m->unit = NULL;
    }
    m->sampleTime = 0;
}

/* Call only while RemoteIO is stopped. UseOutputType lets Apple choose the
 * speaker virtualization for this device or its headphone HRTF. */
static inline OSStatus deck_spatial_open(DeckSpatialMixer *m, enum DeckRoute route, double rate)
{
    deck_spatial_close(m);
    if (route != DeckHeadphones && route != DeckSpeakers) return noErr;
    AudioComponentDescription desc = {kAudioUnitType_Mixer, kAudioUnitSubType_SpatialMixer,
                                      kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &desc);
    if (!component) return kAudioUnitErr_Uninitialized;
    AudioUnit unit = NULL;
    OSStatus status = AudioComponentInstanceNew(component, &unit);
    if (status) return status;
    m->unit = unit;

    UInt32 inputs = 1, maxFrames = DeckMaxSlice;
    UInt32 output = route == DeckHeadphones ? kSpatialMixerOutputType_Headphones
                                            : kSpatialMixerOutputType_BuiltInSpeakers;
    UInt32 algorithm = kSpatializationAlgorithm_UseOutputType;
    UInt32 mode = kSpatialMixerSourceMode_AmbienceBed;
    AURenderCallbackStruct callback = {deck_pull_bed, m};
    AudioStreamBasicDescription fmt = {0};
    fmt.mSampleRate = rate;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved;
    fmt.mBitsPerChannel = 32;
    fmt.mBytesPerFrame = fmt.mBytesPerPacket = sizeof(float);
    fmt.mFramesPerPacket = 1;

#define DECK_SET(property, scope, object) do { \
    status = AudioUnitSetProperty(unit, kAudioUnitProperty_##property, kAudioUnitScope_##scope, \
                                  0, &(object), sizeof(object)); \
    if (status) goto fail; \
} while (0)
    DECK_SET(ElementCount, Input, inputs);
    DECK_SET(MaximumFramesPerSlice, Global, maxFrames);
    fmt.mChannelsPerFrame = 2;
    DECK_SET(StreamFormat, Output, fmt);
    status = deck_set_layout(unit, kAudioUnitScope_Output, kAudioChannelLayoutTag_Stereo);
    if (status) goto fail;
    fmt.mChannelsPerFrame = DeckChannels;
    DECK_SET(StreamFormat, Input, fmt);
    status = deck_set_layout(unit, kAudioUnitScope_Input, kAudioChannelLayoutTag_MPEG_5_1_A);
    if (status) goto fail;
    DECK_SET(SpatialMixerOutputType, Global, output);
    DECK_SET(SpatializationAlgorithm, Input, algorithm);
    DECK_SET(SpatialMixerSourceMode, Input, mode);
    DECK_SET(SetRenderCallback, Input, callback);
#undef DECK_SET
    if (__builtin_available(iOS 18, macOS 13, *)) {
        if (route == DeckHeadphones) {
            UInt32 preference = kSpatialMixerPersonalizedHRTFMode_Auto;
            /* Optional. The OS decides whether a personal profile is available. */
            AudioUnitSetProperty(unit, kAudioUnitProperty_SpatialMixerPersonalizedHRTFMode,
                                 kAudioUnitScope_Global, 0, &preference, sizeof(preference));
        }
    }
    status = AudioUnitInitialize(unit);
    if (!status) return noErr;
fail:
    deck_spatial_close(m);
    return status;
}

/* Called with 0 < frames <= DeckMaxSlice. No allocation, session calls,
 * locking or logging. AudioUnitRender pulls the pre-mixed 5.1 bed. */
static inline OSStatus deck_spatial_render(DeckSpatialMixer *m, float *out, UInt32 frames)
{
    if (!frames || frames > DeckMaxSlice) return kAudio_ParamError;
    if (!m->unit) {
        deck_fold_51(m->bed, out, frames);
        return kAudioUnitErr_Uninitialized;
    }
    DeckStereoBuffers stereo = {2, {{1, frames * (UInt32)sizeof(float), m->output[0]},
                                    {1, frames * (UInt32)sizeof(float), m->output[1]}}};
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    timestamp.mFlags = kAudioTimeStampSampleTimeValid;
    timestamp.mSampleTime = m->sampleTime;
    m->sampleTime += frames;
    m->frames = frames;
    m->consumed = 0;
    OSStatus status = AudioUnitRender(m->unit, &flags, &timestamp, 0, frames, (AudioBufferList *)&stereo);
    if (status || m->consumed != frames) {
        deck_fold_51(m->bed, out, frames);
        return status ? status : kAudio_ParamError;
    }
    int silent = (flags & kAudioUnitRenderAction_OutputIsSilence) != 0;
    for (UInt32 i = 0; i < frames; ++i) {
        float bass = 0.316f * m->bed[i * DeckChannels + DeckLFE];
        out[2 * i] += (silent ? 0 : m->output[0][i]) + bass;
        out[2 * i + 1] += (silent ? 0 : m->output[1][i]) + bass;
    }
    return noErr;
}
#endif
