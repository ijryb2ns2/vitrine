// AutoMix's side of Spotify: its settings, through the preferences object Shared/SpotifyPrefs captures, its product
// state, captured as Spotify makes it, and the probe.
#import "Core/SGCore.h"
#import "Shared/AdBlock/AdBlock.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/SpotifyPrefs/SpotifyPrefs.h"
#import "AutoMix.h"
#import "SGAutoMixDSP.h"

@interface SPTCoreProductState : NSObject
- (NSString *)stringForKey:(NSString *)key;
@end

static __weak SPTCoreProductState *sg_productState;

// Made once per session, as the account is known. Its argument is the core's C++ object, not an Objective-C one.
%hook SPTCoreProductState
- (id)initWithCoreProductState:(void *)state {
    id made = %orig;
    sg_productState = made;
    return made;
}
%end

BOOL SGTransitionSettingsRead(SGTransitionSettings *settings) {
    SPTPreferences *preferences = SGSpotifyPreferences();
    if (!preferences) return NO;
    *settings = (SGTransitionSettings){preferences.audioAutomix, preferences.audioCrossfade, preferences.audioCrossfadeTime};
    return YES;
}

BOOL SGTransitionSettingsWrite(SGTransitionSettings settings) {
    SPTPreferences *preferences = SGSpotifyPreferences();
    if (!preferences) return NO;
    // The time first: under Spoof Premium Crossfade.x turns crossfade on or off with it.
    preferences.audioCrossfadeTime = settings.milliseconds;
    preferences.audioCrossfade = settings.crossfade;
    preferences.audioAutomix = settings.automix;
    return YES;
}

static NSString *describe(SGTransitionSettings s) {
    return [NSString stringWithFormat:@"automix %d, crossfade %d, %ld ms", s.automix, s.crossfade, (long)s.milliseconds];
}

#pragma mark - the switch

// Spotify's own default. A stored time of 0 would blend nothing; Spotify's slider never stores one (at 0 it turns
// crossfade off and keeps the time), but another client or an older version might.
static const NSInteger kDefaultMilliseconds = 5000;

// Both styles keep crossfade on: Beat-matched falls back to the blend length on a song with no computed transition.
// Called only once the settings have been read, so the write cannot fail.
static void applyStyle(SGAutoMixStyle style, NSInteger milliseconds) {
    SGTransitionSettings s = {style == SGAutoMixBeatMatched, YES, milliseconds > 0 ? milliseconds : kDefaultMilliseconds};
    SGTransitionSettingsWrite(s);
    SGLog(@"automix: Spotify set to %@", describe(s));
}

static void startProbe(void);

void SGAutoMixApply(BOOL on) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    SGTransitionSettings now;
    if (!SGTransitionSettingsRead(&now)) {
        SGLog(@"automix: Spotify's settings not read yet, applied once they are");
        return;
    }
    NSArray<NSNumber *> *saved = [defaults arrayForKey:SGKeyAutoMixSaved];
    if (on) {
        if (saved.count != 3) {
            [defaults setObject:@[@(now.automix), @(now.crossfade), @(now.milliseconds)] forKey:SGKeyAutoMixSaved];
            SGLog(@"automix: on, Spotify was %@", describe(now));
        }
        applyStyle(SGInt(SGKeyAutoMixStyle, SGAutoMixBeatMatched), now.milliseconds);
        startProbe();
    } else if (saved.count == 3) {
        SGTransitionSettings before = {saved[0].boolValue, saved[1].boolValue, saved[2].integerValue};
        SGTransitionSettingsWrite(before);
        [defaults removeObjectForKey:SGKeyAutoMixSaved];
        SGLog(@"automix: off, Spotify back to %@", describe(before));
    }
}

// The saved array is there exactly while the switch has taken effect, so a mismatch is a switch flipped before
// Spotify's settings were read. Reapplying an applied switch would undo a change made since in Settings > Playback.
void SGAutoMixReconcile(void) {
    BOOL on = SGFlag(SGKeyAutoMix, YES);
    if (on != ([NSUserDefaults.standardUserDefaults arrayForKey:SGKeyAutoMixSaved].count == 3)) SGAutoMixApply(on);
}

SGAutoMixStyle SGAutoMixCurrentStyle(void) {
    SGTransitionSettings s;
    if (SGFlag(SGKeyAutoMix, YES) && SGTransitionSettingsRead(&s)) return s.automix ? SGAutoMixBeatMatched : SGAutoMixCrossfade;
    return SGInt(SGKeyAutoMixStyle, SGAutoMixBeatMatched);
}

