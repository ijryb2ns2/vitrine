// Native UI Now Playing MV Switch Pill, Synchronized YouTube MV Overlay & Dual-Cover AutoMix Animation (iPhone & iPad).
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/PlayerSettings.h"
#import "Shared/Player/SGVideoSwitchPill.h"
#import "Shared/AutoMix/SGAutoMixModel.h"
#import "Headers/SPTPlayer.h"

static const CGFloat kNativeCoverMinWidth = 200;

static char kNativeMVPillKey;
static char kNativeMVExpandKey;
static char kNativeDualCoverKey;
static NSHashTable<UIView *> *sg_nativeTilts;
static NSTimer *sg_nativeMVSyncTimer;
static id sg_nativeMixObserver;
static UIImage *sg_nativeCachedNextArt;
static NSString *sg_nativeCachedNextArtKey;

static BOOL inNativeCoverCell(UIView *tilt) {
    static Class cell;
    if (!cell) cell = NSClassFromString(@"_TtC28NowPlaying_ContentLayersImpl16CoverArtCellImpl");
    for (UIView *v = tilt.superview; v; v = v.superview) {
        if (cell && [v isKindOfClass:cell]) return YES;
    }
    return NO;
}

static UIView *nativeCoverIn(UIView *tilt) {
    CGSize sz = tilt.bounds.size;
    for (UIView *sub in tilt.subviews) {
        if (![sub isKindOfClass:SGVideoSwitchPill.class]
            && ![sub isKindOfClass:SGVideoExpandButton.class]
            && ![sub isKindOfClass:SGDualCoverTransitionOverlay.class]
            && fabs(sub.bounds.size.width - sz.width) < 4
            && fabs(sub.bounds.size.height - sz.height) < 4) {
            return sub;
        }
    }
    return tilt;
}

static UIView *showingNativeTilt(void) {
    for (UIView *tilt in sg_nativeTilts) {
        if (!tilt.window) continue;
        BOOL hidden = NO;
        for (UIView *v = tilt; v && !hidden; v = v.superview) hidden = v.hidden;
        if (!hidden) return tilt;
    }
    return nil;
}

