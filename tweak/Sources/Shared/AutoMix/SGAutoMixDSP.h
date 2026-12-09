#import <Foundation/Foundation.h>
#import "SGAutoMixModel.h"
#import "SGAutoMixAnalyzer.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGAutoMixDSP : NSObject

@property (nonatomic, assign, readonly) BOOL isPreviewPlaying;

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