void SGAutoMixSetStyle(SGAutoMixStyle style) {
    SGSetInt(SGKeyAutoMixStyle, style);
    SGTransitionSettings s;
    if (SGFlag(SGKeyAutoMix, YES) && SGTransitionSettingsRead(&s)) applyStyle(style, s.milliseconds);
}

void SGAutoMixSetSeconds(NSInteger seconds) {
    SGTransitionSettings s;
    if (!SGTransitionSettingsRead(&s)) {
        SGLog(@"automix: Spotify's settings not read yet, %ld s not written", (long)seconds);
        return;
    }
    s.milliseconds = seconds * 1000;
    if (SGFlag(SGKeyAutoMix, YES)) s.crossfade = YES;
    SGTransitionSettingsWrite(s);
}

BOOL SGAutoMixAccountAllows(void) {
    if (SGHidden(SGKeyFakePremium)) return YES;
    NSString *type = [sg_productState stringForKey:@"type"];
    return !type || [type isEqualToString:@"premium"];
}

NSString *SGAutoMixSummary(void) {
    return SGFlag(SGKeyAutoMix, YES) ? @"On" : @"Off";
}

#pragma mark - the probe

static NSString *automixKeys(id track) {
    if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")]) return @"no track";
    NSDictionary *metadata = ((SPTPlayerTrack *)track).metadata;
    if (![metadata isKindOfClass:NSDictionary.class]) return @"no metadata";
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    for (NSString *key in [metadata.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (![key isKindOfClass:NSString.class] || !([key hasPrefix:@"automix."] || [key hasPrefix:@"md_"])) continue;
        NSString *value = [metadata[key] description];
        if (value.length > 160) value = [[value substringToIndex:160] stringByAppendingString:@"…"];
        [found addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
    }
    return [NSString stringWithFormat:@"%lu keys, {%@}", (unsigned long)metadata.count, [found componentsJoinedByString:@", "]];
}

static NSString *trackLine(id track) {
    if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")]) return @"none";
    SPTPlayerTrack *t = track;
    NSDictionary *metadata = t.metadata;
    return [NSString stringWithFormat:@"%@ \"%@\" album \"%@\" provider %@, %@", SGURIString(t.URI), t.trackTitle ?: metadata[@"title"],
            metadata[@"album_title"], t.provider, automixKeys(t)];
}

// The previous state, kept from every report so the line can say how much of the old track was left at the change:
// about the blend length when the core overlapped them, about 0 when it did not.
@interface SGAutoMixProbe : NSObject <SGPlayerStateObserver>
@end

@implementation SGAutoMixProbe {
    NSString *_uri;
    NSUInteger _metadataCount;
    SPTPlayerState *_last;
}

static NSUInteger metadataCount(id track) {
    if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")]) return 0;
    NSDictionary *metadata = ((SPTPlayerTrack *)track).metadata;
    return [metadata isKindOfClass:NSDictionary.class] ? metadata.count : 0;
}

- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (!SGFlag(SGKeyAutoMix, YES)) return;
    NSString *uri = SGURIString(state.track.URI);
    id next = state.future.firstObject;
    // Counted rather than formatted, since this runs on every report; a new count is metadata that came after its track.
    NSUInteger count = metadataCount(state.track) + metadataCount(next);
    if (uri && ![uri isEqualToString:_uri]) {
        SGTransitionSettings s;
        NSString *settings = SGTransitionSettingsRead(&s) ? describe(s) : @"not read yet";
        double left = 0;
        if (_last) {
            // Where the old track stood at this report's time, not at now, which comes later.
            double elapsed = [state.timestamp timeIntervalSinceDate:_last.timestamp] * (_last.isPaused ? 0 : _last.playbackSpeed);
            left = MAX(0, _last.duration - (_last.positionAsOfTimestamp + elapsed));
        }
        SGLog(@"automix probe: change, %.2f s of the last track left; context %@; now %@; next %@; Spotify %@", left,
              SGURIString(state.contextURI), trackLine(state.track), trackLine(next), settings);
    } else if (uri && count != _metadataCount) {
        SGLog(@"automix probe: update; now %@; next %@", trackLine(state.track), trackLine(next));
    }
    _uri = uri;
    _metadataCount = count;
    _last = state;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
}

@end

static void startProbe(void) {
    static SGAutoMixProbe *probe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        probe = [SGAutoMixProbe new];
        SGAddPlayerStateObserver(probe);
    });
}

#pragma mark - driver

