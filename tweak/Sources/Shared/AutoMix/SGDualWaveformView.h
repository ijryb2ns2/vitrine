#import <UIKit/UIKit.h>
#import "SGAutoMixModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGMixOverviewBar : UIView
@property (nonatomic, strong, nullable) SGMixTrack *track;
@property (nonatomic, assign) NSTimeInterval windowStart;
@property (nonatomic, assign) NSTimeInterval windowDuration;
@property (nonatomic, copy, nullable) void (^onWindowMoved)(NSTimeInterval newStart);
@end

@interface SGDualWaveformView : UIView
@property (nonatomic, strong, nullable) SGMixTrack *outTrack;
@property (nonatomic, strong, nullable) SGMixTrack *inTrack;
@property (nonatomic, strong, nullable) SGMixRecipe *recipe;
@property (nonatomic, assign) SGMixParamKind selectedParam;
@property (nonatomic, assign) BOOL showNodesForSelectedParam;
@property (nonatomic, assign) double playheadProgress; // -1 when idle, 0..1 when playing
@property (nonatomic, copy, nullable) void (^onRecipeChanged)(SGMixRecipe *recipe);
@end

NS_ASSUME_NONNULL_END
