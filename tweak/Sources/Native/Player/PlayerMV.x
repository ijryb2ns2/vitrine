// Native UI Now Playing Synchronized YouTube MV Overlay & 60/120fps Dual-Cover AutoMix Animation (iPhone & iPad).
// SGVideoSwitchPill is placed above the track title by Shared/Player/VideoSwitch.x.
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/PlayerSettings.h"
#import "Shared/Player/SGVideoSwitchPill.h"
#import "Shared/AutoMix/SGAutoMixModel.h"
#import "Headers/SPTPlayer.h"

static const CGFloat kNativeCoverMinWidth = 200;

static char kNativeMVExpandKey;
static char kNativeDualCoverKey;
static NSHashTable<UIView *> *sg_nativeTilts;
static NSTimer *sg_nativeMVSyncTimer;
static id sg_nativeMixObserver;
static UIImage *sg_nativeCachedNextArt;
static NSString *sg_nativeCachedNextArtKey;
static NSMutableDictionary<NSString *, UIImage *> *sg_nativeArtByTrackKey;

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
        if (![sub isKindOfClass:SGVideoExpandButton.class]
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
        UIView *eBtn = objc_getAssociatedObject(t, &kNativeMVExpandKey);
        if (c != t) {
            c.alpha = visible ? 0.0 : 1.0;
        } else {
            for (UIView *sub in t.subviews) {
                if ([sub isKindOfClass:SGDualCoverTransitionOverlay.class]
                    || [sub isKindOfClass:SGVideoExpandButton.class]) continue;
                sub.alpha = visible ? 0.0 : 1.0;
            }
        }
        if (eBtn && !eBtn.hidden) eBtn.alpha = visible ? 0.0 : 1.0;
    };
    [dual attachToHostView:tilt coverFrame:cf];

    BOOL showControls = [mgr isMVFeatureEnabled] && !SGHidden(SGKeyHideVideoSwitch);
    SGVideoExpandButton *expand = objc_getAssociatedObject(tilt, &kNativeMVExpandKey);
    if (!showControls) {
        expand.hidden = YES;
        return;
    }

    BOOL padSized = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad || cf.size.width >= 420.0);
    CGFloat edgePad = padSized ? 16.0 : 12.0;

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
        if (!trackCls || ![obj isKindOfClass:trackCls]) continue;
        SPTPlayerTrack *cand = (SPTPlayerTrack *)obj;
        NSString *u = SGURIString(cand.URI);
        if ([u hasPrefix:@"spotify:ad"] || [cand.provider isEqualToString:@"ad"] || !cand.trackTitle.length) continue;
        next = cand;
        break;
    }
    NSURL *curURL = SGPlayerArtworkURLFromMetadata(state.track.metadata);
    NSURL *nextURL = SGPlayerArtworkURLFromMetadata(next.metadata);
    if (curURL && !sg_nativeArtByTrackKey[curURL.absoluteString]) {
        NSString *ck = curURL.absoluteString;
        [[NSURLSession.sharedSession dataTaskWithURL:curURL completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            UIImage *img = data ? [UIImage imageWithData:data] : nil;
            if (img) dispatch_async(dispatch_get_main_queue(), ^{
                if (sg_nativeArtByTrackKey.count > 6) [sg_nativeArtByTrackKey removeAllObjects];
                sg_nativeArtByTrackKey[ck] = img;
            });
        }] resume];
    }
    if (!nextURL) {
        sg_nativeCachedNextArt = nil;
        sg_nativeCachedNextArtKey = nil;
    } else {
        NSString *nk = nextURL.absoluteString;
        UIImage *cached = sg_nativeArtByTrackKey[nk];
        if (cached) {
            sg_nativeCachedNextArt = cached;
            sg_nativeCachedNextArtKey = nk;
        } else if (![nk isEqualToString:sg_nativeCachedNextArtKey]) {
            sg_nativeCachedNextArtKey = nk;
            [[NSURLSession.sharedSession dataTaskWithURL:nextURL completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
                UIImage *img = data ? [UIImage imageWithData:data] : nil;
                if (img) dispatch_async(dispatch_get_main_queue(), ^{
                    if (sg_nativeArtByTrackKey.count > 6) [sg_nativeArtByTrackKey removeAllObjects];
                    sg_nativeArtByTrackKey[nk] = img;
                    if ([nk isEqualToString:sg_nativeCachedNextArtKey]) sg_nativeCachedNextArt = img;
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
    sg_nativeArtByTrackKey = [NSMutableDictionary dictionary];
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
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
        UIView *tilt = showingNativeTilt();
        if (!tilt) return;
        UIView *cover = nativeCoverIn(tilt);
        SGDualCoverTransitionOverlay *dual = objc_getAssociatedObject(tilt, &kNativeDualCoverKey);
        if (!dual) return;
        if (!SGFlag(SGKeyAutoMixDualCover, YES)) {
            [dual hideAnimated:NO];
            return;
        }
        NSString *phase = note.userInfo[@"phase"];
        SPTPlayerState *st = SGPlayerState();
        UIImage *curArt = nativeSnapshotImage(cover);
        NSString *curURLKey = SGPlayerArtworkURLFromMetadata(st.track.metadata).absoluteString;
        if (!curArt && curURLKey.length) curArt = sg_nativeArtByTrackKey[curURLKey];
        CGRect cf = (cover == tilt) ? tilt.bounds : cover.frame;

        if ([phase isEqualToString:@"prepare"]) {
            [dual attachToHostView:tilt coverFrame:cf];
            [dual prepareWithOutgoingImage:curArt incomingImage:sg_nativeCachedNextArt];
        } else if ([phase isEqualToString:@"start"]) {
            NSTimeInterval dur = [note.userInfo[@"duration"] doubleValue];
            [dual attachToHostView:tilt coverFrame:cf];
            [dual startTransitionWithDuration:(dur > 1.0 ? dur : 6.0) outgoingImage:curArt incomingImage:sg_nativeCachedNextArt];
        } else if ([phase isEqualToString:@"incoming"]) {
            UIImage *inArt = (curURLKey.length ? sg_nativeArtByTrackKey[curURLKey] : nil) ?: curArt ?: sg_nativeCachedNextArt;
            if (!dual.isTransitioning) {
                [dual attachToHostView:tilt coverFrame:cf];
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
