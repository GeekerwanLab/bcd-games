/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef IDECK_HDR_LAYER_H
#define IDECK_HDR_LAYER_H

#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#include <math.h>
#include "DeckHDR10.h"

typedef struct {
    float current, potential;
    int p3;
} DeckDisplay;

/* UIKit access is confined to setup/negotiation on the main thread.
 * A CAMetalLayer can be a sublayer of the actual view (external screens). */
static inline UIScreen *deck_layer_screen(CAMetalLayer *layer)
{
    for (CALayer *node = layer; node; node = node.superlayer) {
        id delegate = node.delegate;
        if ([delegate isKindOfClass:UIView.class]) {
            UIScreen *screen = ((UIView *)delegate).window.windowScene.screen;
            if (screen) return screen;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class] &&
            scene.activationState == UISceneActivationStateForegroundActive)
            return ((UIWindowScene *)scene).screen;
    }
    return nil;
}

static inline DeckDisplay deck_display(CAMetalLayer *layer)
{
    UIScreen *screen = deck_layer_screen(layer);
    float potential = (float)screen.potentialEDRHeadroom;
    float current = (float)screen.currentEDRHeadroom;
    if (!isfinite(potential) || potential < 1) potential = 1;
    if (!isfinite(current) || current < 1) current = 1;
    DeckDisplay result = {fminf(current, potential), potential,
                          screen.traitCollection.displayGamut == UIDisplayGamutP3};
    return result;
}

static inline BOOL deck_hdr_pixel_format(MTLPixelFormat format)
{
    return format == MTLPixelFormatRGB10A2Unorm || format == MTLPixelFormatBGR10A2Unorm;
}

static inline BOOL deck_hdr_supported(CAMetalLayer *layer)
{
    /* Current headroom can be 1 before the first HDR drawable. */
    if (deck_display(layer).potential <= 1.0f) return NO;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceITUR_2100_PQ);
    if (!space) return NO;
    CGColorSpaceRelease(space);
    return YES;
}

static inline CAEDRMetadata *deck_hdr_metadata(const DeckHDR10 *metadata)
{
    uint8_t display[24], light[4];
    unsigned blocks = deck_hdr_sei(metadata, display, light);
    NSData *mdcv = (blocks & DeckMDCV) ? [NSData dataWithBytes:display length:sizeof(display)] : nil;
    NSData *clli = (blocks & DeckCLLI) ? [NSData dataWithBytes:light length:sizeof(light)] : nil;
    /* A normalized ST 2084 value of 1 represents 10,000 cd/m². */
    return [CAEDRMetadata HDR10MetadataWithDisplayInfo:mdcv contentInfo:clli opticalOutputScale:10000.0f];
}

/* Apply before nextDrawable. Keep the game's encoded RGB10 samples intact.
 * Core Animation performs the single display transform, even if available
 * headroom subsequently drops or the window moves to an SDR display. */
static inline BOOL deck_apply_hdr(CAMetalLayer *layer, BOOL pq, const DeckHDR10 *metadata)
{
    if (!layer || (pq && !deck_hdr_pixel_format(layer.pixelFormat))) return NO;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(pq ? kCGColorSpaceITUR_2100_PQ : kCGColorSpaceSRGB);
    if (!space) return NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.colorspace = space;
    layer.wantsExtendedDynamicRangeContent = pq;
    layer.EDRMetadata = pq ? deck_hdr_metadata(metadata) : nil;
    [CATransaction commit];
    CGColorSpaceRelease(space);
    return YES;
}
#endif
