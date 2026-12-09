#import "SGMixInlineComponents.h"
#import "SGAutoMixAnalyzer.h"
#import "SGAutoMixEditorViewController.h"
#import "SGAutoMixPlaylistSheet.h"
#import "SGPlaylistTrackReader.h"
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/SGMVPlaylistSheet.h"
#import <objc/message.h>
#import <objc/runtime.h>

static const CGFloat kInlineAccessoryHeight = 42.0;
static char kInlineAccessoryKey, kInlineTopMetaKey, kCollectionObserverKey;

#pragma mark - Playlist Title & Page Resolution

static UIViewController *SGFindPlaylistPageController(UIView *view) {
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        NSString *cls = NSStringFromClass(r.class);
        if ([cls containsString:@"FTPViewController"] || [cls hasSuffix:@"CollectionArtistViewController"]) {
            return (UIViewController *)r;
        }
    }
    return nil;
}

static UIViewController *SGFindPlaylistHeaderControllerFrom(UIViewController *vc) {
    if (!vc) return nil;
    NSString *cls = NSStringFromClass(vc.class);
    if ([cls containsString:@"FreeTierPlaylist"] || [cls hasSuffix:@"CollectionArtistHeaderViewController"]) {
        return vc;
    }
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *found = SGFindPlaylistHeaderControllerFrom(child);
        if (found) return found;
    }
    return nil;
}

UIView * _Nullable SGMixResolvePlaylistPageForView(UIView * _Nullable view) {
    if (!view) return nil;
    UIViewController *pageVC = SGFindPlaylistPageController(view);
    if (pageVC.viewIfLoaded) return pageVC.viewIfLoaded;
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        NSString *cls = NSStringFromClass(r.class);
        if ([cls containsString:@"FreeTierPlaylist"]) return ((UIViewController *)r).viewIfLoaded;
    }
    return nil;
}

NSString * _Nullable SGMixResolvePlaylistTitleForView(UIView * _Nullable view) {
    if (!view) return nil;
    UIViewController *headerVC = nil;
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        NSString *cls = NSStringFromClass(r.class);
        if ([cls containsString:@"FreeTierPlaylist"] || [cls hasSuffix:@"CollectionArtistHeaderViewController"]) {
            headerVC = (UIViewController *)r;
            break;
        }
    }
    if (!headerVC) {
        headerVC = SGFindPlaylistHeaderControllerFrom(SGFindPlaylistPageController(view));
    }
    if (headerVC) {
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
        SEL directVM = NSSelectorFromString(@"viewModel");
        if ([headerVC respondsToSelector:directVM]) {
            id vm = ((id (*)(id, SEL))objc_msgSend)(headerVC, directVM);
            if ([vm respondsToSelector:nameSel]) {
                id val = ((id (*)(id, SEL))objc_msgSend)(vm, nameSel);
                if ([val isKindOfClass:NSString.class] && [(NSString *)val length]) return val;
            }
        }
    }
    UIView *page = SGMixResolvePlaylistPageForView(view);
    if (page) {
        __block NSString *fallback = nil;
        SGForEachView(page, ^(UIView *v) {
            if (fallback || ![v isKindOfClass:UILabel.class]) return;
            UILabel *lbl = (UILabel *)v;
            if (lbl.accessibilityTraits & UIAccessibilityTraitHeader && lbl.text.length > 0 && lbl.bounds.size.width > 40) {
                fallback = lbl.text;
            }
        });
        if (fallback.length) return fallback;
    }
    return nil;
}

#pragma mark - SGMixActionButton

@implementation SGMixActionButton {
    CAGradientLayer *_rimGradient;
    CAShapeLayer *_rimMask;
}

- (instancetype)initWithTitle:(NSString *)title symbol:(NSString *)symbol {
    if (self = [super initWithFrame:CGRectZero]) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self.heightAnchor constraintEqualToConstant:34].active = YES;
        [self setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
        cfg.title = title;
        cfg.imagePadding = 5;
        cfg.baseForegroundColor = UIColor.whiteColor;
        cfg.background.backgroundColor = [UIColor colorWithWhite:0.16 alpha:0.92];
        cfg.background.cornerRadius = 17;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 13, 0, 14);
        cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
            NSMutableDictionary *d = [attrs mutableCopy];
            d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return d;
        };
        self.configuration = cfg;

        self.layer.cornerRadius = 17;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        // Iridescent silver-white glow rim (hidden when inactive, bright when Mix/Video active)
        _rimGradient = [CAGradientLayer layer];
        _rimGradient.startPoint = CGPointMake(0.0, 0.0);
        _rimGradient.endPoint = CGPointMake(1.0, 1.0);
        _rimGradient.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:0.98].CGColor,
            (id)[UIColor colorWithRed:0.74 green:0.84 blue:0.98 alpha:0.92].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.98].CGColor,
            (id)[UIColor colorWithRed:0.86 green:0.80 blue:0.98 alpha:0.90].CGColor,
        ];
        _rimGradient.opacity = 0.0;

        _rimMask = [CAShapeLayer layer];
        _rimMask.fillColor = UIColor.clearColor.CGColor;
        _rimMask.strokeColor = UIColor.whiteColor.CGColor;
        _rimMask.lineWidth = 1.75;
        _rimGradient.mask = _rimMask;
        [self.layer addSublayer:_rimGradient];
    }
    return self;
}

