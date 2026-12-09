#import "SGVideoSwitchPill.h"
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Haptics/Haptics.h"

static inline double SGLerp(double a, double b, double t) { return a + (b - a) * t; }
static inline double SGClamp01(double x) { return x < 0.0 ? 0.0 : (x > 1.0 ? 1.0 : x); }
static inline double SGSmoothstep(double t) { t = SGClamp01(t); return t * t * (3.0 - 2.0 * t); }

NSURL * _Nullable SGPlayerArtworkURLFromMetadata(NSDictionary * _Nullable metadata) {
    if (![metadata isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *field in @[@"image_xlarge_url", @"image_large_url", @"image_url"]) {
        id value = metadata[field];
        if (![value isKindOfClass:NSString.class] || ![(NSString *)value length]) continue;
        NSString *s = (NSString *)value;
        if ([s hasPrefix:@"https://"] || [s hasPrefix:@"http://"]) return [NSURL URLWithString:s];
        if ([s hasPrefix:@"spotify:image:"]) {
            NSString *imgID = [s substringFromIndex:14];
            return [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:imgID]];
        }
    }
    return nil;
}

#pragma mark - SGVideoSwitchPill

@implementation SGVideoSwitchPill {
    UIImageView *_icon;
    UILabel *_label;
    UIActivityIndicatorView *_spinner;
    id _mvObserver;
}

static char kPillGlassKey;

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        _padSized = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.68];
        self.layer.cornerRadius = _padSized ? 17.0 : 16.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.75;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        self.clipsToBounds = YES;
        self.exclusiveTouch = YES;

        _icon = [UIImageView new];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.tintColor = UIColor.whiteColor;

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.translatesAutoresizingMaskIntoConstraints = NO;
        _spinner.transform = CGAffineTransformMakeScale(0.66, 0.66);
        _spinner.color = UIColor.whiteColor;
        _spinner.hidesWhenStopped = YES;

        _label = [UILabel new];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.font = [UIFont systemFontOfSize:(_padSized ? 13.0 : 12.0) weight:UIFontWeightSemibold];
        _label.textColor = UIColor.whiteColor;
        _label.text = @"Switch to video";

        [self addSubview:_icon];
        [self addSubview:_spinner];
        [self addSubview:_label];

        CGFloat iconSz = _padSized ? 15.0 : 14.0;
        CGFloat leadPad = _padSized ? 12.0 : 10.0;
        CGFloat trailPad = _padSized ? 13.0 : 11.0;

        [NSLayoutConstraint activateConstraints:@[
            [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:leadPad],
            [_icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_icon.widthAnchor constraintEqualToConstant:iconSz],
            [_icon.heightAnchor constraintEqualToConstant:iconSz],

            [_spinner.centerXAnchor constraintEqualToAnchor:_icon.centerXAnchor],
            [_spinner.centerYAnchor constraintEqualToAnchor:_icon.centerYAnchor],

            [_label.leadingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:6],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-trailPad],
            [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];

        [self addTarget:self action:@selector(onTouchDown) forControlEvents:UIControlEventTouchDown];
        [self addTarget:self action:@selector(onTouchCancel) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self addTarget:self action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPress:)];
        hold.minimumPressDuration = 0.42;
        [self addGestureRecognizer:hold];

        __weak typeof(self) weakSelf = self;
        _mvObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:SGMVManagerStatusDidChangeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf refreshStateAnimated:YES];
            });
        }];
        [self refreshStateAnimated:NO];
    }
    return self;
}

- (void)dealloc {
    if (_mvObserver) [[NSNotificationCenter defaultCenter] removeObserver:_mvObserver];
}

- (void)setPadSized:(BOOL)padSized {
    if (_padSized == padSized) return;
    _padSized = padSized;
    _label.font = [UIFont systemFontOfSize:(padSized ? 13.0 : 12.0) weight:UIFontWeightSemibold];
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.height * 0.5;
    UIVisualEffectView *glass = SGGlassFor(self, &kPillGlassKey);
    glass.frame = self.bounds;
    SGShapeGlass(glass, self.bounds.size.height * 0.5, YES);
}

- (CGSize)intrinsicContentSize {
    [_label sizeToFit];
    CGFloat h = _padSized ? 34.0 : 32.0;
    CGFloat extra = _padSized ? 44.0 : 40.0;
    return CGSizeMake(extra + ceil(_label.bounds.size.width), h);
}

