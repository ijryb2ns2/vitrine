// Native UI Playlist Mix Studio (silver-white glow rim Mix pill, Edit sheet, YouTube Video pill)
// inside HeaderActionsRow + inline BPM/Camelot/Transition pills between playlist rows (iPhone & iPad).
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Shared/AutoMix/SGAutoMixAnalyzer.h"
#import "Shared/AutoMix/SGAutoMixModel.h"
#import "Shared/AutoMix/SGAutoMixPlaylistSheet.h"
#import "Shared/AutoMix/SGMixInlineComponents.h"
#import "Shared/AutoMix/SGPlaylistTrackReader.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/SGMVPlaylistSheet.h"
#import "Playlist.h"
#import <objc/message.h>
#import <objc/runtime.h>

static char kNativeMixBtnKey, kNativeVideoBtnKey, kNativeEditBtnKey, kTargetKey;

static UIViewController *nativePlaylistHeaderOf(UIView *view) {
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        NSString *cls = NSStringFromClass(r.class);
        if ([cls containsString:@"FreeTierPlaylist"] || [cls hasSuffix:@"CollectionArtistHeaderViewController"]) {
            return (UIViewController *)r;
        }
    }
    return nil;
}

static UIView *nativePlaylistPageOf(UIView *view) {
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        NSString *cls = NSStringFromClass(r.class);
        if ([cls containsString:@"FTPViewController"] || [cls hasSuffix:@"CollectionArtistViewController"]) {
            return ((UIViewController *)r).viewIfLoaded;
        }
    }
    return nativePlaylistHeaderOf(view).viewIfLoaded;
}

static NSString *nativePlaylistTitleOf(UIViewController *headerVC) {
    SEL ctrlSel = NSSelectorFromString(@"headerController");
    SEL vmSel = NSSelectorFromString(@"defaultHeaderViewModel");
    SEL nameSel = NSSelectorFromString(@"playlistName");
    if ([headerVC respondsToSelector:ctrlSel]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(headerVC, ctrlSel);
        if ([ctrl respondsToSelector:vmSel]) {
            id vm = ((id (*)(id, SEL))objc_msgSend)(ctrl, vmSel);
            if ([vm respondsToSelector:nameSel]) {
                id val = ((id (*)(id, SEL))objc_msgSend)(vm, nameSel);
                if ([val isKindOfClass:NSString.class] && [(NSString *)val length]) return val;
            }
        }
    }
    __block NSString *fallback = nil;
    SGForEachView(headerVC.viewIfLoaded, ^(UIView *v) {
        if (fallback || ![v isKindOfClass:UILabel.class]) return;
        UILabel *lbl = (UILabel *)v;
        if (lbl.font.pointSize >= 18 && lbl.text.length > 0) fallback = lbl.text;
    });
    return fallback ?: @"Playlist";
}

@interface SGNativePlaylistButtonTarget : NSObject
@property (nonatomic, weak) UIView *page;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, weak) SGMixActionButton *mixButton;
@property (nonatomic, weak) SGMixActionButton *videoButton;
- (void)didTapMix;
- (void)didTapVideo;
- (void)didLongPressVideo:(UILongPressGestureRecognizer *)lp;
- (void)didTapEdit;
@end

@implementation SGNativePlaylistButtonTarget {
    id _observer;
    id _videoObserver;
}

- (instancetype)init {
    if (self = [super init]) {
        __weak typeof(self) weakSelf = self;
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        _observer = [nc addObserverForName:SGMixPlaylistStateDidChangeNotification
                                    object:nil
                                     queue:[NSOperationQueue mainQueue]
                                usingBlock:^(NSNotification *n) {
            SGNativePlaylistButtonTarget *s = weakSelf;
            if (!s || !s.mixButton) return;
            NSString *key = [SGPlaylistTrackReader playlistKeyForTitle:s.title];
            s.mixButton.glowActive = [[SGMixStore sharedStore] isPlaylistMixEnabled:key];
        }];
        _videoObserver = [nc addObserverForName:SGMVPlaylistVideoFilterDidChangeNotification
                                         object:nil
                                          queue:[NSOperationQueue mainQueue]
                                     usingBlock:^(NSNotification *n) {
            SGNativePlaylistButtonTarget *s = weakSelf;
            if (!s || !s.videoButton) return;
            NSString *key = [SGPlaylistTrackReader playlistKeyForTitle:s.title];
            s.videoButton.glowActive = [[SGMVManager sharedManager] isPlaylistVideoFilterEnabled:key];
        }];
    }
    return self;
}