- (void)setActionTitle:(NSString *)title symbol:(NSString *)symbol {
    UIButtonConfiguration *cfg = self.configuration;
    if (!cfg) return;
    cfg.title = title;
    cfg.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
    self.configuration = cfg;
}

- (void)setGlowActive:(BOOL)glowActive {
    if (_glowActive == glowActive) return;
    _glowActive = glowActive;

    UIButtonConfiguration *cfg = self.configuration;
    if (cfg) {
        cfg.background.backgroundColor = glowActive
            ? [UIColor colorWithWhite:0.24 alpha:0.96]
            : [UIColor colorWithWhite:0.16 alpha:0.92];
        cfg.baseForegroundColor = UIColor.whiteColor;
        self.configuration = cfg;
    }

    [CATransaction begin];
    [CATransaction setAnimationDuration:0.22];
    _rimGradient.opacity = glowActive ? 1.0 : 0.0;
    [CATransaction commit];

    self.layer.shadowColor = UIColor.whiteColor.CGColor;
    self.layer.shadowOffset = CGSizeZero;
    self.layer.shadowRadius = glowActive ? 5.0 : 0.0;
    self.layer.shadowOpacity = glowActive ? 0.42 : 0.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rimGradient.frame = b;
    CGRect inset = CGRectInset(b, 0.85, 0.85);
    _rimMask.frame = b;
    _rimMask.path = [UIBezierPath bezierPathWithRoundedRect:inset cornerRadius:inset.size.height * 0.5].CGPath;
    [CATransaction commit];
}

@end

#pragma mark - SGMixActionBar

@implementation SGMixActionBar {
    UIScrollView *_scroll;
    UIStackView *_stack;
    SGMixActionButton *_addBtn;
    SGMixActionButton *_mixBtn;
    SGMixActionButton *_videoBtn;
    SGMixActionButton *_editBtn;
    SGMixActionButton *_sortBtn;
    id _stateObserver;
    id _mvObserver;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        _scroll = [UIScrollView new];
        _scroll.translatesAutoresizingMaskIntoConstraints = NO;
        _scroll.showsHorizontalScrollIndicator = NO;
        _scroll.alwaysBounceHorizontal = YES;
        _scroll.clipsToBounds = NO;
        [self addSubview:_scroll];

        _stack = [UIStackView new];
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        _stack.axis = UILayoutConstraintAxisHorizontal;
        _stack.alignment = UIStackViewAlignmentCenter;
        _stack.spacing = 8;
        [_scroll addSubview:_stack];

        _addBtn = [[SGMixActionButton alloc] initWithTitle:@"Add" symbol:@"plus"];
        _mixBtn = [[SGMixActionButton alloc] initWithTitle:@"Mix" symbol:@"waveform.path.ecg"];
        _videoBtn = [[SGMixActionButton alloc] initWithTitle:@"Video" symbol:@"play.tv"];
        _editBtn = [[SGMixActionButton alloc] initWithTitle:@"Edit" symbol:@"pencil"];
        _sortBtn = [[SGMixActionButton alloc] initWithTitle:@"Sort" symbol:@"arrow.up.arrow.down"];

        [_addBtn addTarget:self action:@selector(didTapAdd) forControlEvents:UIControlEventTouchUpInside];
        [_mixBtn addTarget:self action:@selector(didTapMix) forControlEvents:UIControlEventTouchUpInside];
        [_videoBtn addTarget:self action:@selector(didTapVideo) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *videoLP = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(didLongPressVideo:)];
        videoLP.minimumPressDuration = 0.45;
        [_videoBtn addGestureRecognizer:videoLP];
        [_editBtn addTarget:self action:@selector(didTapEdit) forControlEvents:UIControlEventTouchUpInside];
        [_sortBtn addTarget:self action:@selector(didTapSort) forControlEvents:UIControlEventTouchUpInside];

        for (UIView *b in @[_addBtn, _mixBtn, _videoBtn, _editBtn, _sortBtn]) {
            [_stack addArrangedSubview:b];
        }

        [NSLayoutConstraint activateConstraints:@[
            [_scroll.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_scroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

            [_stack.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
            [_stack.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
            [_stack.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:16],
            [_stack.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-16],
            [_stack.heightAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.heightAnchor],
        ]];

        __weak typeof(self) weakSelf = self;
        _stateObserver = [[NSNotificationCenter defaultCenter] addObserverForName:SGMixPlaylistStateDidChangeNotification
                                                                           object:nil
                                                                            queue:[NSOperationQueue mainQueue]
                                                                       usingBlock:^(NSNotification *n) {
            [weakSelf refreshStates];
        }];
        _mvObserver = [[NSNotificationCenter defaultCenter] addObserverForName:SGMVPlaylistVideoFilterDidChangeNotification
                                                                        object:nil
                                                                         queue:[NSOperationQueue mainQueue]
                                                                    usingBlock:^(NSNotification *n) {
            [weakSelf refreshStates];
        }];
        [self refreshStates];
    }
    return self;
}

- (void)dealloc {
    if (_stateObserver) [[NSNotificationCenter defaultCenter] removeObserver:_stateObserver];
    if (_mvObserver) [[NSNotificationCenter defaultCenter] removeObserver:_mvObserver];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutIfNeeded];
    CGFloat viewW = self.bounds.size.width;
    CGFloat contentW = _scroll.contentSize.width;
    if (viewW > 40.0 && contentW > 0.0 && contentW < viewW) {
        CGFloat pad = floor((viewW - contentW) * 0.5);
        _scroll.contentInset = UIEdgeInsetsMake(0, pad, 0, pad);
        _scroll.alwaysBounceHorizontal = NO;
    } else {
        _scroll.contentInset = UIEdgeInsetsZero;
        _scroll.alwaysBounceHorizontal = YES;
    }
}

- (void)setPlaylistTitle:(NSString *)playlistTitle {
    if ([_playlistTitle ?: @"" isEqualToString:playlistTitle ?: @""]) return;
    _playlistTitle = [playlistTitle copy];
    [self refreshStates];
}

- (NSString *)resolvedKey {
    NSString *title = self.playlistTitle.length ? self.playlistTitle : (SGMixResolvePlaylistTitleForView(self.pageView) ?: @"Playlist");
    return [SGPlaylistTrackReader playlistKeyForTitle:title];
}

- (void)refreshStates {
    NSString *key = [self resolvedKey];
    BOOL mixOn = [[SGMixStore sharedStore] isPlaylistMixEnabled:key];
    _mixBtn.glowActive = mixOn;

    BOOL showVideo = [[SGMVManager sharedManager] isMVFeatureEnabled] && !SGHidden(SGKeyHidePlaylistVideo);
    _videoBtn.hidden = !showVideo;
    _videoBtn.glowActive = showVideo && [[SGMVManager sharedManager] isPlaylistVideoFilterEnabled:key];
    [self setNeedsLayout];
}

- (void)didTapAdd {
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onTapAdd) {
        self.onTapAdd();
    } else {
        NSString *title = self.playlistTitle.length ? self.playlistTitle : SGMixResolvePlaylistTitleForView(self.pageView);
        [SGAutoMixPlaylistSheet presentFromPageView:self.pageView playlistTitle:title];
    }
}

