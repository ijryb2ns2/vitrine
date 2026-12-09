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

// 3-Stage AutoMix Dual-Cover Transition Overlay (GPU-accelerated 60/120 FPS via CADisplayLink + CGAffineTransform):
//   0. Pre-stage (prepare): preloads outgoing & incoming artwork with zero first-frame hitch
//   1. Split: outgoing cover scales smoothly to left slot while incoming glides in from right
//   2. Side-by-side hold: both covers sit side-by-side over warm ambient glow with incoming rim accent
//   3. Direct completion: outgoing exits left while incoming expands directly to 100% centered cover
@interface SGDualCoverTransitionOverlay : UIView
@property (nonatomic, copy, nullable) void (^onVisibilityChanged)(BOOL visible);
@property (nonatomic, assign, readonly) BOOL isTransitioning;
- (void)attachToHostView:(UIView *)hostView coverFrame:(CGRect)coverFrame;
- (void)prepareWithOutgoingImage:(nullable UIImage *)outImg incomingImage:(nullable UIImage *)inImg;
- (void)startTransitionWithDuration:(NSTimeInterval)duration
                      outgoingImage:(nullable UIImage *)outImg
                      incomingImage:(nullable UIImage *)inImg;
- (void)advanceToIncomingPhaseWithImage:(nullable UIImage *)inImg;
- (void)updateWithProgress:(double)progress
             outgoingImage:(nullable UIImage *)outImg
             incomingImage:(nullable UIImage *)inImg
           isIncomingPhase:(BOOL)isIncomingPhase;
- (void)hideAnimated:(BOOL)animated;
@end

// Resolves a Spotify track metadata artwork URL (supports https:// and spotify:image:).
NSURL * _Nullable SGPlayerArtworkURLFromMetadata(NSDictionary * _Nullable metadata);

NS_ASSUME_NONNULL_END