static UIImage *nativeSnapshotImage(UIView *cover) {
    __block UIImage *found = nil;
    SGForEachView(cover, ^(UIView *v) {
        if ([v isKindOfClass:SGDualCoverTransitionOverlay.class]) return;
        if (!found && [v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image) {
            found = ((UIImageView *)v).image;
        }
    });
    return found;
}

static void setupNativeMVOn(UIView *tilt, UIView *cover) {
    SGMVManager *mgr = [SGMVManager sharedManager];
    if (tilt == showingNativeTilt() || showingNativeTilt() == nil) {
        [mgr attachLayerToView:cover aspectFit:NO];
        CGFloat rad = cover.layer.cornerRadius > 0 ? cover.layer.cornerRadius : 12.0;
        mgr.playerLayer.cornerRadius = rad;
        mgr.playerLayer.masksToBounds = YES;
    }

    CGRect cf = (cover == tilt) ? tilt.bounds : cover.frame;
    SGDualCoverTransitionOverlay *dual = objc_getAssociatedObject(tilt, &kNativeDualCoverKey);
    if (!dual) {
        dual = [[SGDualCoverTransitionOverlay alloc] initWithFrame:cf];
        objc_setAssociatedObject(tilt, &kNativeDualCoverKey, dual, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    __weak UIView *weakTilt = tilt;
    __weak UIView *weakCover = cover;
    dual.onVisibilityChanged = ^(BOOL visible) {
        UIView *t = weakTilt, *c = weakCover;
        if (!t || !c) return;
        UIView *pBtn = objc_getAssociatedObject(t, &kNativeMVPillKey);
        UIView *eBtn = objc_getAssociatedObject(t, &kNativeMVExpandKey);
        [UIView animateWithDuration:0.18 animations:^{
            if (c != t) {
                c.alpha = visible ? 0.0 : 1.0;
            } else {
                for (UIView *sub in t.subviews) {
                    if ([sub isKindOfClass:SGDualCoverTransitionOverlay.class]
                        || [sub isKindOfClass:SGVideoSwitchPill.class]
                        || [sub isKindOfClass:SGVideoExpandButton.class]) continue;
                    sub.alpha = visible ? 0.0 : 1.0;
                }
            }
            if (pBtn && !pBtn.hidden) pBtn.alpha = visible ? 0.0 : 1.0;
            if (eBtn && !eBtn.hidden) eBtn.alpha = visible ? 0.0 : 1.0;
        }];
    };
    [dual attachToHostView:tilt coverFrame:cf];

    BOOL showPill = [mgr isMVFeatureEnabled] && !SGHidden(SGKeyHideVideoSwitch);
    SGVideoSwitchPill *pill = objc_getAssociatedObject(tilt, &kNativeMVPillKey);
    SGVideoExpandButton *expand = objc_getAssociatedObject(tilt, &kNativeMVExpandKey);
    if (!showPill) {
        pill.hidden = YES;
        expand.hidden = YES;
        return;
    }

    BOOL padSized = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad || cf.size.width >= 420.0);
    CGFloat edgePad = padSized ? 16.0 : 12.0;

    if (!pill) {
        pill = [[SGVideoSwitchPill alloc] initWithFrame:CGRectZero];
        [tilt addSubview:pill];
        objc_setAssociatedObject(tilt, &kNativeMVPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    pill.padSized = padSized;
    pill.hidden = NO;
    [pill refreshStateAnimated:NO];
    CGSize sz = [pill intrinsicContentSize];
    CGRect pFrame = CGRectMake(CGRectGetMinX(cf) + edgePad,
                               CGRectGetMaxY(cf) - sz.height - edgePad,
                               sz.width, sz.height);
    if (!CGRectEqualToRect(pill.frame, pFrame)) pill.frame = pFrame;
    [tilt bringSubviewToFront:pill];

    if (!expand) {
        expand = [[SGVideoExpandButton alloc] initWithFrame:CGRectZero];
        [tilt addSubview:expand];
        objc_setAssociatedObject(tilt, &kNativeMVExpandKey, expand, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    expand.padSized = padSized;
    [expand refreshStateAnimated:NO];
    CGSize exSz = [expand intrinsicContentSize];
    CGRect exFrame = CGRectMake(CGRectGetMaxX(cf) - exSz.width - edgePad,
                                CGRectGetMaxY(cf) - exSz.height - edgePad,
                                exSz.width, exSz.height);
    if (!CGRectEqualToRect(expand.frame, exFrame)) expand.frame = exFrame;
    [tilt bringSubviewToFront:expand];
}

%hook _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView
- (void)layoutSubviews {
    %orig;
    UIView *tilt = (UIView *)self;
    if (tilt.bounds.size.width < kNativeCoverMinWidth || !inNativeCoverCell(tilt)) return;
    [sg_nativeTilts addObject:tilt];
    UIView *cover = nativeCoverIn(tilt);
    setupNativeMVOn(tilt, cover);
}
%end

@interface SGNativeMVWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGNativeMVWatcher
- (void)playerStateDidChange:(SPTPlayerState *)state {
    SPTPlayerTrack *next = nil;
    Class trackCls = NSClassFromString(@"SPTPlayerTrack");
    for (id obj in state.future) {
        if (trackCls && [obj isKindOfClass:trackCls]) { next = (SPTPlayerTrack *)obj; break; }
    }
    NSURL *nextURL = SGPlayerArtworkURLFromMetadata(next.metadata);
    if (!nextURL) {
        sg_nativeCachedNextArt = nil;
        sg_nativeCachedNextArtKey = nil;
    } else if (![nextURL.absoluteString isEqualToString:sg_nativeCachedNextArtKey]) {
        sg_nativeCachedNextArtKey = nextURL.absoluteString;
        [[NSURLSession.sharedSession dataTaskWithURL:nextURL completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            UIImage *img = data ? [UIImage imageWithData:data] : nil;
            if (img) dispatch_async(dispatch_get_main_queue(), ^{ sg_nativeCachedNextArt = img; });
        }] resume];
    }

    SPTPlayerTrack *track = state.track;
    if (track.trackTitle.length > 0 && [[SGMVManager sharedManager] isMVFeatureEnabled]) {
        NSString *artist = [track.artistName isKindOfClass:NSString.class] ? track.artistName : @"";
        [[SGMVManager sharedManager] fetchMVForTrack:track.trackTitle
                                              artist:artist
                                    expectedDuration:state.duration
                                          completion:^(BOOL hasVideo) {
            UIView *tilt = showingNativeTilt();
            if (!tilt) return;
            setupNativeMVOn(tilt, nativeCoverIn(tilt));
        }];
    }
}
@end

static SGNativeMVWatcher *sg_nativeWatcher;

%ctor {
    if (!SGNativeUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView"]);
    sg_nativeTilts = [NSHashTable weakObjectsHashTable];
    sg_nativeWatcher = [SGNativeMVWatcher new];
    SGAddPlayerStateObserver(sg_nativeWatcher);

    sg_nativeMVSyncTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *timer) {
        if (![SGMVManager sharedManager].isVideoModeEnabled) return;
        SPTPlayerState *state = SGPlayerState();
        if (!state) return;
        NSTimeInterval pos = [state respondsToSelector:@selector(position)] ? state.position : 0;
        [[SGMVManager sharedManager] syncWithPlaybackPosition:pos isPlaying:!state.isPaused];
    }];

    sg_nativeMixObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:SGAutoMixTransitionNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *tilt = showingNativeTilt();
            if (!tilt) return;
            UIView *cover = nativeCoverIn(tilt);
            SGDualCoverTransitionOverlay *dual = objc_getAssociatedObject(tilt, &kNativeDualCoverKey);
            if (!dual) return;
            BOOL active = [note.userInfo[@"active"] boolValue];
            if (active && SGFlag(SGKeyAutoMixDualCover, YES)) {
                double p = [note.userInfo[@"progress"] doubleValue];
                BOOL inPhase = [note.userInfo[@"isIncomingPhase"] boolValue];
                UIImage *curImg = nativeSnapshotImage(cover);
                CGRect cf = (cover == tilt) ? tilt.bounds : cover.frame;
                [dual attachToHostView:tilt coverFrame:cf];
                [dual updateWithProgress:p
                           outgoingImage:(inPhase ? nil : curImg)
                           incomingImage:(inPhase ? (curImg ?: sg_nativeCachedNextArt) : sg_nativeCachedNextArt)
                         isIncomingPhase:inPhase];
            } else {
                [dual hideAnimated:YES];
            }
        });
    }];
}
