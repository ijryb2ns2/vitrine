#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/PlayerSettings.h"
#import "Shared/Player/SGVideoSwitchPill.h"
#import "Shared/AutoMix/SGAutoMixModel.h"
#import "Player.h"

static const CGFloat kPausedScale = 0.84;
static const CGFloat kCoverMinWidth = 200;

static char kPlateKey;
static char kMVExpandKey;
static char kDualCoverKey;
static NSHashTable<UIView *> *sg_tilts;
static NSMapTable<UIView *, UIView *> *sg_covers;
static NSTimer *sg_mvSyncTimer;
static id sg_mixAnimObserver;
static UIImage *sg_cachedNextArt;
static NSString *sg_cachedNextArtKey;
static NSMutableDictionary<NSString *, UIImage *> *sg_artByTrackKey;

static CGFloat currentScale(void) {
    SPTPlayerState *state = SGPlayerState();
    if (!state.isPaused) return 1;
    return SGRReduceMotion() ? 1 : kPausedScale;
}

static UIView *coverIn(UIView *tilt) {
    UIView *cover = [sg_covers objectForKey:tilt];
    if (cover.superview == tilt) return cover;
    for (UIView *sub in tilt.subviews) {
        if (![sub isKindOfClass:SGRShadowPlate.class] && ![sub isKindOfClass:SGVideoSwitchPill.class]
            && ![sub isKindOfClass:SGVideoExpandButton.class]
            && ![sub isKindOfClass:SGDualCoverTransitionOverlay.class]
            && CGSizeEqualToSize(sub.bounds.size, tilt.bounds.size)) {
            [sg_covers setObject:sub forKey:tilt];
            return sub;
        }
    }
    return nil;
}

static BOOL inCoverCell(UIView *tilt) {
    static Class cell;
    if (!cell) cell = NSClassFromString(@"_TtC28NowPlaying_ContentLayersImpl16CoverArtCellImpl");
    for (UIView *v = tilt.superview; v; v = v.superview) {
        if ([v isKindOfClass:cell]) return YES;
    }
    return NO;
}

static void scaleCover(UIView *tilt, CGFloat scale) {
    UIView *cover = coverIn(tilt);
    if (!cover) return;
    SGRShadowPlate *plate = SGRShadowPlateIn(tilt, &kPlateKey);
    CGAffineTransform transform = CGAffineTransformMakeScale(scale, scale);
    cover.transform = transform;
    plate.transform = transform;
}

#pragma mark - where the cover is

static UIView *showingTilt(void) {
    for (UIView *tilt in sg_tilts) {
        if (!tilt.window) continue;
        BOOL hidden = NO;
        for (UIView *v = tilt; v && !hidden; v = v.superview) hidden = v.hidden;
        if (!hidden) return tilt;
    }
    return nil;
}

UIView *SGRPlayerCoverList(void) {
    for (UIView *v = showingTilt(); v; v = v.superview) {
        if ([v isKindOfClass:UICollectionView.class]) return v;
    }
    return nil;
}

CGRect SGRPlayerCoverFrameIn(UIView *host) {
    UIView *tilt = showingTilt();
    UIView *cover = coverIn(tilt);
    return cover && host ? [host convertRect:cover.bounds fromView:cover] : CGRectNull;
}

CGFloat SGRPlayerCoverScale(void) {
    return currentScale();
}

CGRect SGRPlayerArtworkAreaIn(UIView *host) {
    UIView *tilt = showingTilt();
    if (!tilt || !host) return CGRectNull;
    for (UIView *v = tilt.superview; v; v = v.superview) {
        if (v == host) break;
        if (v.bounds.size.width >= host.bounds.size.width - 1) return [host convertRect:v.bounds fromView:v];
    }
    return CGRectNull;
}

static __weak UIView *sg_hiddenCover, *sg_hiddenPlate, *sg_hiddenExpand;

void SGRPlayerSetCoverHidden(BOOL hidden) {
    sg_hiddenCover.alpha = SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1;
    sg_hiddenPlate.alpha = 1;
    sg_hiddenExpand.alpha = 1;
    sg_hiddenCover = sg_hiddenPlate = sg_hiddenExpand = nil;
    if (!hidden) return;
    UIView *tilt = showingTilt();
    UIView *cover = coverIn(tilt);
    if (!cover) return;
    UIView *plate = SGRShadowPlateIn(tilt, &kPlateKey);
    UIView *expand = objc_getAssociatedObject(tilt, &kMVExpandKey);
    cover.alpha = 0;
    plate.alpha = 0;
    if (expand) expand.alpha = 0;
    sg_hiddenCover = cover;
    sg_hiddenPlate = plate;
    sg_hiddenExpand = expand;
}