- (void)refreshStateAnimated:(BOOL)animated {
    SGMVManager *mgr = [SGMVManager sharedManager];
    BOOL videoOn = mgr.isVideoModeEnabled;
    SGMVLoadState state = mgr.loadState;

    NSString *text = @"Switch to video";
    NSString *sym = @"play.rectangle.fill";
    BOOL spinning = NO;
    CGFloat alpha = 1.0;

    if (videoOn) {
        text = @"Switch to audio";
        sym = @"music.note";
        alpha = 1.0;
    } else if (state == SGMVLoadStateSearching) {
        text = @"Finding MV";
        spinning = YES;
        alpha = 0.85;
    } else if (state == SGMVLoadStateUnavailable) {
        text = @"No MV found";
        sym = @"video.slash";
        alpha = 0.55;
    } else {
        text = @"Switch to video";
        sym = @"play.rectangle.fill";
        alpha = mgr.hasVideo ? 1.0 : 0.78;
    }

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:(_padSized ? 13 : 12) weight:UIImageSymbolWeightSemibold];
    UIImage *img = [UIImage systemImageNamed:sym withConfiguration:cfg];

    void (^apply)(void) = ^{
        self->_label.text = text;
        self->_icon.hidden = spinning;
        self->_icon.image = img;
        if (spinning) [self->_spinner startAnimating];
        else [self->_spinner stopAnimating];
        self.alpha = alpha;
        self.backgroundColor = videoOn
            ? [UIColor colorWithRed:0.12 green:0.55 blue:0.30 alpha:0.78]
            : [UIColor colorWithWhite:0.08 alpha:0.68];
        self.layer.borderColor = videoOn
            ? [UIColor colorWithRed:0.18 green:0.88 blue:0.45 alpha:0.55].CGColor
            : [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        [self invalidateIntrinsicContentSize];
        [self setNeedsLayout];
    };

    if (animated) {
        [UIView animateWithDuration:0.20 animations:apply];
    } else {
        apply();
    }
}

- (void)onTouchDown {
    [UIView animateWithDuration:0.12 animations:^{
        self.transform = CGAffineTransformMakeScale(0.94, 0.94);
    }];
}

- (void)onTouchCancel {
    [UIView animateWithDuration:0.16 animations:^{
        self.transform = CGAffineTransformIdentity;
    }];
}

- (void)onTap {
    [self onTouchCancel];
    SGMVManager *mgr = [SGMVManager sharedManager];
    if (!mgr.hasVideo && mgr.currentTrackTitle.length) {
        mgr.isVideoModeEnabled = YES;
        [mgr fetchMVForTrack:mgr.currentTrackTitle artist:mgr.currentArtistName ?: @"" completion:nil];
    } else {
        [mgr toggleVideoMode];
    }
    SGPlayFeedback(SGFeedbackGrab);
    [self refreshStateAnimated:YES];
}

- (void)onLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    SGPlayFeedback(SGFeedbackGrab);
    [[SGMVManager sharedManager] presentCandidatePickerFrom:SGTopController() sourceView:self];
}

@end

#pragma mark - SGVideoExpandButton

@implementation SGVideoExpandButton {
    UIImageView *_icon;
    id _mvObserver;
}

static char kExpandGlassKey;

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        _padSized = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.68];
        self.layer.borderWidth = 0.75;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        self.clipsToBounds = YES;
        self.exclusiveTouch = YES;

        _icon = [UIImageView new];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.tintColor = UIColor.whiteColor;
        _icon.image = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"
                              withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:(_padSized ? 14 : 13) weight:UIImageSymbolWeightSemibold]];
        [self addSubview:_icon];

        [NSLayoutConstraint activateConstraints:@[
            [_icon.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];

        [self addTarget:self action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];

        __weak typeof(self) weakSelf = self;
        _mvObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:SGMVManagerStatusDidChangeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf refreshStateAnimated:YES];
            });
        }];
        [self refreshStateAnimated:NO];
    }
    return self;
}

- (void)dealloc {
    if (_mvObserver) [[NSNotificationCenter defaultCenter] removeObserver:_mvObserver];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.height * 0.5;
    UIVisualEffectView *glass = SGGlassFor(self, &kExpandGlassKey);
    glass.frame = self.bounds;
    SGShapeGlass(glass, self.bounds.size.height * 0.5, YES);
}

- (CGSize)intrinsicContentSize {
    CGFloat d = _padSized ? 38.0 : 34.0;
    return CGSizeMake(d, d);
}