- (void)dealloc {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_observer) [nc removeObserver:_observer];
    if (_videoObserver) [nc removeObserver:_videoObserver];
}

- (void)didTapMix {
    SGPlayFeedback(SGFeedbackGrab);
    NSString *key = [SGPlaylistTrackReader playlistKeyForTitle:self.title];
    BOOL next = ![[SGMixStore sharedStore] isPlaylistMixEnabled:key];
    [[SGMixStore sharedStore] setPlaylistMixEnabled:next forPlaylist:key];
    self.mixButton.glowActive = next;
    if (next) {
        SGPlaylistSnapshot *snap = [SGPlaylistTrackReader snapshotFromPageView:self.page playlistTitle:self.title];
        [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTracks:snap.tracks progress:nil completion:^{
            [[NSNotificationCenter defaultCenter] postNotificationName:SGMixPlaylistStateDidChangeNotification object:nil];
        }];
    }
}

- (void)didTapVideo {
    SGPlayFeedback(SGFeedbackToggle);
    NSString *key = [SGPlaylistTrackReader playlistKeyForTitle:self.title];
    BOOL active = [[SGMVManager sharedManager] togglePlaylistVideoFilter:key];
    self.videoButton.glowActive = active;
    if (active) {
        SGPlaylistSnapshot *snap = [SGPlaylistTrackReader snapshotFromPageView:self.page playlistTitle:self.title];
        for (SGMixTrack *t in snap.tracks) {
            [[SGMVManager sharedManager] checkMVAvailabilityForTrack:t.title artist:t.artist completion:nil];
        }
    }
}

- (void)didLongPressVideo:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    SGPlayFeedback(SGFeedbackGrab);
    [SGMVPlaylistSheet presentFromPageView:self.page playlistTitle:self.title];
}

- (void)didTapEdit {
    SGPlayFeedback(SGFeedbackToggle);
    [SGAutoMixPlaylistSheet presentFromPageView:self.page playlistTitle:self.title];
}

@end

static SGMixActionButton *makeCompactNativePill(NSString *title, NSString *symbol, BOOL pad, BOOL narrowPhone) {
    SGMixActionButton *b = [[SGMixActionButton alloc] initWithTitle:title symbol:symbol];
    UIButtonConfiguration *cfg = b.configuration;
    if (cfg) {
        CGFloat hPad = pad ? 12.0 : (narrowPhone ? 8.0 : 10.0);
        CGFloat fontPt = pad ? 13.0 : (narrowPhone ? 11.5 : 12.0);
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(0, hPad, 0, hPad + 1.0);
        cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
            NSMutableDictionary *d = [attrs mutableCopy];
            d[NSFontAttributeName] = [UIFont systemFontOfSize:fontPt weight:UIFontWeightSemibold];
            return d;
        };
        b.configuration = cfg;
    }
    return b;
}

