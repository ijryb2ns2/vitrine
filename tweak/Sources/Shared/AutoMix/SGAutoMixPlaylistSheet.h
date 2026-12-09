#import <UIKit/UIKit.h>
#import "SGAutoMixModel.h"
#import "SGPlaylistTrackReader.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGAutoMixPlaylistSheet : UIViewController

@property (nonatomic, copy, nullable) void (^onSaveChanges)(NSArray<SGMixTrack *> *tracks);

- (instancetype)initWithSnapshot:(SGPlaylistSnapshot *)snapshot;
+ (void)presentFromPageView:(nullable UIView *)pageView playlistTitle:(nullable NSString *)title;
+ (void)presentFromPageView:(nullable UIView *)pageView playlistTitle:(nullable NSString *)title onDone:(nullable void (^)(void))onDone;

@end

NS_ASSUME_NONNULL_END
