#import <UIKit/UIKit.h>
#import "SGAutoMixModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGPlaylistSnapshot : NSObject
@property (nonatomic, copy) NSString *playlistKey;
@property (nonatomic, copy) NSString *playlistTitle;
@property (nonatomic, copy) NSArray<SGMixTrack *> *tracks;
@end

@interface SGPlaylistTrackReader : NSObject

+ (NSString *)playlistKeyForTitle:(nullable NSString *)hintTitle;

// Extracts a single SGMixTrack (hydrated from SGMixStore if cached) from a visible playlist cell view.
+ (nullable SGMixTrack *)trackFromCellView:(nullable UIView *)cell;

// Extracts tracks and metadata from an active Spotify Playlist page view/VC, falling back to the live player queue.
+ (SGPlaylistSnapshot *)snapshotFromPageView:(nullable UIView *)pageView
                             playlistTitle:(nullable NSString *)hintTitle;

// Builds a fallback snapshot from the currently playing track + upcoming/previous player queue.
+ (SGPlaylistSnapshot *)snapshotFromCurrentPlayerQueue;

@end

NS_ASSUME_NONNULL_END
