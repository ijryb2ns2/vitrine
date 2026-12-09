#import <Foundation/Foundation.h>
#import "SGAutoMixModel.h"
#import "SGAutoMixAnalyzer.h"

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const SGAutoMixProgressBarDidUpdateNotification;

@interface SGAutoMixDSP : NSObject

@property (nonatomic, assign, readonly) BOOL isPreviewPlaying;

// Live Mix Zone state for progress bar indicator (iPhone & iPad, Redesigned & Native UI)
@property (nonatomic, assign, readonly) BOOL mixWindowAvailable;
@property (nonatomic, assign, readonly) double mixStartFraction;
@property (nonatomic, assign, readonly) NSTimeInterval activeTransitionDuration;
@property (nonatomic, assign, readonly) NSTimeInterval remainingToMix;
@property (nonatomic, assign, readonly) NSInteger mixZonePhase; // 0 = upcoming, 1 = preparing, 2 = active mixing

+ (instancetype)sharedDSP;

// Starts live monitoring of Spotify playback state for automated transition DSP & dual-cover animations.
- (void)startLiveMonitoring;

// Starts dual-deck transition preview inside the Transition Editor.
- (void)startPreviewWithRecipe:(SGMixRecipe *)recipe
                      outTrack:(SGMixTrack *)outTrack
                       inTrack:(SGMixTrack *)inTrack
                        outPCM:(nullable SGMixPCMBuffer *)outPCM
                         inPCM:(nullable SGMixPCMBuffer *)inPCM
                      progress:(void (^)(double progress))progressBlock
                    completion:(nullable void (^)(void))completion;

- (void)stopPreview;

@end

NS_ASSUME_NONNULL_END
