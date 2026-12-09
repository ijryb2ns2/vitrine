#import "SGAutoMixEditorViewController.h"
#import "SGAutoMixAnalyzer.h"
#import "SGAutoMixDSP.h"
#import "SGDualWaveformView.h"
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SGVideoSwitchPill.h"
#import "Headers/SPTPlayer.h"

static NSString *SGFormatTimeMMSS(NSTimeInterval seconds) {
    NSInteger total = MAX(0, (NSInteger)llround(seconds));
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(total / 60), (long)(total % 60)];
}

@interface SGMixTrackMiniRow : UIView
- (void)configureWithTrack:(SGMixTrack *)track;
@end

@implementation SGMixTrackMiniRow {
    UIImageView *_art;
    UILabel *_title;
    UILabel *_artist;
    UILabel *_bpm;
    UILabel *_camelot;
    UILabel *_dur;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        _art = [UIImageView new];
        _art.translatesAutoresizingMaskIntoConstraints = NO;
        _art.contentMode = UIViewContentModeScaleAspectFill;
        _art.layer.cornerRadius = 6;
        _art.layer.cornerCurve = kCACornerCurveContinuous;
        _art.clipsToBounds = YES;
        _art.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];

        _title = [UILabel new];
        _title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        _title.textColor = UIColor.whiteColor;
        _title.lineBreakMode = NSLineBreakByTruncatingTail;

        _artist = [UILabel new];
        _artist.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        _artist.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
        _artist.lineBreakMode = NSLineBreakByTruncatingTail;

        UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _artist]];
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 1;
        textStack.translatesAutoresizingMaskIntoConstraints = NO;

        _bpm = [UILabel new];
        _bpm.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
        _bpm.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
        _bpm.translatesAutoresizingMaskIntoConstraints = NO;
        [_bpm setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _camelot = [UILabel new];
        _camelot.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightBold];
        _camelot.textColor = UIColor.blackColor;
        _camelot.textAlignment = NSTextAlignmentCenter;
        _camelot.layer.cornerRadius = 6;
        _camelot.clipsToBounds = YES;
        _camelot.translatesAutoresizingMaskIntoConstraints = NO;

        _dur = [UILabel new];
        _dur.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
        _dur.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
        _dur.translatesAutoresizingMaskIntoConstraints = NO;
        [_dur setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        [self addSubview:_art];
        [self addSubview:textStack];
        [self addSubview:_bpm];
        [self addSubview:_camelot];
        [self addSubview:_dur];

        [NSLayoutConstraint activateConstraints:@[
            [_art.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_art.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_art.widthAnchor constraintEqualToConstant:36],
            [_art.heightAnchor constraintEqualToConstant:36],

            [textStack.leadingAnchor constraintEqualToAnchor:_art.trailingAnchor constant:10],
            [textStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [textStack.trailingAnchor constraintLessThanOrEqualToAnchor:_bpm.leadingAnchor constant:-8],

            [_dur.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_dur.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

            [_camelot.trailingAnchor constraintEqualToAnchor:_dur.leadingAnchor constant:-8],
            [_camelot.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_camelot.widthAnchor constraintGreaterThanOrEqualToConstant:30],
            [_camelot.heightAnchor constraintEqualToConstant:20],

            [_bpm.trailingAnchor constraintEqualToAnchor:_camelot.leadingAnchor constant:-8],
            [_bpm.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}

- (void)configureWithTrack:(SGMixTrack *)track {
    _title.text = track.title.length ? track.title : @"Untitled";
    _artist.text = track.artist.length ? track.artist : @"Spotify";
    _bpm.text = [NSString stringWithFormat:@"%.0f BPM", track.bpm];
    _camelot.text = track.camelotKey ?: @"5A";
    _camelot.backgroundColor = [track camelotBadgeColor];
    _dur.text = SGFormatTimeMMSS(track.duration);
    if (track.artworkImage) {
        _art.image = track.artworkImage;
    } else if (track.artworkURL.length) {
        NSURL *u = [NSURL URLWithString:track.artworkURL];
        if (u) {
            __weak UIImageView *weakArt = _art;
            [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
                UIImage *img = data ? [UIImage imageWithData:data] : nil;
                if (img) dispatch_async(dispatch_get_main_queue(), ^{ weakArt.image = img; });
            }] resume];
        }
    }
}

@end

#pragma mark - SGAutoMixEditorViewController

@interface SGAutoMixEditorViewController ()
@property (nonatomic, strong, readwrite) SGMixTrack *outTrack;
@property (nonatomic, strong, readwrite) SGMixTrack *inTrack;
@property (nonatomic, strong, readwrite) SGMixRecipe *recipe;

@property (nonatomic, strong) SGMixTrackMiniRow *outRow;
@property (nonatomic, strong) SGMixTrackMiniRow *inRow;
@property (nonatomic, strong) SGMixOverviewBar *outOverview;
@property (nonatomic, strong) SGMixOverviewBar *inOverview;
@property (nonatomic, strong) SGDualWaveformView *dualWave;
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UIButton *barsButton;
@property (nonatomic, strong) UIActivityIndicatorView *previewSpinner;
@property (nonatomic, strong) NSMutableArray<UIButton *> *presetButtons;
@property (nonatomic, strong) NSMutableArray<UIView *> *paramRows;
@property (nonatomic, strong) NSMutableArray<UIButton *> *paramModeButtons;
@property (nonatomic, strong) UILabel *beatHintLabel;
@end

@implementation SGAutoMixEditorViewController

- (instancetype)initWithOutTrack:(SGMixTrack *)outTrack
                         inTrack:(SGMixTrack *)inTrack
                          recipe:(nullable SGMixRecipe *)recipe {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _outTrack = outTrack;
        _inTrack = inTrack;
        _recipe = recipe ? [recipe copy] : [[SGMixStore sharedStore] recipeFromTrack:outTrack toTrack:inTrack];
        _presetButtons = [NSMutableArray array];
        _paramRows = [NSMutableArray array];
        _paramModeButtons = [NSMutableArray array];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.06 blue:0.07 alpha:1.0];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    [self buildInterface];
    [self refreshAllControls];

    // Ensure both tracks are analyzed with full 3-band waveforms
    __weak typeof(self) weakSelf = self;
    if (!self.outTrack.analyzed || self.outTrack.waveformBins.length == 0) {
        [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTrack:self.outTrack completion:^(SGMixTrack *updated) {
            weakSelf.outTrack = updated;
            [weakSelf.outRow configureWithTrack:updated];
            weakSelf.outOverview.track = updated;
            weakSelf.dualWave.outTrack = updated;
        }];
    }
    if (!self.inTrack.analyzed || self.inTrack.waveformBins.length == 0) {
        [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTrack:self.inTrack completion:^(SGMixTrack *updated) {
            weakSelf.inTrack = updated;
            [weakSelf.inRow configureWithTrack:updated];
            weakSelf.inOverview.track = updated;
            weakSelf.dualWave.inTrack = updated;
        }];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [[SGAutoMixDSP sharedDSP] stopPreview];
}

- (void)buildInterface {
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.showsVerticalScrollIndicator = NO;
    [self.view addSubview:scroll];

    UIView *content = [UIView new];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];

    // Centered container up to 680pt wide for clean iPad presentation, edge-to-edge on iPhone
    NSLayoutConstraint *maxWidth = [content.widthAnchor constraintLessThanOrEqualToConstant:680];
    NSLayoutConstraint *fullWidth = [content.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32];
    fullWidth.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [content.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:8],
        [content.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [content.centerXAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerXAnchor],
        maxWidth,
        fullWidth,
    ]];

    // 1. Top Header Bar
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setImage:[UIImage systemImageNamed:@"chevron.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    closeBtn.tintColor = UIColor.whiteColor;
    [closeBtn addTarget:self action:@selector(didTapClose) forControlEvents:UIControlEventTouchUpInside];

    UILabel *betaBadge = [UILabel new];
    betaBadge.text = @"  Beta  ";
    betaBadge.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    betaBadge.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    betaBadge.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
    betaBadge.layer.cornerRadius = 9;
    betaBadge.clipsToBounds = YES;

    UIButton *moreBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [moreBtn setImage:[UIImage systemImageNamed:@"ellipsis" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]] forState:UIControlStateNormal];
    moreBtn.tintColor = UIColor.whiteColor;
    moreBtn.showsMenuAsPrimaryAction = YES;
    moreBtn.menu = [self buildMoreMenu];

    UIButtonConfiguration *saveCfg = [UIButtonConfiguration plainButtonConfiguration];
    saveCfg.title = @"Save";
    saveCfg.baseForegroundColor = UIColor.blackColor;
    saveCfg.background.backgroundColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
    saveCfg.background.cornerRadius = 15;
    saveCfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 16, 6, 16);
    saveCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
        NSMutableDictionary *d = [attrs mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
        return d;
    };
    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    saveBtn.configuration = saveCfg;
    [saveBtn addTarget:self action:@selector(didTapSave) forControlEvents:UIControlEventTouchUpInside];

    UIView *spacer = [UIView new];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *topBar = [[UIStackView alloc] initWithArrangedSubviews:@[closeBtn, betaBadge, spacer, moreBtn, saveBtn]];
    topBar.axis = UILayoutConstraintAxisHorizontal;
    topBar.alignment = UIStackViewAlignmentCenter;
    topBar.spacing = 12;
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:topBar];

    // 2. Outgoing Track Row + Overview Bar
    self.outRow = [SGMixTrackMiniRow new];
    self.outRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.outRow configureWithTrack:self.outTrack];
    [content addSubview:self.outRow];

    self.outOverview = [SGMixOverviewBar new];
    self.outOverview.translatesAutoresizingMaskIntoConstraints = NO;
    self.outOverview.track = self.outTrack;
    __weak typeof(self) weakSelf = self;
    self.outOverview.onWindowMoved = ^(NSTimeInterval newStart) {
        weakSelf.recipe.outStartTime = newStart;
        [weakSelf.dualWave setNeedsDisplay];
    };
    [content addSubview:self.outOverview];

    // 3. Dual Waveform Stage + Overlay Controls
    self.dualWave = [SGDualWaveformView new];
    self.dualWave.translatesAutoresizingMaskIntoConstraints = NO;
    self.dualWave.outTrack = self.outTrack;
    self.dualWave.inTrack = self.inTrack;
    self.dualWave.recipe = self.recipe;
    self.dualWave.onRecipeChanged = ^(SGMixRecipe *r) {
        [weakSelf refreshAllControls];
    };
    [content addSubview:self.dualWave];

    // Overlay Nudge `<` `>`, Center Play `[▶]`, and Bars `[ 4 bars ⌄ ]`
    UIButton *nudgeLeft = [self glassCircleButtonWithSymbol:@"chevron.left" size:28 action:@selector(didTapNudgeLeft)];
    UIButton *nudgeRight = [self glassCircleButtonWithSymbol:@"chevron.right" size:28 action:@selector(didTapNudgeRight)];

    self.playButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.playButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.playButton.backgroundColor = [UIColor colorWithWhite:0.22 alpha:0.86];
    self.playButton.layer.cornerRadius = 20;
    self.playButton.layer.cornerCurve = kCACornerCurveContinuous;
    self.playButton.layer.borderWidth = 1.0;
    self.playButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    self.playButton.tintColor = UIColor.whiteColor;
    [self.playButton setImage:[UIImage systemImageNamed:@"play.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    [self.playButton addTarget:self action:@selector(didTapPlayPreview) forControlEvents:UIControlEventTouchUpInside];

    self.previewSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.previewSpinner.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewSpinner.color = UIColor.whiteColor;
    self.previewSpinner.hidesWhenStopped = YES;
    [self.playButton addSubview:self.previewSpinner];

    UIButtonConfiguration *barsCfg = [UIButtonConfiguration plainButtonConfiguration];
    barsCfg.baseForegroundColor = UIColor.whiteColor;
    barsCfg.background.backgroundColor = [UIColor colorWithWhite:0.16 alpha:0.90];
    barsCfg.background.cornerRadius = 14;
    barsCfg.background.strokeWidth = 0.8;
    barsCfg.background.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    barsCfg.contentInsets = NSDirectionalEdgeInsetsMake(5, 11, 5, 11);
    barsCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
        NSMutableDictionary *d = [attrs mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        return d;
    };
    self.barsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.barsButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.barsButton.configuration = barsCfg;
    self.barsButton.showsMenuAsPrimaryAction = YES;
    self.barsButton.menu = [self buildBarsMenu];

    [self.dualWave addSubview:nudgeLeft];
    [self.dualWave addSubview:nudgeRight];
    [self.dualWave addSubview:self.playButton];
    [self.dualWave addSubview:self.barsButton];

    self.beatHintLabel = [UILabel new];
    self.beatHintLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.beatHintLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    self.beatHintLabel.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    self.beatHintLabel.text = @"Drag waveform to align beats • Tap a parameter below to edit curve";
    self.beatHintLabel.textAlignment = NSTextAlignmentCenter;
    [content addSubview:self.beatHintLabel];

    // 4. Bottom Overview Bar + Incoming Track Row
    self.inOverview = [SGMixOverviewBar new];
    self.inOverview.translatesAutoresizingMaskIntoConstraints = NO;
    self.inOverview.track = self.inTrack;
    self.inOverview.onWindowMoved = ^(NSTimeInterval newStart) {
        weakSelf.recipe.inStartTime = newStart;
        [weakSelf.dualWave setNeedsDisplay];
    };
    [content addSubview:self.inOverview];

    self.inRow = [SGMixTrackMiniRow new];
    self.inRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.inRow configureWithTrack:self.inTrack];
    [content addSubview:self.inRow];

    // 5. Presets Strip
    UILabel *presetsTitle = [UILabel new];
    presetsTitle.text = @"Presets";
    presetsTitle.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
    presetsTitle.textColor = UIColor.whiteColor;
    presetsTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:presetsTitle];

    UIScrollView *presetScroll = [UIScrollView new];
    presetScroll.translatesAutoresizingMaskIntoConstraints = NO;
    presetScroll.showsHorizontalScrollIndicator = NO;
    UIStackView *presetStack = [UIStackView new];
    presetStack.axis = UILayoutConstraintAxisHorizontal;
    presetStack.spacing = 8;
    presetStack.translatesAutoresizingMaskIntoConstraints = NO;
    [presetScroll addSubview:presetStack];
    [content addSubview:presetScroll];

    NSArray<NSNumber *> *presetOrder = @[@(SGMixPresetCustom), @(SGMixPresetAuto), @(SGMixPresetFade), @(SGMixPresetRise), @(SGMixPresetBlend)];
    for (NSNumber *pNum in presetOrder) {
        SGMixPreset p = (SGMixPreset)pNum.integerValue;
        NSString *title = (p == SGMixPresetAuto) ? @"✨ Auto" : [SGMixRecipe nameForPreset:p];
        UIButtonConfiguration *pCfg = [UIButtonConfiguration plainButtonConfiguration];
        pCfg.title = title;
        pCfg.baseForegroundColor = UIColor.whiteColor;
        pCfg.background.cornerRadius = 17;
        pCfg.contentInsets = NSDirectionalEdgeInsetsMake(7, 15, 7, 15);
        pCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
            NSMutableDictionary *d = [attrs mutableCopy];
            d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return d;
        };
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = p;
        btn.configuration = pCfg;
        [btn addTarget:self action:@selector(didTapPreset:) forControlEvents:UIControlEventTouchUpInside];
        [presetStack addArrangedSubview:btn];
        [self.presetButtons addObject:btn];
    }

    // 6. 4 Parameter Rows inside a sleek rounded card (Volume, EQ, Filter, Effects)
    UIView *paramContainer = [UIView new];
    paramContainer.translatesAutoresizingMaskIntoConstraints = NO;
    paramContainer.backgroundColor = [UIColor colorWithWhite:0.11 alpha:1.0];
    paramContainer.layer.cornerRadius = 14;
    paramContainer.layer.cornerCurve = kCACornerCurveContinuous;
    paramContainer.clipsToBounds = YES;
    [content addSubview:paramContainer];

    UIStackView *paramStack = [UIStackView new];
    paramStack.axis = UILayoutConstraintAxisVertical;
    paramStack.spacing = 0;
    paramStack.translatesAutoresizingMaskIntoConstraints = NO;
    [paramContainer addSubview:paramStack];

    [NSLayoutConstraint activateConstraints:@[
        [paramStack.topAnchor constraintEqualToAnchor:paramContainer.topAnchor],
        [paramStack.bottomAnchor constraintEqualToAnchor:paramContainer.bottomAnchor],
        [paramStack.leadingAnchor constraintEqualToAnchor:paramContainer.leadingAnchor],
        [paramStack.trailingAnchor constraintEqualToAnchor:paramContainer.trailingAnchor],
    ]];

    NSArray<NSString *> *paramTitles = @[@"Volume", @"EQ", @"Filter", @"Effects"];
    for (NSInteger i = 0; i < 4; i++) {
        SGMixParamKind kind = (SGMixParamKind)i;
        UIView *card = [UIView new];
        card.tag = i;
        card.backgroundColor = UIColor.clearColor;
        card.translatesAutoresizingMaskIntoConstraints = NO;

        UITapGestureRecognizer *rowTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(didTapParamRow:)];
        [card addGestureRecognizer:rowTap];

        UIView *bar = [UIView new];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        bar.backgroundColor = [SGMixRecipe colorForParam:kind];
        bar.layer.cornerRadius = 2;

        UILabel *lbl = [UILabel new];
        lbl.translatesAutoresizingMaskIntoConstraints = NO;
        lbl.text = paramTitles[(NSUInteger)i];
        lbl.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        lbl.textColor = UIColor.whiteColor;

        UIButtonConfiguration *mCfg = [UIButtonConfiguration plainButtonConfiguration];
        mCfg.baseForegroundColor = UIColor.whiteColor;
        mCfg.background.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
        mCfg.background.cornerRadius = 14;
        mCfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 12, 6, 12);
        mCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
            NSMutableDictionary *d = [attrs mutableCopy];
            d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return d;
        };
        UIButton *modeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        modeBtn.translatesAutoresizingMaskIntoConstraints = NO;
        modeBtn.tag = i;
        modeBtn.configuration = mCfg;
        modeBtn.showsMenuAsPrimaryAction = YES;
        modeBtn.menu = [self buildModeMenuForParam:kind];

        [card addSubview:bar];
        [card addSubview:lbl];
        [card addSubview:modeBtn];

        [NSLayoutConstraint activateConstraints:@[
            [card.heightAnchor constraintEqualToConstant:52],
            [bar.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
            [bar.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [bar.widthAnchor constraintEqualToConstant:3.5],
            [bar.heightAnchor constraintEqualToConstant:22],

            [lbl.leadingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:12],
            [lbl.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],

            [modeBtn.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
            [modeBtn.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        ]];

        if (i < 3) {
            UIView *sep = [UIView new];
            sep.translatesAutoresizingMaskIntoConstraints = NO;
            sep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
            [card addSubview:sep];
            [NSLayoutConstraint activateConstraints:@[
                [sep.leadingAnchor constraintEqualToAnchor:lbl.leadingAnchor],
                [sep.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
                [sep.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
                [sep.heightAnchor constraintEqualToConstant:0.5],
            ]];
        }

        [paramStack addArrangedSubview:card];
        [self.paramRows addObject:card];
        [self.paramModeButtons addObject:modeBtn];
    }

    BOOL isPad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    CGFloat waveHeight = isPad ? 256.0 : 212.0;

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:content.topAnchor],
        [topBar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [topBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [topBar.heightAnchor constraintEqualToConstant:40],

        [self.outRow.topAnchor constraintEqualToAnchor:topBar.bottomAnchor constant:8],
        [self.outRow.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.outRow.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [self.outRow.heightAnchor constraintEqualToConstant:42],

        [self.outOverview.topAnchor constraintEqualToAnchor:self.outRow.bottomAnchor constant:8],
        [self.outOverview.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.outOverview.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [self.outOverview.heightAnchor constraintEqualToConstant:28],

        [self.dualWave.topAnchor constraintEqualToAnchor:self.outOverview.bottomAnchor constant:8],
        [self.dualWave.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.dualWave.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [self.dualWave.heightAnchor constraintEqualToConstant:waveHeight],

        [nudgeLeft.leadingAnchor constraintEqualToAnchor:self.dualWave.leadingAnchor constant:10],
        [nudgeLeft.centerYAnchor constraintEqualToAnchor:self.dualWave.centerYAnchor],
        [nudgeRight.leadingAnchor constraintEqualToAnchor:nudgeLeft.trailingAnchor constant:6],
        [nudgeRight.centerYAnchor constraintEqualToAnchor:self.dualWave.centerYAnchor],

        [self.playButton.centerXAnchor constraintEqualToAnchor:self.dualWave.centerXAnchor],
        [self.playButton.centerYAnchor constraintEqualToAnchor:self.dualWave.centerYAnchor],
        [self.playButton.widthAnchor constraintEqualToConstant:56],
        [self.playButton.heightAnchor constraintEqualToConstant:40],
        [self.previewSpinner.centerXAnchor constraintEqualToAnchor:self.playButton.centerXAnchor],
        [self.previewSpinner.centerYAnchor constraintEqualToAnchor:self.playButton.centerYAnchor],

        [self.barsButton.trailingAnchor constraintEqualToAnchor:self.dualWave.trailingAnchor constant:-10],
        [self.barsButton.bottomAnchor constraintEqualToAnchor:self.dualWave.bottomAnchor constant:-10],

        [self.beatHintLabel.topAnchor constraintEqualToAnchor:self.dualWave.bottomAnchor constant:4],
        [self.beatHintLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.beatHintLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],

        [self.inOverview.topAnchor constraintEqualToAnchor:self.beatHintLabel.bottomAnchor constant:6],
        [self.inOverview.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.inOverview.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [self.inOverview.heightAnchor constraintEqualToConstant:28],

        [self.inRow.topAnchor constraintEqualToAnchor:self.inOverview.bottomAnchor constant:8],
        [self.inRow.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.inRow.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [self.inRow.heightAnchor constraintEqualToConstant:42],

        [presetsTitle.topAnchor constraintEqualToAnchor:self.inRow.bottomAnchor constant:14],
        [presetsTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],

        [presetScroll.topAnchor constraintEqualToAnchor:presetsTitle.bottomAnchor constant:10],
        [presetScroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [presetScroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [presetScroll.heightAnchor constraintEqualToConstant:38],

        [presetStack.topAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.topAnchor],
        [presetStack.bottomAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.bottomAnchor],
        [presetStack.leadingAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.leadingAnchor],
        [presetStack.trailingAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.trailingAnchor],

        [paramContainer.topAnchor constraintEqualToAnchor:presetScroll.bottomAnchor constant:14],
        [paramContainer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [paramContainer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [paramContainer.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
    ]];
}

- (UIButton *)glassCircleButtonWithSymbol:(NSString *)sym size:(CGFloat)sz action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.backgroundColor = [UIColor colorWithWhite:0.16 alpha:0.90];
    b.layer.cornerRadius = sz / 2.0;
    b.tintColor = UIColor.whiteColor;
    [b setImage:[UIImage systemImageNamed:sym withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [b.widthAnchor constraintEqualToConstant:sz].active = YES;
    [b.heightAnchor constraintEqualToConstant:sz].active = YES;
    return b;
}

#pragma mark - Menus & Refresh

- (UIMenu *)buildBarsMenu {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    for (NSNumber *barNum in @[@2, @4, @8, @16]) {
        NSInteger b = barNum.integerValue;
        UIAction *a = [UIAction actionWithTitle:[NSString stringWithFormat:@"%ld bars", (long)b]
                                          image:nil
                                     identifier:nil
                                        handler:^(__kindof UIAction *action) {
            weakSelf.recipe.bars = b;
            [weakSelf refreshAllControls];
        }];
        a.state = (self.recipe.bars == b) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:a];
    }
    return [UIMenu menuWithTitle:@"Transition Length" children:actions];
}

- (UIMenu *)buildModeMenuForParam:(SGMixParamKind)kind {
    __weak typeof(self) weakSelf = self;
    NSArray<NSString *> *modes = [SGMixRecipe modeNamesForParam:kind];
    SGMixEnvelope *env = [self.recipe envelopeForParam:kind];
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    for (NSString *mode in modes) {
        UIAction *a = [UIAction actionWithTitle:mode image:nil identifier:nil handler:^(__kindof UIAction *action) {
            [weakSelf.recipe applyModeName:mode forParam:kind];
            if ([mode isEqualToString:@"Custom"]) {
                weakSelf.dualWave.selectedParam = kind;
                weakSelf.dualWave.showNodesForSelectedParam = YES;
            }
            weakSelf.recipe.preset = SGMixPresetCustom;
            [weakSelf refreshAllControls];
        }];
        a.state = [env.modeName isEqualToString:mode] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:a];
    }
    return [UIMenu menuWithTitle:@"Curve Shape" children:actions];
}

- (UIMenu *)buildMoreMenu {
    __weak typeof(self) weakSelf = self;
    UIAction *editCurves = [UIAction actionWithTitle:self.dualWave.showNodesForSelectedParam ? @"Hide curve handles" : @"Show curve handles"
                                               image:[UIImage systemImageNamed:@"slider.horizontal.3"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
        weakSelf.dualWave.showNodesForSelectedParam = !weakSelf.dualWave.showNodesForSelectedParam;
        [weakSelf refreshAllControls];
    }];
    UIAction *reset = [UIAction actionWithTitle:@"Reset to Auto"
                                          image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
                                     identifier:nil
                                        handler:^(__kindof UIAction *action) {
        weakSelf.recipe = [SGMixRecipe defaultRecipeFrom:weakSelf.outTrack to:weakSelf.inTrack];
        weakSelf.dualWave.recipe = weakSelf.recipe;
        [weakSelf refreshAllControls];
    }];
    return [UIMenu menuWithTitle:@"" children:@[editCurves, reset]];
}

- (void)refreshAllControls {
    NSTimeInterval dur = [self.recipe transitionDurationForOutBPM:self.outTrack.bpm inBPM:self.inTrack.bpm];
    self.outOverview.windowDuration = dur;
    self.outOverview.windowStart = self.recipe.outStartTime;
    self.inOverview.windowDuration = dur;
    self.inOverview.windowStart = MAX(0.0, self.recipe.inStartTime + self.recipe.beatOffsetSeconds);

    UIButtonConfiguration *barsCfg = self.barsButton.configuration;
    barsCfg.title = [NSString stringWithFormat:@"%ld bars ⌄", (long)self.recipe.bars];
    self.barsButton.configuration = barsCfg;
    self.barsButton.menu = [self buildBarsMenu];

    for (UIButton *b in self.presetButtons) {
        BOOL sel = (b.tag == self.recipe.preset);
        UIButtonConfiguration *pCfg = b.configuration;
        pCfg.background.backgroundColor = sel ? UIColor.whiteColor : [UIColor colorWithWhite:0.15 alpha:1.0];
        pCfg.baseForegroundColor = sel ? UIColor.blackColor : UIColor.whiteColor;
        pCfg.background.strokeWidth = 0.0;
        pCfg.background.strokeColor = UIColor.clearColor;
        b.configuration = pCfg;
    }

    for (NSInteger i = 0; i < 4; i++) {
        SGMixParamKind kind = (SGMixParamKind)i;
        SGMixEnvelope *env = [self.recipe envelopeForParam:kind];
        UIButton *btn = self.paramModeButtons[(NSUInteger)i];
        UIButtonConfiguration *mCfg = btn.configuration;
        mCfg.title = [NSString stringWithFormat:@"%@ ⌄", env.modeName];
        btn.configuration = mCfg;
        btn.menu = [self buildModeMenuForParam:kind];

        UIView *card = self.paramRows[(NSUInteger)i];
        BOOL activeEdit = self.dualWave.showNodesForSelectedParam && self.dualWave.selectedParam == kind;
        card.backgroundColor = activeEdit ? [UIColor colorWithWhite:0.17 alpha:1.0] : UIColor.clearColor;
    }

    [self.dualWave setNeedsDisplay];
}

#pragma mark - Actions

- (void)didTapClose {
    [[SGAutoMixDSP sharedDSP] stopPreview];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didTapSave {
    [[SGAutoMixDSP sharedDSP] stopPreview];
    [[SGMixStore sharedStore] saveRecipe:self.recipe];
    [[NSNotificationCenter defaultCenter] postNotificationName:SGMixPlaylistStateDidChangeNotification object:nil];
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onSave) self.onSave(self.recipe);
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didTapPreset:(UIButton *)sender {
    [self.recipe applyPreset:(SGMixPreset)sender.tag outTrack:self.outTrack inTrack:self.inTrack];
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshAllControls];
}

- (void)didTapParamRow:(UITapGestureRecognizer *)tap {
    SGMixParamKind kind = (SGMixParamKind)tap.view.tag;
    if (self.dualWave.showNodesForSelectedParam && self.dualWave.selectedParam == kind) {
        self.dualWave.showNodesForSelectedParam = NO;
    } else {
        self.dualWave.selectedParam = kind;
        self.dualWave.showNodesForSelectedParam = YES;
    }
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshAllControls];
}

- (void)didTapNudgeLeft {
    self.recipe.beatOffsetSeconds = MAX(-8.0, self.recipe.beatOffsetSeconds - 0.10);
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshAllControls];
}

- (void)didTapNudgeRight {
    self.recipe.beatOffsetSeconds = MIN(8.0, self.recipe.beatOffsetSeconds + 0.10);
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshAllControls];
}

- (void)didTapPlayPreview {
    SGAutoMixDSP *dsp = [SGAutoMixDSP sharedDSP];
    if (dsp.isPreviewPlaying) {
        [dsp stopPreview];
        self.dualWave.playheadProgress = -1.0;
        [self.playButton setImage:[UIImage systemImageNamed:@"play.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
        return;
    }

    // Pause Spotify during dual-deck transition preview so sounds don't clash
    id<SPTPlayer> player = SGPlayer();
    if (player && !SGPlayerState().isPaused) [player pause:nil];

    [self.playButton setImage:nil forState:UIControlStateNormal];
    [self.previewSpinner startAnimating];

    NSTimeInterval dur = [self.recipe transitionDurationForOutBPM:self.outTrack.bpm inBPM:self.inTrack.bpm];
    __weak typeof(self) weakSelf = self;

    dispatch_group_t grp = dispatch_group_create();
    __block SGMixPCMBuffer *outBuf = nil, *inBuf = nil;

    dispatch_group_enter(grp);
    [[SGAutoMixAnalyzer sharedAnalyzer] loadPreviewPCMForTrack:self.outTrack
                                                     startTime:self.recipe.outStartTime
                                                      duration:dur
                                                    completion:^(SGMixPCMBuffer *buf) {
        outBuf = buf;
        dispatch_group_leave(grp);
    }];

    dispatch_group_enter(grp);
    [[SGAutoMixAnalyzer sharedAnalyzer] loadPreviewPCMForTrack:self.inTrack
                                                     startTime:MAX(0.0, self.recipe.inStartTime + self.recipe.beatOffsetSeconds)
                                                      duration:dur
                                                    completion:^(SGMixPCMBuffer *buf) {
        inBuf = buf;
        dispatch_group_leave(grp);
    }];

    dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
        typeof(self) s = weakSelf;
        if (!s) return;
        [s.previewSpinner stopAnimating];
        [s.playButton setImage:[UIImage systemImageNamed:@"stop.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];

        [dsp startPreviewWithRecipe:s.recipe
                           outTrack:s.outTrack
                            inTrack:s.inTrack
                             outPCM:outBuf
                              inPCM:inBuf
                           progress:^(double progress) {
            weakSelf.dualWave.playheadProgress = progress;
        } completion:^{
            weakSelf.dualWave.playheadProgress = -1.0;
            [weakSelf.playButton setImage:[UIImage systemImageNamed:@"play.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
        }];
    });
}

@end

static SPTPlayerTrack * _Nullable SGValidNextTrackFromState(SPTPlayerState *state) {
    Class trackCls = NSClassFromString(@"SPTPlayerTrack");
    if (!trackCls) return nil;
    for (id obj in state.future) {
        if (![obj isKindOfClass:trackCls]) continue;
        SPTPlayerTrack *t = (SPTPlayerTrack *)obj;
        NSString *uri = SGURIString(t.URI);
        if ([uri hasPrefix:@"spotify:ad"] || [t.provider isEqualToString:@"ad"] || !t.trackTitle.length) continue;
        return t;
    }
    return nil;
}

static SGMixTrack *SGModelFromPlayerTrack(SPTPlayerTrack *t, double durHint) {
    NSString *uri = SGURIString(t.URI) ?: t.trackTitle ?: @"";
    SGMixTrack *cached = [[SGMixStore sharedStore] cachedTrackForID:uri]
        ?: [[SGMixStore sharedStore] cachedTrackForTitle:t.trackTitle ?: @"" artist:t.artistName ?: @""];
    if (cached) {
        if (durHint > 10.0) cached.duration = durHint;
        if (!cached.artworkURL.length) cached.artworkURL = SGPlayerArtworkURLFromMetadata(t.metadata).absoluteString;
        return cached;
    }
    SGMixTrack *m = [SGMixTrack new];
    m.trackID = uri;
    m.title = t.trackTitle ?: @"Current Track";
    m.artist = t.artistName ?: @"";
    m.duration = durHint > 10.0 ? durHint : 200.0;
    m.artworkURL = SGPlayerArtworkURLFromMetadata(t.metadata).absoluteString;
    return m;
}

NSString * _Nullable SGCurrentAutoMixSubtitle(void) {
    SPTPlayerState *st = SGPlayerState();
    if (!st.track.trackTitle.length) return @"Dual Waveform DJ";
    SPTPlayerTrack *next = SGValidNextTrackFromState(st);
    if (!next) return [NSString stringWithFormat:@"%@ · 8 bars", st.track.trackTitle];
    return [NSString stringWithFormat:@"%@ → %@", st.track.trackTitle, next.trackTitle];
}

void SGPresentLiveAutoMixEditor(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SPTPlayerState *st = SGPlayerState();
        if (!st || !st.track) return;
        SPTPlayerTrack *nextTrack = SGValidNextTrackFromState(st) ?: st.track;
        SGMixTrack *outModel = SGModelFromPlayerTrack(st.track, st.duration);
        SGMixTrack *inModel = SGModelFromPlayerTrack(nextTrack, nextTrack == st.track ? st.duration : 200.0);
        SGMixRecipe *recipe = [[SGMixStore sharedStore] recipeFromTrack:outModel toTrack:inModel];
        SGAutoMixEditorViewController *editor = [[SGAutoMixEditorViewController alloc] initWithOutTrack:outModel inTrack:inModel recipe:recipe];
        BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        editor.modalPresentationStyle = isPad ? UIModalPresentationFormSheet : UIModalPresentationPageSheet;
        if (isPad) editor.preferredContentSize = CGSizeMake(720, 820);
        SGPresentDark(editor);
        [SGTopController() presentViewController:editor animated:YES completion:nil];
    });
}