- (void)refreshStateAnimated:(BOOL)animated {
    SGMVManager *mgr = [SGMVManager sharedManager];
    BOOL visible = [mgr isMVFeatureEnabled] && mgr.isVideoModeEnabled && mgr.hasVideo;
    void (^apply)(void) = ^{
        self.alpha = visible ? 1.0 : 0.0;
        self.hidden = !visible;
    };
    if (animated && visible) {
        self.hidden = NO;
        [UIView animateWithDuration:0.20 animations:^{ self.alpha = 1.0; }];
    } else if (animated && !visible) {
        [UIView animateWithDuration:0.18 animations:^{ self.alpha = 0.0; } completion:^(BOOL fin) {
            if (!mgr.isVideoModeEnabled) self.hidden = YES;
        }];
    } else {
        apply();
    }
}

- (void)onTap {
    SGPlayFeedback(SGFeedbackToggle);
    [[SGMVManager sharedManager] presentFullscreenMVFrom:SGTopController()];
}

@end

#pragma mark - SGDualCoverTransitionOverlay (60/120 FPS GPU Transform Engine)

@implementation SGDualCoverTransitionOverlay {
    CAGradientLayer *_glowLayer;
    CALayer *_inRimLayer;
    UIView *_outShadow;
    UIView *_inShadow;
    UIImageView *_outCard;
    UIImageView *_inCard;
    CADisplayLink *_displayLink;
    CGFloat _laidOutBaseSide;
    BOOL _visible;
    BOOL _incomingPhaseReached;
    CFTimeInterval _phaseStartTime;
    NSTimeInterval _outPhaseDuration;
    NSTimeInterval _inPhaseDuration;
    double _incomingStartProgress;
    double _progress;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;
        self.alpha = 0.0;

        _glowLayer = [CAGradientLayer layer];
        _glowLayer.type = kCAGradientLayerRadial;
        _glowLayer.colors = @[
            (id)[UIColor colorWithRed:0.96 green:0.68 blue:0.32 alpha:0.28].CGColor,
            (id)[UIColor colorWithRed:0.32 green:0.42 blue:0.75 alpha:0.14].CGColor,
            (id)UIColor.clearColor.CGColor,
        ];
        _glowLayer.locations = @[@0.0, @0.55, @1.0];
        _glowLayer.startPoint = CGPointMake(0.5, 0.5);
        _glowLayer.endPoint = CGPointMake(1.0, 1.0);
        [self.layer addSublayer:_glowLayer];

        _outShadow = [self makeShadowContainer];
        _inShadow = [self makeShadowContainer];

        _outCard = [self makeCoverCard];
        _inCard = [self makeCoverCard];
        [_outShadow addSubview:_outCard];
        [_inShadow addSubview:_inCard];

        _inRimLayer = [CALayer layer];
        _inRimLayer.borderWidth = 2.0;
        _inRimLayer.borderColor = [UIColor colorWithRed:1.0 green:0.86 blue:0.55 alpha:0.72].CGColor;
        _inRimLayer.cornerRadius = 14.0;
        _inRimLayer.cornerCurve = kCACornerCurveContinuous;
        _inRimLayer.opacity = 0.0;
        [_inCard.layer addSublayer:_inRimLayer];

        [self addSubview:_outShadow];
        [self addSubview:_inShadow];
    }
    return self;
}

- (void)dealloc {
    [_displayLink invalidate];
    _displayLink = nil;
}

- (BOOL)isTransitioning {
    return _visible;
}

- (UIView *)makeShadowContainer {
    UIView *v = [UIView new];
    v.clipsToBounds = NO;
    v.layer.shadowColor = UIColor.blackColor.CGColor;
    v.layer.shadowOpacity = 0.44;
    v.layer.shadowRadius = 18;
    v.layer.shadowOffset = CGSizeMake(0, 10);
    return v;
}

- (UIImageView *)makeCoverCard {
    UIImageView *iv = [UIImageView new];
    iv.contentMode = UIViewContentModeScaleAspectFill;
    iv.layer.cornerRadius = 14;
    iv.layer.cornerCurve = kCACornerCurveContinuous;
    iv.clipsToBounds = YES;
    iv.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    return iv;
}

- (void)attachToHostView:(UIView *)hostView coverFrame:(CGRect)coverFrame {
    if (!hostView) return;
    if (self.superview != hostView) {
        [hostView addSubview:self];
    }
    if (!CGRectIsEmpty(coverFrame) && !CGRectEqualToRect(self.frame, coverFrame)) {
        self.frame = coverFrame;
    }
    [hostView bringSubviewToFront:self];
}

