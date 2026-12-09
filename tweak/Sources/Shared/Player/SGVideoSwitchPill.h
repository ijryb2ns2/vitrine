#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Sleek liquid-glass "[ ▶ Switch to video ]" / "[ ♫ Switch to audio ]" pill shared across Redesigned & Native UIs (iPhone & iPad).
// Tap toggles synchronized MV playback; long-press opens video candidate picker / sync offset / fullscreen player.
@interface SGVideoSwitchPill : UIControl
@property (nonatomic, assign) BOOL padSized;
- (void)refreshStateAnimated:(BOOL)animated;
@end

// Compact frosted-glass fullscreen/PiP button shown opposite SGVideoSwitchPill while MV mode is active.
@interface SGVideoExpandButton : UIControl
@property (nonatomic, assign) BOOL padSized;
- (void)refreshStateAnimated:(BOOL)animated;
@end

// 3-Stage AutoMix Dual-Cover Transition Overlay (IMG_0098 -> IMG_0099 -> IMG_0100):
//   1. Outgoing cover shrinks & shifts left while incoming peeks from right
//   2. Both covers sit side-by-side at reduced size over ambient background
//   3. Outgoing slides/fades out left while incoming expands cleanly to 100%
@interface SGDualCoverTransitionOverlay : UIView
@property (nonatomic, copy, nullable) void (^onVisibilityChanged)(BOOL visible);
- (void)attachToHostView:(UIView *)hostView coverFrame:(CGRect)coverFrame;
- (void)updateWithProgress:(double)progress
             outgoingImage:(nullable UIImage *)outImg
             incomingImage:(nullable UIImage *)inImg
           isIncomingPhase:(BOOL)isIncomingPhase;
- (void)hideAnimated:(BOOL)animated;
@end

// Resolves a Spotify track metadata artwork URL (supports https:// and spotify:image:).
NSURL * _Nullable SGPlayerArtworkURLFromMetadata(NSDictionary * _Nullable metadata);

NS_ASSUME_NONNULL_END
