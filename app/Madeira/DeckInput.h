// SPDX-License-Identifier: GPL-3.0-only
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// The host and the guest AppKit adapter are separate Mach-O images.
// Only send events to the view that owns this particular overlay.
NS_SWIFT_UI_ACTOR
@protocol DeckInputTarget <NSObject>
- (void)deckControllerActive:(BOOL)active NS_SWIFT_NAME(setControllerActive(_:));
- (void)touchKey:(unsigned short)code characters:(NSString *)characters pressed:(BOOL)down;
- (void)touchModifier:(unsigned)usage pressed:(BOOL)down;
- (void)touchButton:(unsigned)button pressed:(BOOL)down;
- (void)touchScrollBy:(CGPoint)delta NS_SWIFT_NAME(scroll(_:));
- (void)touchMoveBy:(CGPoint)delta NS_SWIFT_NAME(move(_:));
- (void)touchInsertText:(NSString *)text;
@end

NS_SWIFT_UI_ACTOR
@protocol DeckSessionBridge <NSObject>
@property(class, nonatomic, readonly) BOOL usesPlayerMenu;
@property(class, nonatomic, readonly) BOOL separatesTouchHover;
+ (void)runtimeIssue:(int32_t)kind code:(int32_t)code;
+ (CGSize)modeForPanel:(CGSize)panel pixelLimit:(NSInteger)limit NS_SWIFT_NAME(mode(panel:pixelLimit:));
+ (void)attachTo:(UIViewController *)parent input:(UIView<DeckInputTarget> *)view
    NS_SWIFT_NAME(attach(to:input:));
@end

NS_ASSUME_NONNULL_END