- (void)didTapMix {
    SGPlayFeedback(SGFeedbackGrab);
    NSString *title = self.playlistTitle.length ? self.playlistTitle : (SGMixResolvePlaylistTitleForView(self.pageView) ?: @"Playlist");
    NSString *key = [SGPlaylistTrackReader playlistKeyForTitle:title];
    BOOL next = ![[SGMixStore sharedStore] isPlaylistMixEnabled:key];
    [[SGMixStore sharedStore] setPlaylistMixEnabled:next forPlaylist:key];
    _mixBtn.glowActive = next;

    // Gentle spring pulse on Mix toggle
    [UIView animateWithDuration:0.12 animations:^{
        self->_mixBtn.transform = CGAffineTransformMakeScale(0.93, 0.93);
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.24 delay:0 usingSpringWithDamping:0.65 initialSpringVelocity:0.6 options:0 animations:^{
            self->_mixBtn.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];

    if (next) {
        SGPlaylistSnapshot *snap = [SGPlaylistTrackReader snapshotFromPageView:self.pageView playlistTitle:title];
        [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTracks:snap.tracks progress:nil completion:^{
            [[NSNotificationCenter defaultCenter] postNotificationName:SGMixPlaylistStateDidChangeNotification object:nil];
        }];
    }
    if (self.onToggleMix) self.onToggleMix(next);
}

- (void)didTapVideo {
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onTapVideo) {
        self.onTapVideo();
    } else {
        NSString *title = self.playlistTitle.length ? self.playlistTitle : (SGMixResolvePlaylistTitleForView(self.pageView) ?: @"Playlist");
        NSString *key = [SGPlaylistTrackReader playlistKeyForTitle:title];
        BOOL active = [[SGMVManager sharedManager] togglePlaylistVideoFilter:key];
        _videoBtn.glowActive = active;
        if (active) {
            SGPlaylistSnapshot *snap = [SGPlaylistTrackReader snapshotFromPageView:self.pageView playlistTitle:title];
            for (SGMixTrack *t in snap.tracks) {
                [[SGMVManager sharedManager] checkMVAvailabilityForTrack:t.title artist:t.artist completion:nil];
            }
        }
    }
}

- (void)didLongPressVideo:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    SGPlayFeedback(SGFeedbackGrab);
    NSString *title = self.playlistTitle.length ? self.playlistTitle : SGMixResolvePlaylistTitleForView(self.pageView);
    [SGMVPlaylistSheet presentFromPageView:self.pageView playlistTitle:title];
}

- (void)didTapEdit {
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onTapEdit) {
        self.onTapEdit();
    } else {
        NSString *title = self.playlistTitle.length ? self.playlistTitle : SGMixResolvePlaylistTitleForView(self.pageView);
        [SGAutoMixPlaylistSheet presentFromPageView:self.pageView playlistTitle:title];
    }
}