#pragma mark - the paused shrink

static void scaleEveryCover(BOOL animated) {
    CGFloat scale = currentScale();
    NSArray<UIView *> *tilts = sg_tilts.allObjects;
    void (^apply)(void) = ^{
        for (UIView *tilt in tilts) {
            scaleCover(tilt, scale);
            UIView *cover = coverIn(tilt);
            if (cover != sg_hiddenCover) cover.alpha = SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1;
        }
    };
    if (animated) SGRAnimate(SGRReduceMotion() ? SGRMotionRespond : SGRMotionLayout, apply, nil);
    else apply();
}

#pragma mark - MV Switch Pill & Overlay

static UIImage *snapshotCoverImage(UIView *cover) {
    __block UIImage *found = nil;
    SGForEachView(cover, ^(UIView *v) {
        if (!found && [v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image) {
            found = ((UIImageView *)v).image;
        }
    });
    return found;
}

static void setupMVOverlayOn(UIView *tilt, UIView *cover) {
    SGMVManager *mgr = [SGMVManager sharedManager];
    if (tilt == showingTilt() || showingTilt() == nil) {
        [mgr attachLayerToView:cover aspectFit:NO];
        mgr.playerLayer.cornerRadius = SGRRadiusArtwork;
    }

    SGDualCoverTransitionOverlay *dual = objc_getAssociatedObject(tilt, &kDualCoverKey);
    if (!dual) {
        dual = [[SGDualCoverTransitionOverlay alloc] initWithFrame:cover.frame];
        objc_setAssociatedObject(tilt, &kDualCoverKey, dual, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    __weak UIView *weakTilt = tilt;
    __weak UIView *weakCover = cover;
    dual.onVisibilityChanged = ^(BOOL visible) {
        UIView *t = weakTilt, *c = weakCover;
        if (!t || !c || c == sg_hiddenCover) return;
        UIView *plate = SGRShadowPlateIn(t, &kPlateKey);
        UIView *eBtn = objc_getAssociatedObject(t, &kMVExpandKey);
        // Snap underlying Spotify cover out when dual starts, and restore immediately before dual fades out (zero flash!)
        c.alpha = visible ? 0.0 : (SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1.0);
        plate.alpha = visible ? 0.0 : 1.0;
        if (eBtn && !eBtn.hidden) eBtn.alpha = visible ? 0.0 : 1.0;
    };
    [dual attachToHostView:tilt coverFrame:cover.frame];

    BOOL showControls = [mgr isMVFeatureEnabled] && !SGHidden(SGKeyHideVideoSwitch);
    SGVideoExpandButton *expand = objc_getAssociatedObject(tilt, &kMVExpandKey);
    if (!showControls) {
        expand.hidden = YES;
        return;
    }

    CGRect coverFrame = cover.frame;
    BOOL padSized = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad || coverFrame.size.width >= 420.0);
    CGFloat edgePad = padSized ? 16.0 : 12.0;

    if (!expand) {
        expand = [[SGVideoExpandButton alloc] initWithFrame:CGRectZero];
        [tilt addSubview:expand];
        objc_setAssociatedObject(tilt, &kMVExpandKey, expand, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    expand.padSized = padSized;
    [expand refreshStateAnimated:NO];
    CGSize exSz = [expand intrinsicContentSize];
    CGRect exFrame = CGRectMake(CGRectGetMaxX(coverFrame) - exSz.width - edgePad,
                                CGRectGetMaxY(coverFrame) - exSz.height - edgePad,
                                exSz.width, exSz.height);
    if (!CGRectEqualToRect(expand.frame, exFrame)) expand.frame = exFrame;
    [tilt bringSubviewToFront:expand];
}

#pragma mark - hold to play faster

static const double kHoldSpeed = 2;
static char kHoldKey, kBadgeGlassKey;

@interface SGRCoverHold : UILongPressGestureRecognizer
@end

@implementation SGRCoverHold {
    double _before;
    UIView *_badge;
    UILabel *_badgeLabel;
    BOOL _badgeShown;
}

- (void)sgr_held {
    UIView *cover = self.view;
    if (self.state == UIGestureRecognizerStateBegan) {
        CGFloat x = [self locationInView:cover].x, third = cover.bounds.size.width / 3;
        if ((x > third && x < 2 * third) || !SGPlayerSpeedAllowed()) {
            self.enabled = NO;
            self.enabled = YES;
            return;
        }
        _before = SGPlayerSpeed();
        SGSetPlayerSpeed(kHoldSpeed);
        SGPlayFeedback(SGFeedbackGrab);
        [self showBadge:YES on:cover];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"Playing at 2 times speed");
    } else if (self.state == UIGestureRecognizerStateEnded || self.state == UIGestureRecognizerStateCancelled
               || self.state == UIGestureRecognizerStateFailed) {
        if (_before > 0) SGSetPlayerSpeed(_before);
        _before = 0;
        [self showBadge:NO on:cover];
    }
}

- (void)showBadge:(BOOL)shown on:(UIView *)cover {
    if (shown && !_badge) {
        _badgeLabel = [UILabel new];
        UIFont *font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        NSTextAttachment *arrows = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:@"forward.fill"
            withConfiguration:[UIImageSymbolConfiguration configurationWithFont:font]] imageWithTintColor:UIColor.whiteColor
            renderingMode:UIImageRenderingModeAlwaysOriginal]];
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:@"2×  "
            attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.whiteColor}];
        [text appendAttributedString:[NSAttributedString attributedStringWithAttachment:arrows]];
        _badgeLabel.attributedText = text;
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badge = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 92, 34)];
        _badge.userInteractionEnabled = NO;
        _badgeLabel.frame = _badge.bounds;
        _badgeLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_badge addSubview:_badgeLabel];
    }
    if (!_badge) return;
    _badgeShown = shown;
    UIView *badge = _badge, *label = _badgeLabel;
    UIView *shape = SGRGlassCapsuleInside(badge, &kBadgeGlassKey, badge.bounds.size, NO);
    void (^state)(BOOL) = ^(BOOL on) {
        SGRShowGlass(shape, on);
        label.alpha = on ? 1 : 0;
    };
    if (shown) {
        if (badge.superview != cover) {
            badge.center = CGPointMake(CGRectGetMidX(cover.bounds), 30);
            state(NO);
            badge.transform = SGRReduceMotion() ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.9, 0.9);
            [cover addSubview:badge];
        }
        SGRAnimate(SGRReduceMotion() ? SGRMotionFade : SGRMotionPress, ^{
            state(YES);
            badge.transform = CGAffineTransformIdentity;
        }, nil);
    } else {
        SGRAnimate(SGRMotionExit, ^{ state(NO); }, ^(BOOL finished) {
            if (finished && !self->_badgeShown) [badge removeFromSuperview];
        });
    }
}