#if SG_DRIVER
#import "Diagnostics/Diagnostics.h"
// automix: Spotify's three settings and the product state; --automix, --crossfade and --ms write Spotify's.
NSDictionary *SGAutoMixProbeCommand(NSDictionary *p, NSString **error) {
    __block NSDictionary *result;
    dispatch_sync(dispatch_get_main_queue(), ^{
        SGTransitionSettings s;
        if (!SGTransitionSettingsRead(&s)) return;
        if (p[@"automix"]) s.automix = [p[@"automix"] boolValue];
        if (p[@"crossfade"]) s.crossfade = [p[@"crossfade"] boolValue];
        if (p[@"ms"]) s.milliseconds = [p[@"ms"] integerValue];
        if (p[@"automix"] || p[@"crossfade"] || p[@"ms"]) SGTransitionSettingsWrite(s);
        SGTransitionSettingsRead(&s);
        id next = SGPlayerState().future.firstObject;
        result = @{
            @"automix" : @(s.automix), @"crossfade" : @(s.crossfade), @"ms" : @(s.milliseconds),
            @"type" : [sg_productState stringForKey:@"type"] ?: @"unknown",
            @"catalogue" : [sg_productState stringForKey:@"catalogue"] ?: @"unknown",
            @"switch" : @(SGFlag(SGKeyAutoMix, YES)), @"style" : @(SGAutoMixCurrentStyle()),
            @"saved" : [NSUserDefaults.standardUserDefaults arrayForKey:SGKeyAutoMixSaved] ?: @[],
            @"allows" : @(SGAutoMixAccountAllows()),
            // Every metadata key of the playing track and the next, to look for what a transition carries.
            @"now" : SGPlayerState().track.metadata ?: @{},
            @"next" : ([next isKindOfClass:NSClassFromString(@"SPTPlayerTrack")] ? ((SPTPlayerTrack *)next).metadata : nil) ?: @{},
        };
    });
    if (!result) *error = @"Spotify's settings are not read yet";
    return result;
}
#endif

#pragma mark - Progress Bar Advance Mix Zone Indicator

@interface SGMixSliderZoneOverlay : UIView
- (instancetype)initWithSlider:(UISlider *)slider;
- (void)refreshZone;
@end

@implementation SGMixSliderZoneOverlay {
    __weak UISlider *_slider;
    UIView *_zoneBar;
    CAGradientLayer *_zoneGrad;
    UIView *_startDot;
    UIView *_badge;
    UILabel *_badgeLabel;
    id _notifToken;
}

- (instancetype)initWithSlider:(UISlider *)slider {
    if (!(self = [super initWithFrame:slider.bounds])) return nil;
    _slider = slider;
    self.userInteractionEnabled = NO;
    self.clipsToBounds = NO;
    self.backgroundColor = UIColor.clearColor;

    _zoneBar = [UIView new];
    _zoneBar.layer.cornerRadius = 2.0;
    _zoneBar.layer.masksToBounds = YES;
    _zoneBar.userInteractionEnabled = NO;
    _zoneGrad = [CAGradientLayer layer];
    _zoneGrad.colors = @[
        (id)[UIColor colorWithRed:1.0 green:0.84 blue:0.40 alpha:0.95].CGColor,
        (id)[UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:0.98].CGColor,
    ];
    _zoneGrad.startPoint = CGPointMake(0, 0.5);
    _zoneGrad.endPoint = CGPointMake(1, 0.5);
    [_zoneBar.layer addSublayer:_zoneGrad];
    [self addSubview:_zoneBar];

    _startDot = [UIView new];
    _startDot.backgroundColor = UIColor.whiteColor;
    _startDot.layer.cornerRadius = 3.5;
    _startDot.layer.shadowColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0].CGColor;
    _startDot.layer.shadowOpacity = 0.9;
    _startDot.layer.shadowRadius = 4.0;
    _startDot.layer.shadowOffset = CGSizeZero;
    _startDot.userInteractionEnabled = NO;
    [self addSubview:_startDot];

    _badge = [UIView new];
    _badge.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.82];
    _badge.layer.cornerRadius = 7.0;
    _badge.layer.borderWidth = 0.8;
    _badge.layer.borderColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:0.65].CGColor;
    _badge.userInteractionEnabled = NO;
    [self addSubview:_badge];

    _badgeLabel = [UILabel new];
    _badgeLabel.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightBold];
    _badgeLabel.textColor = [UIColor colorWithRed:0.75 green:1.0 blue:0.82 alpha:1.0];
    _badgeLabel.textAlignment = NSTextAlignmentCenter;
    [_badge addSubview:_badgeLabel];

    __weak typeof(self) weakSelf = self;
    _notifToken = [[NSNotificationCenter defaultCenter] addObserverForName:SGAutoMixProgressBarDidUpdateNotification
                                                                    object:nil
                                                                     queue:NSOperationQueue.mainQueue
                                                                usingBlock:^(NSNotification *note) {
        [weakSelf refreshZone];
    }];
    return self;
}