- (void)didTapSort {
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onTapSort) {
        self.onTapSort();
    } else {
        NSString *title = self.playlistTitle.length ? self.playlistTitle : SGMixResolvePlaylistTitleForView(self.pageView);
        [SGAutoMixPlaylistSheet presentFromPageView:self.pageView playlistTitle:title];
    }
}

@end

#pragma mark - SGMixInlineTopMetaView & SGMixInlineTrackAccessory

static NSString *SGInlineFormatDuration(NSTimeInterval dur, BOOL analyzed) {
    if (dur < 5.0 || dur > 36000.0) return @"";
    if (!analyzed && fabs(dur - 200.0) < 0.01) return @"";
    NSInteger sec = (NSInteger)llround(dur);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(sec / 60), (long)(sec % 60)];
}

static UIImage * _Nullable SGInlineSparkleBadgeImage(BOOL isAuto) {
    CGSize sz = CGSizeMake(20, 20);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0);
    UIBezierPath *bg = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, sz.width, sz.height) cornerRadius:4.5];
    [(isAuto ? [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0] : [UIColor colorWithRed:0.95 green:0.62 blue:0.18 alpha:1.0]) setFill];
    [bg fill];
    UIImage *sym = [UIImage systemImageNamed:@"sparkles"
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold]];
    UIImage *tinted = [sym imageWithTintColor:UIColor.blackColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (tinted) {
        CGSize isz = tinted.size;
        [tinted drawInRect:CGRectMake((sz.width - isz.width) * 0.5, (sz.height - isz.height) * 0.5, isz.width, isz.height)];
    }
    UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [out imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

@interface SGMixInlineTopMetaView : UIView
- (void)configureWithTrack:(SGMixTrack *)track;
@end

@implementation SGMixInlineTopMetaView {
    UILabel *_bpmLabel;
    UILabel *_camelotLabel;
    UILabel *_durLabel;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;

        _bpmLabel = [UILabel new];
        _bpmLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _bpmLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
        _bpmLabel.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
        _bpmLabel.textAlignment = NSTextAlignmentRight;

        _camelotLabel = [UILabel new];
        _camelotLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _camelotLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightBold];
        _camelotLabel.textColor = UIColor.blackColor;
        _camelotLabel.textAlignment = NSTextAlignmentCenter;
        _camelotLabel.layer.cornerRadius = 4;
        _camelotLabel.clipsToBounds = YES;

        _durLabel = [UILabel new];
        _durLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _durLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
        _durLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
        _durLabel.textAlignment = NSTextAlignmentRight;

        UIStackView *bottomRow = [[UIStackView alloc] initWithArrangedSubviews:@[_camelotLabel, _durLabel]];
        bottomRow.axis = UILayoutConstraintAxisHorizontal;
        bottomRow.spacing = 5;
        bottomRow.alignment = UIStackViewAlignmentCenter;
        bottomRow.translatesAutoresizingMaskIntoConstraints = NO;

        UIStackView *vStack = [[UIStackView alloc] initWithArrangedSubviews:@[_bpmLabel, bottomRow]];
        vStack.axis = UILayoutConstraintAxisVertical;
        vStack.spacing = 3;
        vStack.alignment = UIStackViewAlignmentTrailing;
        vStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:vStack];

        [NSLayoutConstraint activateConstraints:@[
            [vStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [vStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_camelotLabel.widthAnchor constraintGreaterThanOrEqualToConstant:26],
            [_camelotLabel.heightAnchor constraintEqualToConstant:17],
        ]];
    }
    return self;
}

- (void)configureWithTrack:(SGMixTrack *)track {
    _bpmLabel.text = (track.bpm > 20) ? [NSString stringWithFormat:@"%.0f BPM", track.bpm] : @"-- BPM";
    _camelotLabel.text = track.camelotKey.length ? track.camelotKey : @"5A";
    _camelotLabel.backgroundColor = [track camelotBadgeColor];
    NSString *dur = SGInlineFormatDuration(track.duration, track.analyzed);
    _durLabel.text = dur;
    _durLabel.hidden = (dur.length == 0);
}

@end