@end

static void watchHold(UIView *tilt) {
    if (objc_getAssociatedObject(tilt, &kHoldKey)) return;
    SGRCoverHold *hold = [[SGRCoverHold alloc] initWithTarget:nil action:nil];
    [hold addTarget:hold action:@selector(sgr_held)];
    hold.minimumPressDuration = 0.35;
    [tilt addGestureRecognizer:hold];
    objc_setAssociatedObject(tilt, &kHoldKey, hold, OBJC_ASSOCIATION_ASSIGN);
}

%hook _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView
- (void)layoutSubviews {
    UIView *tilt = (UIView *)self;
    BOOL player = inCoverCell(tilt);
    %orig;
    if (tilt.bounds.size.width < kCoverMinWidth || !player) return;
    UIView *cover = coverIn(tilt);
    if (!cover) return;
    [sg_tilts addObject:tilt];
    watchHold(tilt);
    SGRPlayerMotionCoverLaidOut();

    CGRect bounds = tilt.bounds;
    CGPoint middle = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    if (!CGSizeEqualToSize(cover.bounds.size, bounds.size)) cover.bounds = (CGRect){cover.bounds.origin, bounds.size};
    if (!CGPointEqualToPoint(cover.center, middle)) cover.center = middle;

    cover.layer.cornerRadius = SGRRadiusArtwork;
    cover.layer.cornerCurve = kCACornerCurveContinuous;
    cover.clipsToBounds = YES;
    SGRShadowPlate *plate = SGRShadowPlateIn(tilt, &kPlateKey);
    plate.bounds = cover.bounds;
    plate.center = cover.center;
    scaleCover(tilt, currentScale());

    setupMVOverlayOn(tilt, cover);
}
%end

