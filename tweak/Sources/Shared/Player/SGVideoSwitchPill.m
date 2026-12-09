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
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.65];
        self.layer.cornerRadius = _padSized ? 19.0 : 17.0;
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
        _spinner.transform = CGAffineTransformMakeScale(0.68, 0.68);
        _spinner.color = UIColor.whiteColor;
        _spinner.hidesWhenStopped = YES;

        _label = [UILabel new];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.font = [UIFont systemFontOfSize:(_padSized ? 13.5 : 12.5) weight:UIFontWeightSemibold];
        _label.textColor = UIColor.whiteColor;
        _label.text = @"Switch to video";

        [self addSubview:_icon];
        [self addSubview:_spinner];
        [self addSubview:_label];

        CGFloat iconSz = _padSized ? 16.0 : 15.0;
        CGFloat leadPad = _padSized ? 13.0 : 11.0;
        CGFloat trailPad = _padSized ? 14.0 : 12.0;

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
    _label.font = [UIFont systemFontOfSize:(padSized ? 13.5 : 12.5) weight:UIFontWeightSemibold];
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIVisualEffectView *glass = SGGlassFor(self, &kPillGlassKey);
    glass.frame = self.bounds;
    SGShapeGlass(glass, self.bounds.size.height / 2.0, YES);
}

- (CGSize)intrinsicContentSize {
    [_label sizeToFit];
    CGFloat h = _padSized ? 38.0 : 34.0;
    CGFloat extra = _padSized ? 49.0 : 44.0;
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
    BOOL visible = [mgr isMVFeatureEnabled] && mgr.isVideoModeEnabled && mgr.currentVideoURL != nil;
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
    SGPlayFeedback(SGFeedbackTap);
    [[SGMVManager sharedManager] presentFullscreenMVFrom:SGTopController()];
}

@end

#pragma mark - SGDualCoverTransitionOverlay (IMG_0098 -> IMG_0099 -> IMG_0100)

@implementation SGDualCoverTransitionOverlay {
    CAGradientLayer *_glowLayer;
    UIView *_outShadow;
    UIView *_inShadow;
    UIImageView *_outCard;
    UIImageView *_inCard;
    BOOL _visible;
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
            (id)[UIColor colorWithRed:0.96 green:0.68 blue:0.32 alpha:0.26].CGColor,
            (id)[UIColor colorWithRed:0.32 green:0.42 blue:0.75 alpha:0.12].CGColor,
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

        [self addSubview:_outShadow];
        [self addSubview:_inShadow];
    }
    return self;
}

- (UIView *)makeShadowContainer {
    UIView *v = [UIView new];
    v.clipsToBounds = NO;
    v.layer.shadowColor = UIColor.blackColor.CGColor;
    v.layer.shadowOpacity = 0.42;
    v.layer.shadowRadius = 18;
    v.layer.shadowOffset = CGSizeMake(0, 10);
    return v;
}

- (UIImageView *)makeCoverCard {
    UIImageView *iv = [UIImageView new];
    iv.contentMode = UIViewContentModeScaleAspectFill;
    iv.layer.cornerRadius = 12;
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

- (void)layoutSubviews {
    [super layoutSubviews];
    _glowLayer.frame = CGRectInset(self.bounds, -32, -32);
}

- (void)positionShadow:(UIView *)shadow card:(UIImageView *)card center:(CGPoint)c side:(CGFloat)side radius:(CGFloat)rad alpha:(CGFloat)alpha {
    CGRect frame = CGRectMake(c.x - side * 0.5, c.y - side * 0.5, side, side);
    shadow.frame = frame;
    shadow.alpha = alpha;
    card.frame = shadow.bounds;
    card.layer.cornerRadius = rad;
    shadow.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:shadow.bounds cornerRadius:rad].CGPath;
}