static void installNativePlaylistStudioPills(UIStackView *row, UIViewController *headerVC) {
    UIView *page = nativePlaylistPageOf(row);
    NSString *title = nativePlaylistTitleOf(headerVC);
    NSString *plKey = [SGPlaylistTrackReader playlistKeyForTitle:title];
    BOOL mixActive = [[SGMixStore sharedStore] isPlaylistMixEnabled:plKey];

    SGNativePlaylistButtonTarget *target = objc_getAssociatedObject(row, &kTargetKey);
    if (!target) {
        target = [SGNativePlaylistButtonTarget new];
        objc_setAssociatedObject(row, &kTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    target.page = page;
    target.title = title;

    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
    CGFloat w = row.superview ? row.superview.bounds.size.width : row.bounds.size.width;
    BOOL narrowPhone = !isPad && (w > 0 ? w <= 375.0 : UIScreen.mainScreen.bounds.size.width <= 380.0);
    CGFloat targetSpacing = isPad ? 8.0 : (narrowPhone ? 5.0 : 6.0);
    if (row.spacing > targetSpacing) row.spacing = targetSpacing;

    BOOL showVideo = [[SGMVManager sharedManager] isMVFeatureEnabled] && !SGHidden(SGHidePlaylistVideo);
    if (showVideo) {
        for (UIView *sub in row.arrangedSubviews) {
            if ([sub.accessibilityIdentifier hasPrefix:@"Vitrine."]) continue;
            if (SGFindIdentifier(sub, @"Components.UI.WatchFeedEntityExplorerButton", NULL)) {
                sub.hidden = YES;
            }
        }
    }

    SGMixActionButton *mixBtn = objc_getAssociatedObject(row, &kNativeMixBtnKey);
    if (!mixBtn) {
        mixBtn = makeCompactNativePill(@"Mix", @"waveform.path.ecg", isPad, narrowPhone);
        mixBtn.accessibilityIdentifier = @"Vitrine.MixButton";
        [mixBtn addTarget:target action:@selector(didTapMix) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(row, &kNativeMixBtnKey, mixBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    target.mixButton = mixBtn;
    mixBtn.glowActive = mixActive;
    if (mixBtn.superview != row) [row insertArrangedSubview:mixBtn atIndex:0];

    SGMixActionButton *videoBtn = objc_getAssociatedObject(row, &kNativeVideoBtnKey);
    NSUInteger nextIdx = 1;
    if (showVideo) {
        if (!videoBtn) {
            videoBtn = makeCompactNativePill(@"Video", @"play.tv", isPad, narrowPhone);
            videoBtn.accessibilityIdentifier = @"Vitrine.VideoButton";
            [videoBtn addTarget:target action:@selector(didTapVideo) forControlEvents:UIControlEventTouchUpInside];
            UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:target action:@selector(didLongPressVideo:)];
            lp.minimumPressDuration = 0.45;
            [videoBtn addGestureRecognizer:lp];
            objc_setAssociatedObject(row, &kNativeVideoBtnKey, videoBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        target.videoButton = videoBtn;
        videoBtn.glowActive = [[SGMVManager sharedManager] isPlaylistVideoFilterEnabled:plKey];
        if (videoBtn.superview != row) {
            [row insertArrangedSubview:videoBtn atIndex:MIN(nextIdx, row.arrangedSubviews.count)];
        }
        videoBtn.hidden = NO;
        nextIdx++;
    } else if (videoBtn) {
        videoBtn.hidden = YES;
    }

    SGMixActionButton *editBtn = objc_getAssociatedObject(row, &kNativeEditBtnKey);
    if (!editBtn) {
        editBtn = makeCompactNativePill(@"Edit", @"pencil", isPad, narrowPhone);
        editBtn.accessibilityIdentifier = @"Vitrine.EditButton";
        [editBtn addTarget:target action:@selector(didTapEdit) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(row, &kNativeEditBtnKey, editBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (editBtn.superview != row) {
        [row insertArrangedSubview:editBtn atIndex:MIN(nextIdx, row.arrangedSubviews.count)];
    }
}

%hook UIStackView
- (void)layoutSubviews {
    %orig;
    if (![self.accessibilityIdentifier isEqualToString:@"HeaderActionsRow"]) return;
    UIViewController *headerVC = nativePlaylistHeaderOf(self);
    if (!headerVC) return;
    installNativePlaylistStudioPills(self, headerVC);
}
%end

%hook _TtC35ListUXPlatform_FreeTierPlaylistImpl25ElementCollectionViewCell
- (void)layoutSubviews {
    %orig;
    if (!nativePlaylistPageOf((UIView *)self) && !nativePlaylistHeaderOf((UIView *)self)) return;
    SGMixInlineLayoutCell((UICollectionViewCell *)self, nil);
}

- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attributes {
    UICollectionViewLayoutAttributes *result = %orig;
    if (!nativePlaylistPageOf((UIView *)self) && !nativePlaylistHeaderOf((UIView *)self)) return result;
    result.size = CGSizeMake(result.size.width,
                             SGMixInlineAdjustedCellHeight((UICollectionViewCell *)self, result.size.height, nil));
    return result;
}
%end

%ctor {
    if (!SGNativeUI()) return;
    %init;
    SGRequireClasses(@[
        @"UIStackView",
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl25ElementCollectionViewCell",
    ]);
}