static UIView *coverOfImage(UIView *image) {
    UIView *box = image.superview;
    return box && coverIn(box.superview) == box ? box : nil;
}

%hook _TtC22NowPlaying_ElementsKitP33_1D6A1393FEB35D7207F503DA17E7748E14ImageViewProxy
- (void)setFrame:(CGRect)frame {
    UIView *box = coverOfImage((UIView *)self);
    %orig(box ? box.bounds : frame);
}
- (void)setBounds:(CGRect)bounds {
    UIView *box = coverOfImage((UIView *)self);
    %orig(box ? (CGRect){bounds.origin, box.bounds.size} : bounds);
}
- (void)setCenter:(CGPoint)center {
    UIView *box = coverOfImage((UIView *)self);
    %orig(box ? CGPointMake(CGRectGetMidX(box.bounds), CGRectGetMidY(box.bounds)) : center);
}
- (void)layoutSubviews {
    %orig;
    UIView *proxy = (UIView *)self;
    if (!coverOfImage(proxy)) return;
    for (UIView *image in proxy.subviews) {
        if (!CGRectEqualToRect(image.frame, proxy.bounds)) image.frame = proxy.bounds;
    }
}
%end

%hook _TtCE15Encore_MediaKitO16EncoreFoundation6Encore9ImageView
- (void)layoutSubviews {
    %orig;
    UIView *view = (UIView *)self;
    static Class proxyClass;
    if (!proxyClass) proxyClass = NSClassFromString(@"_TtC22NowPlaying_ElementsKitP33_1D6A1393FEB35D7207F503DA17E7748E14ImageViewProxy");
    if (![view.superview isKindOfClass:proxyClass] || !coverOfImage(view.superview)) return;
    for (UIView *part in view.subviews) {
        if (!CGRectEqualToRect(part.frame, view.bounds)) part.frame = view.bounds;
    }
}
%end

@interface SGRPlayerArtworkWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRPlayerArtworkWatcher {
    NSInteger _paused;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _paused = -1;
    return self;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSInteger paused = state.isPaused ? 1 : 0;
    if (paused != _paused) {
        _paused = paused;
        scaleEveryCover(YES);
    }

    // Pre-fetch next track artwork for dual-cover AutoMix transitions (retained by URL key so track swap never loses it)
    SPTPlayerTrack *next = nil;
    Class trackCls = NSClassFromString(@"SPTPlayerTrack");
    for (id obj in state.future) {
        if (!trackCls || ![obj isKindOfClass:trackCls]) continue;
        SPTPlayerTrack *cand = (SPTPlayerTrack *)obj;
        NSString *u = SGURIString(cand.URI);
        if ([u hasPrefix:@"spotify:ad"] || [cand.provider isEqualToString:@"ad"] || !cand.trackTitle.length) continue;
        next = cand;
        break;
    }
    NSURL *curArtURL = SGPlayerArtworkURLFromMetadata(state.track.metadata);
    NSURL *nextArtURL = SGPlayerArtworkURLFromMetadata(next.metadata);
    if (curArtURL && !sg_artByTrackKey[curArtURL.absoluteString]) {
        NSString *ck = curArtURL.absoluteString;
        [[NSURLSession.sharedSession dataTaskWithURL:curArtURL completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            UIImage *img = data ? [UIImage imageWithData:data] : nil;
            if (img) dispatch_async(dispatch_get_main_queue(), ^{
                if (sg_artByTrackKey.count > 6) [sg_artByTrackKey removeAllObjects];
                sg_artByTrackKey[ck] = img;
            });
        }] resume];
    }
    if (!nextArtURL) {
        sg_cachedNextArt = nil;
        sg_cachedNextArtKey = nil;
    } else {
        NSString *nk = nextArtURL.absoluteString;
        UIImage *cached = sg_artByTrackKey[nk];
        if (cached) {
            sg_cachedNextArt = cached;
            sg_cachedNextArtKey = nk;
        } else if (![nk isEqualToString:sg_cachedNextArtKey]) {
            sg_cachedNextArtKey = nk;
            [[NSURLSession.sharedSession dataTaskWithURL:nextArtURL completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
                UIImage *img = data ? [UIImage imageWithData:data] : nil;
                if (img) dispatch_async(dispatch_get_main_queue(), ^{
                    if (sg_artByTrackKey.count > 6) [sg_artByTrackKey removeAllObjects];
                    sg_artByTrackKey[nk] = img;
                    if ([nk isEqualToString:sg_cachedNextArtKey]) sg_cachedNextArt = img;
                });
            }] resume];
        }
    }

    SPTPlayerTrack *track = state.track;
    if (track.trackTitle.length > 0 && [[SGMVManager sharedManager] isMVFeatureEnabled]) {
        NSString *artist = [track.artistName isKindOfClass:NSString.class] ? track.artistName : @"";
        [[SGMVManager sharedManager] fetchMVForTrack:track.trackTitle
                                              artist:artist
                                    expectedDuration:state.duration
                                          completion:^(BOOL hasVideo) {
            UIView *tilt = showingTilt();
            UIView *cover = coverIn(tilt);
            if (cover) setupMVOverlayOn(tilt, cover);
        }];
    }
}

