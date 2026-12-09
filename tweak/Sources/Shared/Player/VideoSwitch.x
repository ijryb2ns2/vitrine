// Unified Switch to Video pill & Spotify floating chip suppressor (Redesigned & Native UI, iPhone & iPad).
// Places SGVideoSwitchPill on the left directly above the track title (matching Spotify Mix/MV layout),
// never overlapping inside the album cover artwork, and fades cleanly when Lyrics open.
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "PlayerSettings.h"
#import "SGVideoSwitchPill.h"

static NSString *const kSwitchIdentifier = @"nowplaying-npv-musicvideos-switch";
static char kVideoPillKey, kPillBoxKey;

@interface SGPillObserverBox : NSObject
@property (nonatomic, weak) UIViewController *infoUnit;
@property (nonatomic, strong) id token;
@end

@implementation SGPillObserverBox
- (void)dealloc {
    if (_token) [[NSNotificationCenter defaultCenter] removeObserver:_token];
}
@end

static UIView *findSubviewByIdentifier(UIView *root, NSString *identifier, int depth) {
    if (!root || depth > 10) return nil;
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *child in root.subviews) {
        UIView *found = findSubviewByIdentifier(child, identifier, depth + 1);
        if (found) return found;
    }
    return nil;
}

static UILabel *findTitleLabelIn(UIView *root, int depth) {
    if (!root || depth > 10) return nil;
    if ([root isKindOfClass:UILabel.class] && [root.accessibilityIdentifier hasPrefix:@"now-playing-title-label"]) {
        return (UILabel *)root;
    }
    for (UIView *child in root.subviews) {
        UILabel *found = findTitleLabelIn(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

static UIView *findCoverTiltIn(UIView *root, int depth) {
    if (!root || depth > 8) return nil;
    if ([NSStringFromClass(root.class) containsString:@"CoverArtTiltView"] && root.bounds.size.width >= 160.0) {
        return root;
    }
    for (UIView *child in root.subviews) {
        UIView *found = findCoverTiltIn(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void positionPillForInfoUnit(UIViewController *infoUnit) {
    if (!infoUnit) return;
    UIView *infoView = infoUnit.viewIfLoaded;
    if (!infoView || !infoView.window) return;

    UIView *parent = infoView.superview;
    UIView *host = ([parent isKindOfClass:UIStackView.class] && parent.superview) ? parent.superview : parent;
    if (!host || host.bounds.size.height < 260.0) return;

    SGVideoSwitchPill *pill = objc_getAssociatedObject(host, &kVideoPillKey);
    BOOL showPill = SGEnabled(SGKeyMVEnabled) && !SGHidden(SGKeyHideVideoSwitch);
    if (!showPill) {
        if (pill) pill.hidden = YES;
        return;
    }

    if (!pill) {
        pill = [[SGVideoSwitchPill alloc] initWithFrame:CGRectZero];
        [host addSubview:pill];
        objc_setAssociatedObject(host, &kVideoPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    SGPillObserverBox *box = objc_getAssociatedObject(pill, &kPillBoxKey);
    if (!box) {
        box = [SGPillObserverBox new];
        __weak SGPillObserverBox *weakBox = box;
        box.token = [[NSNotificationCenter defaultCenter] addObserverForName:SGMVManagerStatusDidChangeNotification
                                                                      object:nil
                                                                       queue:NSOperationQueue.mainQueue
                                                                  usingBlock:^(NSNotification *note) {
            UIViewController *iu = weakBox.infoUnit;
            if (iu) positionPillForInfoUnit(iu);
        }];
        objc_setAssociatedObject(pill, &kPillBoxKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box.infoUnit = infoUnit;

    if (pill.superview != host) [host addSubview:pill];
    if (host.subviews.lastObject != pill) [host bringSubviewToFront:pill];

    // Hide cleanly when Redesigned Lyrics lifts the title row up beside the cover thumbnail
    BOOL lyricsUp = (infoView.transform.ty < -20.0);
    if (lyricsUp) {
        pill.alpha = 0.0;
        pill.userInteractionEnabled = NO;
        return;
    }

    BOOL padSized = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad || host.bounds.size.width >= 600.0);
    pill.padSized = padSized;
    pill.hidden = NO;
    pill.userInteractionEnabled = YES;
    [pill refreshStateAnimated:NO];

    CGRect infoRect = [host convertRect:infoView.bounds fromView:infoView];
    UILabel *titleLabel = findTitleLabelIn(infoView, 0);
    CGFloat leadX = titleLabel
        ? CGRectGetMinX([host convertRect:titleLabel.bounds fromView:titleLabel])
        : (CGRectGetMinX(infoRect) + 24.0);
    if (leadX < 12.0 || leadX > host.bounds.size.width - 80.0) {
        leadX = CGRectGetMinX(infoRect) + 24.0;
    }

    CGSize sz = [pill intrinsicContentSize];
    CGFloat pillY = CGRectGetMinY(infoRect) - sz.height - 6.0;

    // Ensure the pill never overlaps the bottom of the cover art if the gap between cover & title is tight
    UIView *coverTilt = findCoverTiltIn(host, 0);
    if (coverTilt) {
        CGRect coverRect = [host convertRect:coverTilt.bounds fromView:coverTilt];
        CGFloat minSafeY = CGRectGetMaxY(coverRect) + 4.0;
        if (pillY < minSafeY) {
            pillY = MAX(minSafeY, CGRectGetMinY(infoRect) - sz.height - 2.0);
        }
    }

    CGRect targetFrame = CGRectMake(round(leadX), round(pillY), ceil(sz.width), ceil(sz.height));
    if (!CGRectEqualToRect(pill.frame, targetFrame)) {
        pill.frame = targetFrame;
    }
}

%hook _TtC20NowPlaying_ModesImpl20FloatingElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *videoSwitch = findSubviewByIdentifier(((UIViewController *)self).viewIfLoaded, kSwitchIdentifier, 0);
    if (!videoSwitch) return;
    static BOOL logged;
    if (!logged) {
        logged = YES;
        SGLog(@"player: native Switch to video suppressed, %@ %@", NSStringFromClass(videoSwitch.class), NSStringFromCGRect(videoSwitch.frame));
    }
    videoSwitch.alpha = 0;
    videoSwitch.userInteractionEnabled = NO;
    videoSwitch.accessibilityElementsHidden = YES;
}
%end

%hook _TtC20NowPlaying_ModesImpl23InformationElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    positionPillForInfoUnit((UIViewController *)self);
}
%end

%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController
- (void)viewDidLayoutSubviews {
    %orig;
    for (UIViewController *child in ((UIViewController *)self).childViewControllers) {
        if ([NSStringFromClass(child.class) containsString:@"InformationElementsUnit"]) {
            positionPillForInfoUnit(child);
            break;
        }
    }
}
%end

%ctor {
    if (!SGHidden(SGKeyHideVideoSwitch) && !SGEnabled(SGKeyMVEnabled)) return;
    %init;
    SGRequireClasses(@[
        @"_TtC20NowPlaying_ModesImpl20FloatingElementsUnit",
        @"_TtC20NowPlaying_ModesImpl23InformationElementsUnit",
        @"_TtC19NowPlaying_ViewImpl24NowPlayingViewController",
    ]);
}
