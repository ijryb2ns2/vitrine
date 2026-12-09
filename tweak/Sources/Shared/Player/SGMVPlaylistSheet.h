#import <UIKit/UIKit.h>
#import "Shared/AutoMix/SGPlaylistTrackReader.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGMVPlaylistSheet : UIViewController

- (instancetype)initWithSnapshot:(SGPlaylistSnapshot *)snapshot;
+ (void)presentFromPageView:(nullable UIView *)pageView playlistTitle:(nullable NSString *)title;

@end

NS_ASSUME_NONNULL_END