@implementation SGMixInlineTrackAccessory {
    UIButton *_transPill;
    UIImageView *_transChevron;
    UIView *_matchDot;
    UILabel *_matchLabel;
    NSLayoutConstraint *_pillLeading;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;

        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.baseForegroundColor = UIColor.whiteColor;
        cfg.background.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.96];
        cfg.background.cornerRadius = 8;
        cfg.background.strokeWidth = 0.5;
        cfg.background.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        cfg.imagePadding = 8;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 8, 6, 26);
        cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
            NSMutableDictionary *d = [attrs mutableCopy];
            d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return d;
        };
        _transPill = [UIButton buttonWithType:UIButtonTypeSystem];
        _transPill.translatesAutoresizingMaskIntoConstraints = NO;
        _transPill.configuration = cfg;
        [_transPill addTarget:self action:@selector(didTapTransPill) forControlEvents:UIControlEventTouchUpInside];

        _transChevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
                                                                  withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]]];
        _transChevron.translatesAutoresizingMaskIntoConstraints = NO;
        _transChevron.tintColor = [UIColor colorWithWhite:0.75 alpha:1.0];
        _transChevron.userInteractionEnabled = NO;
        [_transPill addSubview:_transChevron];

        _matchDot = [UIView new];
        _matchDot.translatesAutoresizingMaskIntoConstraints = NO;
        _matchDot.backgroundColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
        _matchDot.layer.cornerRadius = 2.5;

        _matchLabel = [UILabel new];
        _matchLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _matchLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
        _matchLabel.textColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
        _matchLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        [self addSubview:_transPill];
        [self addSubview:_matchDot];
        [self addSubview:_matchLabel];

        _pillLeading = [_transPill.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16];

        [NSLayoutConstraint activateConstraints:@[
            _pillLeading,
            [_transPill.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_transPill.heightAnchor constraintEqualToConstant:32],

            [_transChevron.trailingAnchor constraintEqualToAnchor:_transPill.trailingAnchor constant:-10],
            [_transChevron.centerYAnchor constraintEqualToAnchor:_transPill.centerYAnchor],

            [_matchDot.leadingAnchor constraintEqualToAnchor:_transPill.trailingAnchor constant:10],
            [_matchDot.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_matchDot.widthAnchor constraintEqualToConstant:5],
            [_matchDot.heightAnchor constraintEqualToConstant:5],

            [_matchLabel.leadingAnchor constraintEqualToAnchor:_matchDot.trailingAnchor constant:5],
            [_matchLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_matchLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-16],
        ]];
    }
    return self;
}

- (void)setArtworkLeadingX:(CGFloat)x {
    if (x > 4.0 && x < 80.0 && fabs(_pillLeading.constant - x) > 1.0) {
        _pillLeading.constant = x;
    }
}

- (void)didTapTransPill {
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onTapTransition) self.onTapTransition();
}

- (void)configureWithTrack:(SGMixTrack *)track
                 nextTrack:(nullable SGMixTrack *)nextTrack
                    recipe:(nullable SGMixRecipe *)recipe {
    if (!nextTrack) {
        _transPill.hidden = YES;
        _matchDot.hidden = YES;
        _matchLabel.hidden = YES;
        return;
    }

    _transPill.hidden = NO;
    SGMixPreset preset = recipe ? recipe.preset : SGMixPresetAuto;
    BOOL isAuto = (preset == SGMixPresetAuto);
    NSString *pName = isAuto ? @"Auto" : [SGMixRecipe nameForPreset:preset];
    UIButtonConfiguration *cfg = _transPill.configuration;
    if (cfg) {
        cfg.title = pName;
        cfg.image = SGInlineSparkleBadgeImage(isAuto);
        _transPill.configuration = cfg;
    }

    NSString *reason = nil;
    BOOL high = NO;
    [SGMixPlanner compatibilityScoreFrom:track to:nextTrack reason:&reason isHighMatch:&high];
    _matchDot.hidden = !high;
    _matchLabel.hidden = (reason.length == 0);
    _matchLabel.text = reason ?: @"";
    _matchLabel.textColor = high
        ? [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0]
        : [UIColor colorWithWhite:0.55 alpha:1.0];
}

@end

#pragma mark - Inline CollectionView Cell Integration

@interface SGCollectionMixWatcher : NSObject
@property (nonatomic, weak) UICollectionView *collectionView;
@end

@implementation SGCollectionMixWatcher {
    id _mixObserver;
    id _filterObserver;
    id _availObserver;
    BOOL _relayoutScheduled;
}

- (void)scheduleRelayout {
    if (_relayoutScheduled) return;
    _relayoutScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) s = weakSelf;
        if (!s) return;
        s->_relayoutScheduled = NO;
        [s applyRelayoutAnimated:YES];
    });
}

- (void)applyRelayoutAnimated:(BOOL)animated {
    UICollectionView *target = self.collectionView;
    if (!target) return;
    void (^work)(void) = ^{
        [target.collectionViewLayout invalidateLayout];
        for (UICollectionViewCell *c in target.visibleCells) {
            [c setNeedsLayout];
            [c layoutIfNeeded];
        }
    };
    if (animated) [UIView animateWithDuration:0.22 animations:work];
    else work();
}

- (instancetype)initWithCollectionView:(UICollectionView *)cv {
    if (self = [super init]) {
        _collectionView = cv;
        __weak typeof(self) weakSelf = self;
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        _mixObserver = [nc addObserverForName:SGMixPlaylistStateDidChangeNotification
                                       object:nil
                                        queue:NSOperationQueue.mainQueue
                                   usingBlock:^(NSNotification *n) {
            [weakSelf applyRelayoutAnimated:YES];
        }];
        _filterObserver = [nc addObserverForName:SGMVPlaylistVideoFilterDidChangeNotification
                                          object:nil
                                           queue:NSOperationQueue.mainQueue
                                      usingBlock:^(NSNotification *n) {
            [weakSelf applyRelayoutAnimated:YES];
        }];
        _availObserver = [nc addObserverForName:SGMVAvailabilityDidChangeNotification
                                         object:nil
                                          queue:NSOperationQueue.mainQueue
                                     usingBlock:^(NSNotification *n) {
            [weakSelf scheduleRelayout];
        }];
    }
    return self;
}