@end

static SGRPlayerArtworkWatcher *sg_artworkWatcher;

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    sg_tilts = [NSHashTable weakObjectsHashTable];
    sg_covers = [NSMapTable weakToWeakObjectsMapTable];
    sg_artByTrackKey = [NSMutableDictionary dictionary];
    sg_artworkWatcher = [SGRPlayerArtworkWatcher new];
    SGAddPlayerStateObserver(sg_artworkWatcher);

    sg_mvSyncTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *timer) {
        if (![SGMVManager sharedManager].isVideoModeEnabled) return;
        SPTPlayerState *state = SGPlayerState();
        if (!state) return;
        NSTimeInterval pos = [state respondsToSelector:@selector(position)] ? state.position : 0;
        [[SGMVManager sharedManager] syncWithPlaybackPosition:pos isPlaying:!state.isPaused];
    }];

    sg_mixAnimObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:SGAutoMixTransitionNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
        UIView *tilt = showingTilt();
        UIView *cover = coverIn(tilt);
        if (!tilt || !cover || cover == sg_hiddenCover) return;
        SGDualCoverTransitionOverlay *dual = objc_getAssociatedObject(tilt, &kDualCoverKey);
        if (!dual) return;
        if (!SGFlag(SGKeyAutoMixDualCover, YES)) {
            [dual hideAnimated:NO];
            return;
        }
        NSString *phase = note.userInfo[@"phase"];
        SPTPlayerState *st = SGPlayerState();
        UIImage *curArt = snapshotCoverImage(cover);
        NSString *curURLKey = SGPlayerArtworkURLFromMetadata(st.track.metadata).absoluteString;
        if (!curArt && curURLKey.length) curArt = sg_artByTrackKey[curURLKey];

        if ([phase isEqualToString:@"prepare"]) {
            [dual attachToHostView:tilt coverFrame:cover.frame];
            [dual prepareWithOutgoingImage:curArt incomingImage:sg_cachedNextArt];
        } else if ([phase isEqualToString:@"start"]) {
            NSTimeInterval dur = [note.userInfo[@"duration"] doubleValue];
            [dual attachToHostView:tilt coverFrame:cover.frame];
            [dual startTransitionWithDuration:(dur > 1.0 ? dur : 6.0) outgoingImage:curArt incomingImage:sg_cachedNextArt];
        } else if ([phase isEqualToString:@"incoming"]) {
            UIImage *inArt = (curURLKey.length ? sg_artByTrackKey[curURLKey] : nil) ?: curArt ?: sg_cachedNextArt;
            if (!dual.isTransitioning) {
                [dual attachToHostView:tilt coverFrame:cover.frame];
                [dual startTransitionWithDuration:1.4 outgoingImage:curArt incomingImage:inArt];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.42 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [dual advanceToIncomingPhaseWithImage:inArt];
                });
            } else {
                [dual advanceToIncomingPhaseWithImage:inArt];
            }
        } else if ([phase isEqualToString:@"end"] || !phase) {
            BOOL active = [note.userInfo[@"active"] boolValue];
            if (!active) [dual hideAnimated:YES];
        }
    }];
}
