#import <UIKit/UIKit.h>
#import "SGAutoMixModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGAutoMixEditorViewController : UIViewController

@property (nonatomic, strong, readonly) SGMixTrack *outTrack;
@property (nonatomic, strong, readonly) SGMixTrack *inTrack;
@property (nonatomic, strong, readonly) SGMixRecipe *recipe;
@property (nonatomic, copy, nullable) void (^onSave)(SGMixRecipe *savedRecipe);

- (instancetype)initWithOutTrack:(SGMixTrack *)outTrack
                         inTrack:(SGMixTrack *)inTrack
                          recipe:(nullable SGMixRecipe *)recipe;

@end

NS_ASSUME_NONNULL_END