- (void)dealloc {
    if (_notifToken) [[NSNotificationCenter defaultCenter] removeObserver:_notifToken];
}

- (void)refreshZone {
    UISlider *slider = _slider;
    if (!slider) return;
    SGAutoMixDSP *dsp = [SGAutoMixDSP sharedDSP];
    if (!SGFlag(SGKeyAutoMixStudio, YES) || !dsp.mixWindowAvailable || slider.bounds.size.width < 100.0) {
        self.hidden = YES;
        return;
    }

    self.hidden = NO;
    self.frame = slider.bounds;
    slider.clipsToBounds = NO;

    CGRect trackRect = [slider trackRectForBounds:slider.bounds];
    if (CGRectIsEmpty(trackRect) || trackRect.size.width < 60.0) {
        trackRect = CGRectMake(0, CGRectGetMidY(slider.bounds) - 2.0, slider.bounds.size.width, 4.0);
    }

    double frac = MAX(0.50, MIN(0.96, dsp.mixStartFraction));
    CGFloat startX = CGRectGetMinX(trackRect) + CGRectGetWidth(trackRect) * (CGFloat)frac;
    CGFloat endX = CGRectGetMaxX(trackRect);
    CGFloat midY = CGRectGetMidY(trackRect);

    _zoneBar.frame = CGRectMake(startX, midY - 2.0, MAX(6.0, endX - startX), 4.0);
    _zoneGrad.frame = _zoneBar.bounds;
    _startDot.frame = CGRectMake(startX - 3.5, midY - 3.5, 7.0, 7.0);

    NSInteger phase = dsp.mixZonePhase;
    if (phase == 2) {
        _badgeLabel.text = @"MIXING";
        _badgeLabel.textColor = [UIColor colorWithRed:0.12 green:0.95 blue:0.46 alpha:1.0];
        _badge.layer.borderColor = [UIColor colorWithRed:0.12 green:0.95 blue:0.46 alpha:0.95].CGColor;
        _zoneBar.alpha = 1.0;
        _badge.alpha = 1.0;
    } else if (phase == 1) {
        int sec = MAX(1, (int)ceil(dsp.remainingToMix));
        _badgeLabel.text = [NSString stringWithFormat:@"MIX %ds", sec];
        _badgeLabel.textColor = [UIColor colorWithRed:1.0 green:0.90 blue:0.50 alpha:1.0];
        _badge.layer.borderColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.40 alpha:0.90].CGColor;
        _zoneBar.alpha = 0.96;
        _badge.alpha = 1.0;
    } else {
        _badgeLabel.text = @"MIX";
        _badgeLabel.textColor = [UIColor colorWithWhite:0.92 alpha:0.92];
        _badge.layer.borderColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:0.55].CGColor;
        _zoneBar.alpha = 0.78;
        _badge.alpha = 0.85;
    }

    CGSize txtSz = [_badgeLabel sizeThatFits:CGSizeMake(120, 14)];
    CGFloat badgeW = ceil(txtSz.width) + 10.0;
    CGFloat badgeH = 14.0;
    CGFloat badgeX = round(startX - badgeW * 0.5);
    badgeX = MAX(CGRectGetMinX(trackRect), MIN(CGRectGetMaxX(trackRect) - badgeW, badgeX));
    CGFloat badgeY = round(midY - badgeH - 7.0);
    _badge.frame = CGRectMake(badgeX, badgeY, badgeW, badgeH);
    _badgeLabel.frame = _badge.bounds;
}

@end

static char kMixZoneOverlayKey;

%hook _TtCO17NowPlaying_ECMKit11ProgressBar6Slider
- (void)layoutSubviews {
    %orig;
    UISlider *slider = (UISlider *)self;
    if (slider.bounds.size.width < 100.0) return;
    SGMixSliderZoneOverlay *zone = objc_getAssociatedObject(slider, &kMixZoneOverlayKey);
    if (!zone) {
        zone = [[SGMixSliderZoneOverlay alloc] initWithSlider:slider];
        [slider addSubview:zone];
        objc_setAssociatedObject(slider, &kMixZoneOverlayKey, zone, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (zone.superview != slider) [slider addSubview:zone];
    [slider bringSubviewToFront:zone];
    [zone refreshZone];
}
%end

%ctor {
    %init;
    SGRequireClasses(@[@"SPTCoreProductState", @"_TtCO17NowPlaying_ECMKit11ProgressBar6Slider"]);
    if (SGFlag(SGKeyAutoMix, YES)) startProbe();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[SGAutoMixDSP sharedDSP] startLiveMonitoring];
    });
}
