#import <UIKit/UIKit.h>
#import "SGAutoMixModel.h"

NS_ASSUME_NONNULL_BEGIN

// Capsule pill button with dark translucent surface and optional iridescent silver-white glow rim (Mix / Video).
@interface SGMixActionButton : UIButton
@property (nonatomic, assign) BOOL glowActive;
- (instancetype)initWithTitle:(NSString *)title symbol:(NSString *)symbol;
- (void)setActionTitle:(NSString *)title symbol:(NSString *)symbol;
@end

// Horizontally scrollable action pill strip: [ + Add | Mix | Video | Edit | Sort ].
@interface SGMixActionBar : UIView
@property (nonatomic, weak, nullable) UIView *pageView;
@property (nonatomic, copy, nullable) NSString *playlistTitle;
@property (nonatomic, copy, nullable) void (^onTapAdd)(void);
@property (nonatomic, copy, nullable) void (^onTapSort)(void);
@property (nonatomic, copy, nullable) void (^onTapVideo)(void);
@property (nonatomic, copy, nullable) void (^onTapEdit)(void);
@property (nonatomic, copy, nullable) void (^onToggleMix)(BOOL active);

- (void)refreshStates;
@end

// Compact inline transition row rendered underneath a playlist track when Mix is active:
//   [ 125 BPM ] [ 5A ]   [ ✨ Auto › ]   • Beat & Key match
@interface SGMixInlineTrackAccessory : UIView
@property (nonatomic, copy, nullable) void (^onTapTransition)(void);
- (void)configureWithTrack:(SGMixTrack *)track
                 nextTrack:(nullable SGMixTrack *)nextTrack
                    recipe:(nullable SGMixRecipe *)recipe;
@end

// Shared helpers used by both Redesigned and Native playlist hooks.
FOUNDATION_EXPORT NSString * _Nullable SGMixResolvePlaylistTitleForView(UIView * _Nullable view);
FOUNDATION_EXPORT UIView * _Nullable SGMixResolvePlaylistPageForView(UIView * _Nullable view);

// Call from ElementCollectionViewCell `-preferredLayoutAttributesFittingAttributes:`.
FOUNDATION_EXPORT CGFloat SGMixInlineAdjustedCellHeight(UICollectionViewCell *cell,
                                                        CGFloat baseHeight,
                                                        NSString * _Nullable titleHint);

// Call from ElementCollectionViewCell `-layoutSubviews`.
FOUNDATION_EXPORT void SGMixInlineLayoutCell(UICollectionViewCell *cell,
                                             NSString * _Nullable titleHint);

NS_ASSUME_NONNULL_END