- (void)dealloc {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_mixObserver) [nc removeObserver:_mixObserver];
    if (_filterObserver) [nc removeObserver:_filterObserver];
    if (_availObserver) [nc removeObserver:_availObserver];
}

@end

static void SGEnsureCollectionWatcher(UICollectionView *cv) {
    if (!cv || objc_getAssociatedObject(cv, &kCollectionObserverKey)) return;
    SGCollectionMixWatcher *w = [[SGCollectionMixWatcher alloc] initWithCollectionView:cv];
    objc_setAssociatedObject(cv, &kCollectionObserverKey, w, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UICollectionView *SGEnclosingCollectionView(UIView *view) {
    for (UIView *v = view.superview; v; v = v.superview) {
        if ([v isKindOfClass:UICollectionView.class]) return (UICollectionView *)v;
    }
    return nil;
}

static UIView *SGTrackRowInCell(UIView *cell) {
    __block UIView *found = nil;
    SGForEachView(cell, ^(UIView *v) {
        if (found) return;
        NSString *ident = v.accessibilityIdentifier;
        if ([ident hasPrefix:@"Encore.ListRow"] || [ident hasPrefix:@"Track.Row"]) found = v;
    });
    return found;
}

static UILabel *SGSubtitleLabelInCell(UIView *cell) {
    __block UILabel *found = nil;
    SGForEachView(cell, ^(UIView *v) {
        if (found || ![v isKindOfClass:UILabel.class]) return;
        if ([v.accessibilityIdentifier isEqualToString:@"Track.Row.Content.Subtitle"]) found = (UILabel *)v;
    });
    return found;
}

static char kMVSubOrigTextKey, kMVSubOrigAttrKey, kMVSubAppliedKey;

static void SGUpdateMVSubtitleForCell(UICollectionViewCell *cell, SGMixTrack *curTrack) {
    UILabel *subLabel = SGSubtitleLabelInCell(cell);
    if (!subLabel) return;

    NSString *curText = subLabel.text ?: @"";
    NSString *lastApplied = objc_getAssociatedObject(subLabel, &kMVSubAppliedKey);
    if (!lastApplied || ![curText isEqualToString:lastApplied]) {
        // Fresh data bound by Spotify (or cell just dequeued/reused): capture clean original subtitle
        objc_setAssociatedObject(subLabel, &kMVSubOrigTextKey, curText, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(subLabel, &kMVSubOrigAttrKey, subLabel.attributedText, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(subLabel, &kMVSubAppliedKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        lastApplied = nil;
    }

    SGMVManager *mv = [SGMVManager sharedManager];
    if (!curTrack || !curTrack.title.length || ![mv isMVFeatureEnabled]) {
        if (lastApplied) {
            NSAttributedString *origAttr = objc_getAssociatedObject(subLabel, &kMVSubOrigAttrKey);
            NSString *origText = objc_getAssociatedObject(subLabel, &kMVSubOrigTextKey);
            if (origAttr) subLabel.attributedText = origAttr;
            else subLabel.text = origText;
            objc_setAssociatedObject(subLabel, &kMVSubAppliedKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        return;
    }

    SGMVAvailability avail = [mv availabilityForTrack:curTrack.title artist:curTrack.artist];
    if (avail == SGMVAvailabilityUnknown) {
        [mv checkMVAvailabilityForTrack:curTrack.title artist:curTrack.artist completion:nil];
    }

    NSString *origText = objc_getAssociatedObject(subLabel, &kMVSubOrigTextKey) ?: curText;
    NSAttributedString *origAttr = objc_getAssociatedObject(subLabel, &kMVSubOrigAttrKey);
    if (avail == SGMVAvailabilityAvailable) {
        if ([origText containsString:@"Video •"] || [origText containsString:@"Video ·"]) return;
        if (lastApplied && [curText isEqualToString:lastApplied]) return;

        UIFont *font = subLabel.font ?: [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        UIColor *subColor = subLabel.textColor ?: [UIColor colorWithWhite:0.70 alpha:1.0];
        NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: subColor };
        NSMutableAttributedString *outAttr = [NSMutableAttributedString new];

        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:MAX(10.0, font.pointSize) weight:UIImageSymbolWeightMedium];
        UIImage *icon = [[UIImage systemImageNamed:@"play.rectangle" withConfiguration:symCfg]
                         imageWithTintColor:subColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        if (icon) {
            NSTextAttachment *att = [NSTextAttachment new];
            att.image = icon;
            CGSize isz = icon.size;
            att.bounds = CGRectMake(0, round((font.capHeight - isz.height) * 0.5), isz.width, isz.height);
            [outAttr appendAttributedString:[NSAttributedString attributedStringWithAttachment:att]];
            [outAttr appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:attrs]];
        }
        [outAttr appendAttributedString:[[NSAttributedString alloc] initWithString:@"Video • " attributes:attrs]];
        if (origAttr.length) [outAttr appendAttributedString:origAttr];
        else if (origText.length) [outAttr appendAttributedString:[[NSAttributedString alloc] initWithString:origText attributes:attrs]];

        objc_setAssociatedObject(subLabel, &kMVSubAppliedKey, [outAttr string], OBJC_ASSOCIATION_COPY_NONATOMIC);
        subLabel.attributedText = outAttr;
    } else if (lastApplied) {
        if (origAttr) subLabel.attributedText = origAttr;
        else subLabel.text = origText;
        objc_setAssociatedObject(subLabel, &kMVSubAppliedKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
}

static NSString * _Nullable SGResolvedPlaylistKeyForCell(UICollectionViewCell *cell, NSString * _Nullable titleHint, NSString * _Nullable *outTitle) {
    NSString *title = titleHint.length ? titleHint : SGMixResolvePlaylistTitleForView(cell);
    if (outTitle) *outTitle = title;
    if (!title.length) return nil;
    return [SGPlaylistTrackReader playlistKeyForTitle:title];
}

static BOOL SGIsPlaylistMixOnForCell(UICollectionViewCell *cell, NSString * _Nullable titleHint, NSString * _Nullable *outTitle) {
    NSString *key = SGResolvedPlaylistKeyForCell(cell, titleHint, outTitle);
    return key.length > 0 && [[SGMixStore sharedStore] isPlaylistMixEnabled:key];
}

static BOOL SGIsPlaylistVideoFilteredOut(UICollectionViewCell *cell, NSString * _Nullable titleHint, SGMixTrack * _Nullable curTrack) {
    if (!curTrack) return NO;
    NSString *key = SGResolvedPlaylistKeyForCell(cell, titleHint, nil);
    if (!key.length || ![[SGMVManager sharedManager] isPlaylistVideoFilterEnabled:key]) return NO;
    SGMVAvailability avail = [[SGMVManager sharedManager] availabilityForTrack:curTrack.title artist:curTrack.artist];
    if (avail == SGMVAvailabilityUnknown) {
        [[SGMVManager sharedManager] checkMVAvailabilityForTrack:curTrack.title artist:curTrack.artist completion:nil];
        return NO;
    }
    return (avail == SGMVAvailabilityUnavailable);
}

static SGMixTrack * _Nullable SGResolveNextTrackForCell(UICollectionViewCell *cell, UICollectionView *cv) {
    if (!cv) return nil;
    NSIndexPath *ip = [cv indexPathForCell:cell];
    if (ip) {
        NSInteger count = [cv numberOfItemsInSection:ip.section];
        if (ip.item + 1 < count) {
            NSIndexPath *nextIP = [NSIndexPath indexPathForItem:ip.item + 1 inSection:ip.section];
            UICollectionViewCell *nextCell = [cv cellForItemAtIndexPath:nextIP];
            if (nextCell) {
                SGMixTrack *nt = [SGPlaylistTrackReader trackFromCellView:nextCell];
                if (nt) return nt;
            }
        }
    }
    // Fallback to next visible cell strictly below by frame
    CGFloat midY = CGRectGetMidY(cell.frame);
    UICollectionViewCell *bestCell = nil;
    CGFloat bestY = CGFLOAT_MAX;
    for (UICollectionViewCell *other in cv.visibleCells) {
        if (other == cell) continue;
        CGFloat oy = CGRectGetMidY(other.frame);
        if (oy > midY + 4.0 && oy < bestY) {
            bestY = oy;
            bestCell = other;
        }
    }
    return bestCell ? [SGPlaylistTrackReader trackFromCellView:bestCell] : nil;
}

CGFloat SGMixInlineAdjustedCellHeight(UICollectionViewCell *cell,
                                      CGFloat baseHeight,
                                      NSString * _Nullable titleHint) {
    if (!cell) return baseHeight;
    if (!SGTrackRowInCell(cell)) return baseHeight;
    SGMixTrack *curTrack = [SGPlaylistTrackReader trackFromCellView:cell];
    if (SGIsPlaylistVideoFilteredOut(cell, titleHint, curTrack)) return 0.1;
    if (!SGIsPlaylistMixOnForCell(cell, titleHint, nil)) return baseHeight;
    return baseHeight + kInlineAccessoryHeight;
}

void SGMixInlineLayoutCell(UICollectionViewCell *cell, NSString * _Nullable titleHint) {
    if (!cell) return;
    UICollectionView *cv = SGEnclosingCollectionView(cell);
    SGEnsureCollectionWatcher(cv);

    UIView *row = SGTrackRowInCell(cell);
    SGMixInlineTrackAccessory *acc = objc_getAssociatedObject(cell, &kInlineAccessoryKey);
    SGMixInlineTopMetaView *topMeta = objc_getAssociatedObject(cell, &kInlineTopMetaKey);
    if (!row) {
        if (acc) acc.hidden = YES;
        if (topMeta) topMeta.hidden = YES;
        return;
    }

    SGMixTrack *curTrack = [SGPlaylistTrackReader trackFromCellView:cell];
    SGUpdateMVSubtitleForCell(cell, curTrack);

    if (SGIsPlaylistVideoFilteredOut(cell, titleHint, curTrack)) {
        cell.hidden = YES;
        cell.contentView.hidden = YES;
        cell.clipsToBounds = YES;
        if (acc) acc.hidden = YES;
        if (topMeta) topMeta.hidden = YES;
        return;
    }
    cell.hidden = NO;
    cell.contentView.hidden = NO;

    NSString *title = nil;
    BOOL mixOn = SGIsPlaylistMixOnForCell(cell, titleHint, &title);
    if (!mixOn || !curTrack) {
        if (acc) acc.hidden = YES;
        if (topMeta) topMeta.hidden = YES;
        return;
    }

    if (!acc) {
        acc = [[SGMixInlineTrackAccessory alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(cell, &kInlineAccessoryKey, acc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (acc.superview != cell.contentView) [cell.contentView addSubview:acc];
    acc.hidden = NO;

    if (!topMeta) {
        topMeta = [[SGMixInlineTopMetaView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(cell, &kInlineTopMetaKey, topMeta, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (topMeta.superview != cell.contentView) [cell.contentView addSubview:topMeta];
    topMeta.hidden = NO;

    CGSize sz = cell.contentView.bounds.size;
    // Keep Encore.ListRow / Track.Row anchored cleanly at the top without stretching vertically into the accessory strip
    CGFloat rowH = MAX(56.0, sz.height - kInlineAccessoryHeight);
    for (UIView *v = row; v && v != cell.contentView; v = v.superview) {
        if (v.frame.size.height > sz.height - 12.0) {
            v.frame = CGRectMake(v.frame.origin.x, 0, v.frame.size.width, rowH);
        }
    }

    // Place right-aligned BPM / [Key] + duration cleanly inside top track row just left of trailing ••• button (IMG_0095 layout)
    CGFloat metaW = 88.0;
    CGFloat trailingOffset = 46.0;
    CGFloat metaX = MAX(140.0, sz.width - trailingOffset - metaW);
    topMeta.frame = CGRectMake(metaX, 0, metaW, rowH);
    [topMeta configureWithTrack:curTrack];
    [cell.contentView bringSubviewToFront:topMeta];

    // Prevent Title/Subtitle labels from overlapping right-side BPM/Key stack
    __block CGFloat artLeading = 16.0;
    SGForEachView(row, ^(UIView *v) {
        NSString *ident = v.accessibilityIdentifier;
        if ([ident hasPrefix:@"Encore.ImageView"]) {
            CGRect r = [cell.contentView convertRect:v.bounds fromView:v];
            if (r.size.width >= 30 && r.origin.x >= 4.0) artLeading = r.origin.x;
        }
        if ([v isKindOfClass:UILabel.class] && ([ident isEqualToString:@"Track.Row.Content.Title"] || [ident isEqualToString:@"Track.Row.Content.Subtitle"])) {
            CGRect r = [cell.contentView convertRect:v.bounds fromView:v];
            CGFloat maxAllowX = metaX - 8.0;
            if (CGRectGetMaxX(r) > maxAllowX && r.origin.x < maxAllowX) {
                CGRect f = v.frame;
                f.size.width = MAX(40.0, f.size.width - (CGRectGetMaxX(r) - maxAllowX));
                v.frame = f;
            }
        }
    });

    acc.frame = CGRectMake(0, sz.height - kInlineAccessoryHeight, sz.width, kInlineAccessoryHeight);
    [acc setArtworkLeadingX:artLeading];

    SGMixTrack *nextTrack = SGResolveNextTrackForCell(cell, cv);
    SGMixRecipe *recipe = nextTrack ? [[SGMixStore sharedStore] recipeFromTrack:curTrack toTrack:nextTrack] : nil;
    [acc configureWithTrack:curTrack nextTrack:nextTrack recipe:recipe];

    // Lazily trigger analysis for un-analyzed visible tracks without spamming duplicate requests
    if (!curTrack.analyzed) {
        static NSMutableSet<NSString *> *inFlight;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ inFlight = [NSMutableSet set]; });
        NSString *tid = curTrack.trackID;
        if (tid.length && ![inFlight containsObject:tid]) {
            [inFlight addObject:tid];
            __weak UICollectionView *weakCV = cv;
            [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTrack:curTrack completion:^(SGMixTrack *updated) {
                [inFlight removeObject:tid];
                UICollectionView *strongCV = weakCV;
                if (!strongCV) return;
                for (UICollectionViewCell *vis in strongCV.visibleCells) {
                    [vis setNeedsLayout];
                }
            }];
        }
    }

    __weak typeof(cell) weakCell = cell;
    acc.onTapTransition = ^{
        if (!nextTrack) return;
        SGMixRecipe *latest = [[SGMixStore sharedStore] recipeFromTrack:curTrack toTrack:nextTrack];
        SGAutoMixEditorViewController *editor = [[SGAutoMixEditorViewController alloc] initWithOutTrack:curTrack inTrack:nextTrack recipe:latest];
        BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        editor.modalPresentationStyle = isPad ? UIModalPresentationFormSheet : UIModalPresentationPageSheet;
        if (isPad) editor.preferredContentSize = CGSizeMake(720, 820);
        editor.onSave = ^(SGMixRecipe *saved) {
            UICollectionViewCell *c = weakCell;
            if (c) [c setNeedsLayout];
        };
        SGPresentDark(editor);
        [SGTopController() presentViewController:editor animated:YES completion:nil];
    };
}