- (void)updateWithProgress:(double)progress
             outgoingImage:(nullable UIImage *)outImg
             incomingImage:(nullable UIImage *)inImg
           isIncomingPhase:(BOOL)isIncomingPhase {
    if (!isIncomingPhase) {
        if (outImg) _outCard.image = outImg;
        if (inImg) _inCard.image = inImg;
    } else {
        // Track has switched: keep captured outgoing cover on the left, refresh incoming cover on the right!
        if (inImg) _inCard.image = inImg;
        else if (outImg) _inCard.image = outImg;
    }

    CGSize sz = self.bounds.size;
    if (sz.width < 40 || sz.height < 40) return;

    CGFloat W = sz.width;
    CGFloat H = sz.height;
    CGFloat fullSide = MIN(W, H);
    CGFloat midY = H * 0.5;
    CGFloat pairGap = MAX(10.0, fullSide * 0.036);
    CGFloat pairSide = (fullSide - pairGap) * 0.50;
    CGFloat leftSlotX = W * 0.50 - (pairSide + pairGap) * 0.50;
    CGFloat rightSlotX = W * 0.50 + (pairSide + pairGap) * 0.50;

    double p = SGClamp01(progress);

    CGFloat outSide, outX, outAlpha, outRad;
    CGFloat inSide, inX, inAlpha, inRad;

    if (p < 0.28) {
        // Stage 1 (IMG_0098): Outgoing shrinks & slides left; Incoming peeks in from right
        double u = SGSmoothstep(p / 0.28);
        outSide = SGLerp(fullSide, pairSide, u);
        outX = SGLerp(W * 0.50, leftSlotX, u);
        outAlpha = 1.0;
        outRad = SGLerp(14.0, 10.0, u);

        double uIn = SGSmoothstep((p - 0.04) / 0.24);
        inSide = SGLerp(pairSide * 0.86, pairSide, u);
        inX = SGLerp(W + pairSide * 0.42, rightSlotX, u);
        inAlpha = uIn;
        inRad = 10.0;
    } else if (p < 0.72) {
        // Stage 2 (IMG_0099): Both covers sit side-by-side cleanly merged at reduced scale
        outSide = pairSide;
        outX = leftSlotX;
        outAlpha = 1.0;
        outRad = 10.0;

        inSide = pairSide;
        inX = rightSlotX;
        inAlpha = 1.0;
        inRad = 10.0;
    } else {
        // Stage 3 (IMG_0100): Outgoing slides/fades left; Incoming expands smoothly from right slot to 100%
        double u = SGSmoothstep((p - 0.72) / 0.28);
        outSide = SGLerp(pairSide, pairSide * 0.74, u);
        outX = SGLerp(leftSlotX, -pairSide * 0.45, u);
        outAlpha = 1.0 - SGSmoothstep(u * 1.25);
        outRad = 10.0;

        inSide = SGLerp(pairSide, fullSide, u);
        inX = SGLerp(rightSlotX, W * 0.50, u);
        inAlpha = 1.0;
        inRad = SGLerp(10.0, 14.0, u);
    }

    // Bring expanding incoming cover above outgoing during Stage 3 zoom
    if (p >= 0.72) [self bringSubviewToFront:_inShadow];
    else [self bringSubviewToFront:_outShadow];

    [self positionShadow:_outShadow card:_outCard center:CGPointMake(outX, midY) side:outSide radius:outRad alpha:outAlpha];
    [self positionShadow:_inShadow card:_inCard center:CGPointMake(inX, midY) side:inSide radius:inRad alpha:inAlpha];
    _glowLayer.opacity = (float)(0.85 * sin(p * M_PI));

    if (!_visible) {
        _visible = YES;
        if (self.onVisibilityChanged) self.onVisibilityChanged(YES);
        [UIView animateWithDuration:0.22 animations:^{
            self.alpha = 1.0;
        }];
    }
}

- (void)hideAnimated:(BOOL)animated {
    if (!_visible && self.alpha <= 0.01) return;
    _visible = NO;
    if (self.onVisibilityChanged) self.onVisibilityChanged(NO);
    if (animated) {
        [UIView animateWithDuration:0.26 animations:^{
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