- (void)ensureStaticCardGeometry {
    CGSize sz = self.bounds.size;
    CGFloat baseSide = MIN(sz.width, sz.height);
    if (baseSide < 40.0) return;
    if (fabs(baseSide - _laidOutBaseSide) < 0.5) return;
    _laidOutBaseSide = baseSide;

    // Set bounds + shadowPath ONCE; all per-frame animation uses pure GPU transforms & alpha!
    CGRect cardBounds = CGRectMake(0, 0, baseSide, baseSide);
    CGPoint centerPt = CGPointMake(sz.width * 0.5, sz.height * 0.5);

    _outShadow.transform = CGAffineTransformIdentity;
    _outShadow.bounds = cardBounds;
    _outShadow.center = centerPt;
    _outCard.frame = cardBounds;
    _outShadow.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:cardBounds cornerRadius:14.0].CGPath;

    _inShadow.transform = CGAffineTransformIdentity;
    _inShadow.bounds = cardBounds;
    _inShadow.center = centerPt;
    _inCard.frame = cardBounds;
    _inRimLayer.frame = cardBounds;
    _inShadow.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:cardBounds cornerRadius:14.0].CGPath;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _glowLayer.frame = CGRectInset(self.bounds, -36, -36);
    [CATransaction commit];
    if (!_visible) [self ensureStaticCardGeometry];
}

- (void)applyTransformFrameAtProgress:(double)progress {
    [self ensureStaticCardGeometry];
    CGSize sz = self.bounds.size;
    CGFloat baseSide = _laidOutBaseSide;
    if (baseSide < 40.0 || sz.width < 40.0) return;

    CGFloat W = sz.width;
    CGFloat pairGap = MAX(10.0, baseSide * 0.036);
    CGFloat pairSide = (baseSide - pairGap) * 0.50;
    CGFloat pairScale = pairSide / baseSide;
    CGFloat dx = (pairSide + pairGap) * 0.50;

    double p = SGClamp01(progress);
    CGFloat outScale = 1.0, outTx = 0.0, outAlpha = 1.0;
    CGFloat inScale = pairScale, inTx = dx, inAlpha = 0.0;
    float rimOpacity = 0.0f;

    if (p < 0.26) {
        // Stage 1: Outgoing shrinks smoothly to left slot while Incoming glides in from right
        double u = SGSmoothstep(p / 0.26);
        outScale = SGLerp(1.0, pairScale, u);
        outTx = SGLerp(0.0, -dx, u);
        outAlpha = 1.0;

        double uIn = SGSmoothstep((p - 0.03) / 0.23);
        inScale = SGLerp(pairScale * 0.86, pairScale, uIn);
        inTx = SGLerp(W * 0.56, dx, uIn);
        inAlpha = uIn;
        rimOpacity = (float)(0.45 * uIn);
    } else if (p < 0.66) {
        // Stage 2 (IMG_0099): Both covers sit side-by-side cleanly with luminous incoming highlight
        outScale = pairScale;
        outTx = -dx;
        outAlpha = 1.0;

        inScale = pairScale;
        inTx = dx;
        inAlpha = 1.0;
        double holdU = (p - 0.26) / 0.40;
        rimOpacity = (float)(0.55 + 0.35 * sin(holdU * M_PI));
    } else {
        // Stage 3: Outgoing slides/fades left; Incoming expands smoothly directly to 100% centered cover!
        double u = SGSmoothstep((p - 0.66) / 0.34);
        outScale = SGLerp(pairScale, pairScale * 0.72, u);
        outTx = SGLerp(-dx, -W * 0.54, u);
        outAlpha = MAX(0.0, 1.0 - SGSmoothstep(u * 1.35));

        inScale = SGLerp(pairScale, 1.0, u);
        inTx = SGLerp(dx, 0.0, u);
        inAlpha = 1.0;
        rimOpacity = (float)(0.65 * (1.0 - u));
    }

    UIView *desiredTop = (p >= 0.66) ? _inShadow : _outShadow;
    if (self.subviews.lastObject != desiredTop) [self bringSubviewToFront:desiredTop];

    _outShadow.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(outScale, outScale),
                                                   CGAffineTransformMakeTranslation(outTx, 0.0));
    _outShadow.alpha = outAlpha;

    _inShadow.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(inScale, inScale),
                                                  CGAffineTransformMakeTranslation(inTx, 0.0));
    _inShadow.alpha = inAlpha;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _glowLayer.opacity = (float)(0.88 * sin(p * M_PI));
    _inRimLayer.opacity = rimOpacity;
    [CATransaction commit];
}

- (void)prepareWithOutgoingImage:(nullable UIImage *)outImg incomingImage:(nullable UIImage *)inImg {
    [self ensureStaticCardGeometry];
    if (outImg) _outCard.image = outImg;
    if (inImg) _inCard.image = inImg;
}

- (void)startTransitionWithDuration:(NSTimeInterval)duration
                      outgoingImage:(nullable UIImage *)outImg
                      incomingImage:(nullable UIImage *)inImg {
    if (outImg) _outCard.image = outImg;
    if (inImg) _inCard.image = inImg;

    _outPhaseDuration = MAX(2.0, duration);
    _inPhaseDuration = 0.72;
    _incomingPhaseReached = NO;
    _incomingStartProgress = 0.56;
    _progress = 0.0;
    _phaseStartTime = CACurrentMediaTime();

    [self ensureStaticCardGeometry];
    [self applyTransformFrameAtProgress:0.0];

    if (!_visible) {
        _visible = YES;
        self.alpha = 1.0;
        if (self.onVisibilityChanged) self.onVisibilityChanged(YES);
    }

    [_displayLink invalidate];
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
    if (@available(iOS 15.0, *)) {
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    }
    [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)advanceToIncomingPhaseWithImage:(nullable UIImage *)inImg {
    if (inImg) _inCard.image = inImg;
    if (!_visible) return;
    if (!_incomingPhaseReached) {
        _incomingPhaseReached = YES;
        _phaseStartTime = CACurrentMediaTime();
        _incomingStartProgress = MAX(0.62, _progress);
    }
}

- (void)onDisplayLink:(CADisplayLink *)link {
    if (!_visible) {
        [link invalidate];
        _displayLink = nil;
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (!_incomingPhaseReached) {
        double elapsed = now - _phaseStartTime;
        double splitDur = 0.55;
        double target;
        if (elapsed <= splitDur) {
            target = 0.28 * SGSmoothstep(elapsed / splitDur);
        } else {
            double holdSpan = MAX(1.0, _outPhaseDuration - splitDur);
            double holdU = SGClamp01((elapsed - splitDur) / holdSpan);
            target = 0.28 + 0.34 * holdU;
        }
        if (target > _progress) _progress = target;
        [self applyTransformFrameAtProgress:_progress];
    } else {
        double elapsed = now - _phaseStartTime;
        double u = SGClamp01(elapsed / MAX(0.25, _inPhaseDuration));
        double target = _incomingStartProgress + (1.0 - _incomingStartProgress) * u;
        if (target > _progress) _progress = target;
        [self applyTransformFrameAtProgress:_progress];
        if (u >= 1.0) {
            [_displayLink invalidate];
            _displayLink = nil;
            [self hideAnimated:YES];
        }
    }
}

- (void)updateWithProgress:(double)progress
             outgoingImage:(nullable UIImage *)outImg
             incomingImage:(nullable UIImage *)inImg
           isIncomingPhase:(BOOL)isIncomingPhase {
    if (!isIncomingPhase) {
        if (outImg) _outCard.image = outImg;
        if (inImg) _inCard.image = inImg;
    } else if (inImg) {
        _inCard.image = inImg;
    }

    if (!_visible) {
        _visible = YES;
        self.alpha = 1.0;
        if (self.onVisibilityChanged) self.onVisibilityChanged(YES);
    }
    _progress = SGClamp01(progress);
    [self applyTransformFrameAtProgress:_progress];
}

- (void)hideAnimated:(BOOL)animated {
    [_displayLink invalidate];
    _displayLink = nil;
    _incomingPhaseReached = NO;
    _progress = 0.0;
    if (!_visible && self.alpha <= 0.01) return;
    _visible = NO;
    if (self.onVisibilityChanged) self.onVisibilityChanged(NO);
    if (animated) {
        [UIView animateWithDuration:0.16 animations:^{
            self.alpha = 0.0;
        } completion:^(BOOL finished) {
            if (!self->_visible) {
                self->_outCard.image = nil;
                self->_inCard.image = nil;
            }
        }];
    } else {
        self.alpha = 0.0;
        _outCard.image = nil;
        _inCard.image = nil;
    }
}

@end
