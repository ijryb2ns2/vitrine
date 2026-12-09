#import "SGMVPlaylistSheet.h"
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Haptics/Haptics.h"
#import "Headers/SPTPlayer.h"

@interface SGMVPlaylistSheet () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) SGPlaylistSnapshot *snapshot;
@property (nonatomic, assign) NSInteger currentIndex;
@property (nonatomic, strong) UIView *videoStage;
@property (nonatomic, strong) UIView *videoHost;
@property (nonatomic, strong) UIActivityIndicatorView *loadingSpinner;
@property (nonatomic, strong) UILabel *nowTitleLabel;
@property (nonatomic, strong) UILabel *nowSubLabel;
@property (nonatomic, strong) UIButton *playPauseBtn;
@property (nonatomic, strong) UIButton *versionsBtn;
@property (nonatomic, strong) UIButton *fullscreenBtn;
@property (nonatomic, strong) UISlider *scrubber;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) id statusObserver;
@property (nonatomic, strong) NSTimer *progressTimer;
@property (nonatomic, assign) BOOL userScrubbing;

@property (nonatomic, strong) UIView *playerPane;
@property (nonatomic, strong) UIStackView *splitContainer;
@property (nonatomic, strong) NSLayoutConstraint *panePadWidthConstraint;
@end

@implementation SGMVPlaylistSheet

+ (void)presentFromPageView:(nullable UIView *)pageView playlistTitle:(nullable NSString *)title {
    dispatch_async(dispatch_get_main_queue(), ^{
        SGPlaylistSnapshot *snap = [SGPlaylistTrackReader snapshotFromPageView:pageView playlistTitle:title];
        SGMVPlaylistSheet *vc = [[SGMVPlaylistSheet alloc] initWithSnapshot:snap];
        BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        vc.modalPresentationStyle = isPad ? UIModalPresentationFormSheet : UIModalPresentationPageSheet;
        if (isPad) vc.preferredContentSize = CGSizeMake(940, 660);
        SGPresentDark(vc);
        [SGTopController() presentViewController:vc animated:YES completion:nil];
    });
}

- (instancetype)initWithSnapshot:(SGPlaylistSnapshot *)snapshot {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _snapshot = snapshot;
        _currentIndex = 0;
    }
    return self;
}

- (void)dealloc {
    if (_statusObserver) [[NSNotificationCenter defaultCenter] removeObserver:_statusObserver];
    [_progressTimer invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.05 green:0.05 blue:0.06 alpha:1.0];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    [self buildUI];
    [self updateAdaptiveAxis];

    __weak typeof(self) weakSelf = self;
    _statusObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:SGMVManagerStatusDidChangeNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf syncStatusUI];
        });
    }];

    self.progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
        [weakSelf updateScrubber];
    }];

    // Pause Spotify audio while watching playlist MVs in standalone mode
    id<SPTPlayer> sp = SGPlayer();
    if (sp && !SGPlayerState().isPaused) [sp pause:nil];

    SGMVManager *mgr = [SGMVManager sharedManager];
    mgr.isStandaloneAudioEnabled = YES;
    mgr.isVideoModeEnabled = YES;

    if (self.snapshot.tracks.count > 0) {
        [self loadTrackAtIndex:0];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateAdaptiveAxis];
    if (self.videoHost.bounds.size.width > 10) {
        [[SGMVManager sharedManager] attachLayerToView:self.videoHost aspectFit:YES];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.progressTimer invalidate];
    self.progressTimer = nil;
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        SGMVManager *mgr = [SGMVManager sharedManager];
        [mgr setStandaloneAudioEnabled:NO];
        [mgr setVideoModeEnabled:NO];
        [mgr detach];
    }
}

- (void)updateAdaptiveAxis {
    BOOL wide = self.view.bounds.size.width >= 700.0;
    UILayoutConstraintAxis target = wide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    if (self.splitContainer.axis != target) {
        self.splitContainer.axis = target;
    }
    self.panePadWidthConstraint.active = wide;
}

- (void)buildUI {
    // Top bar
    UIView *topBar = [UIView new];
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topBar];

    UILabel *heading = [UILabel new];
    heading.text = [NSString stringWithFormat:@"%@ • Official MVs", self.snapshot.playlistTitle ?: @"Playlist"];
    heading.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    heading.textColor = UIColor.whiteColor;
    heading.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:24]] forState:UIControlStateNormal];
    closeBtn.tintColor = [UIColor colorWithWhite:0.45 alpha:1.0];
    [closeBtn addTarget:self action:@selector(didTapClose) forControlEvents:UIControlEventTouchUpInside];

    [topBar addSubview:heading];
    [topBar addSubview:closeBtn];

    // Main split stack (vertical on iPhone, horizontal side-by-side on iPad!)
    self.splitContainer = [UIStackView new];
    self.splitContainer.translatesAutoresizingMaskIntoConstraints = NO;
    self.splitContainer.spacing = 12;
    self.splitContainer.distribution = UIStackViewDistributionFill;
    [self.view addSubview:self.splitContainer];

    // Left / Top: Video Player Pane
    self.playerPane = [UIView new];
    self.playerPane.translatesAutoresizingMaskIntoConstraints = NO;
    [self.splitContainer addArrangedSubview:self.playerPane];

    self.videoStage = [UIView new];
    self.videoStage.translatesAutoresizingMaskIntoConstraints = NO;
    self.videoStage.backgroundColor = UIColor.blackColor;
    self.videoStage.layer.cornerRadius = 14;
    self.videoStage.layer.cornerCurve = kCACornerCurveContinuous;
    self.videoStage.clipsToBounds = YES;
    [self.playerPane addSubview:self.videoStage];

    self.videoHost = [UIView new];
    self.videoHost.translatesAutoresizingMaskIntoConstraints = NO;
    self.videoHost.backgroundColor = UIColor.blackColor;
    [self.videoStage addSubview:self.videoHost];

    self.loadingSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    self.loadingSpinner.translatesAutoresizingMaskIntoConstraints = NO;
    self.loadingSpinner.color = UIColor.whiteColor;
    self.loadingSpinner.hidesWhenStopped = YES;
    [self.videoStage addSubview:self.loadingSpinner];

    self.scrubber = [UISlider new];
    self.scrubber.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrubber.minimumTrackTintColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
    self.scrubber.maximumTrackTintColor = [UIColor colorWithWhite:0.25 alpha:1.0];
    [self.scrubber addTarget:self action:@selector(onScrubStart) forControlEvents:UIControlEventTouchDown];
    [self.scrubber addTarget:self action:@selector(onScrubEnd) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [self.playerPane addSubview:self.scrubber];

    self.nowTitleLabel = [UILabel new];
    self.nowTitleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    self.nowTitleLabel.textColor = UIColor.whiteColor;

    self.nowSubLabel = [UILabel new];
    self.nowSubLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    self.nowSubLabel.textColor = [UIColor colorWithWhite:0.60 alpha:1.0];

    UIStackView *metaStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.nowTitleLabel, self.nowSubLabel]];
    metaStack.axis = UILayoutConstraintAxisVertical;
    metaStack.spacing = 2;
    metaStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.playerPane addSubview:metaStack];

    // Transport Controls
    UIButton *prevBtn = [self controlButtonWithSymbol:@"backward.fill" size:18 action:@selector(didTapPrev)];
    self.playPauseBtn = [self controlButtonWithSymbol:@"pause.fill" size:22 action:@selector(didTapPlayPause)];
    UIButton *nextBtn = [self controlButtonWithSymbol:@"forward.fill" size:18 action:@selector(didTapNext)];
    self.versionsBtn = [self controlButtonWithSymbol:@"list.bullet.rectangle" size:16 action:@selector(didTapVersions)];
    self.fullscreenBtn = [self controlButtonWithSymbol:@"arrow.up.left.and.arrow.down.right" size:16 action:@selector(didTapFullscreen)];

    UIStackView *controls = [[UIStackView alloc] initWithArrangedSubviews:@[self.versionsBtn, prevBtn, self.playPauseBtn, nextBtn, self.fullscreenBtn]];
    controls.axis = UILayoutConstraintAxisHorizontal;
    controls.distribution = UIStackViewDistributionEqualSpacing;
    controls.alignment = UIStackViewAlignmentCenter;
    controls.translatesAutoresizingMaskIntoConstraints = NO;
    [self.playerPane addSubview:controls];

    // Right / Bottom: Tracklist Table
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 62;
    [self.splitContainer addArrangedSubview:self.tableView];

    NSLayoutConstraint *aspect = [self.videoStage.heightAnchor constraintEqualToAnchor:self.videoStage.widthAnchor multiplier:9.0 / 16.0];
    aspect.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *stageMaxH = [self.videoStage.heightAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.heightAnchor multiplier:0.46];
    stageMaxH.priority = UILayoutPriorityRequired;

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:6],
        [topBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [topBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [topBar.heightAnchor constraintEqualToConstant:40],

        [heading.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor],
        [heading.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [heading.trailingAnchor constraintLessThanOrEqualToAnchor:closeBtn.leadingAnchor constant:-12],
        [closeBtn.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor],
        [closeBtn.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [self.splitContainer.topAnchor constraintEqualToAnchor:topBar.bottomAnchor constant:8],
        [self.splitContainer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.splitContainer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.splitContainer.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8],

        [self.videoStage.topAnchor constraintEqualToAnchor:self.playerPane.topAnchor],
        [self.videoStage.leadingAnchor constraintEqualToAnchor:self.playerPane.leadingAnchor],
        [self.videoStage.trailingAnchor constraintEqualToAnchor:self.playerPane.trailingAnchor],
        aspect,
        stageMaxH,

        [self.videoHost.topAnchor constraintEqualToAnchor:self.videoStage.topAnchor],
        [self.videoHost.leadingAnchor constraintEqualToAnchor:self.videoStage.leadingAnchor],
        [self.videoHost.trailingAnchor constraintEqualToAnchor:self.videoStage.trailingAnchor],
        [self.videoHost.bottomAnchor constraintEqualToAnchor:self.videoStage.bottomAnchor],

        [self.loadingSpinner.centerXAnchor constraintEqualToAnchor:self.videoStage.centerXAnchor],
        [self.loadingSpinner.centerYAnchor constraintEqualToAnchor:self.videoStage.centerYAnchor],

        [self.scrubber.topAnchor constraintEqualToAnchor:self.videoStage.bottomAnchor constant:8],
        [self.scrubber.leadingAnchor constraintEqualToAnchor:self.playerPane.leadingAnchor],
        [self.scrubber.trailingAnchor constraintEqualToAnchor:self.playerPane.trailingAnchor],

        [metaStack.topAnchor constraintEqualToAnchor:self.scrubber.bottomAnchor constant:6],
        [metaStack.leadingAnchor constraintEqualToAnchor:self.playerPane.leadingAnchor],
        [metaStack.trailingAnchor constraintEqualToAnchor:self.playerPane.trailingAnchor],

        [controls.topAnchor constraintEqualToAnchor:metaStack.bottomAnchor constant:10],
        [controls.leadingAnchor constraintEqualToAnchor:self.playerPane.leadingAnchor constant:16],
        [controls.trailingAnchor constraintEqualToAnchor:self.playerPane.trailingAnchor constant:-16],
        [controls.bottomAnchor constraintLessThanOrEqualToAnchor:self.playerPane.bottomAnchor constant:-4],
    ]];

    self.panePadWidthConstraint = [self.playerPane.widthAnchor constraintEqualToAnchor:self.splitContainer.widthAnchor multiplier:0.58];
    self.panePadWidthConstraint.priority = UILayoutPriorityRequired;
    self.panePadWidthConstraint.active = (self.view.bounds.size.width >= 700.0);
}

- (UIButton *)controlButtonWithSymbol:(NSString *)sym size:(CGFloat)pt action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.tintColor = UIColor.whiteColor;
    [b setImage:[UIImage systemImageNamed:sym withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [b.widthAnchor constraintEqualToConstant:42].active = YES;
    [b.heightAnchor constraintEqualToConstant:36].active = YES;
    return b;
}

- (void)loadTrackAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.snapshot.tracks.count) return;
    self.currentIndex = index;
    SGMixTrack *t = self.snapshot.tracks[(NSUInteger)index];
    self.nowTitleLabel.text = t.title;
    self.nowSubLabel.text = [NSString stringWithFormat:@"%@ • Searching Official MV...", t.artist];
    [self.loadingSpinner startAnimating];
    [self.tableView reloadData];

    SGMVManager *mgr = [SGMVManager sharedManager];
    mgr.isStandaloneAudioEnabled = YES;
    mgr.isVideoModeEnabled = YES;
    [mgr attachLayerToView:self.videoHost aspectFit:YES];

    __weak typeof(self) weakSelf = self;
    [mgr fetchMVForTrack:t.title artist:t.artist expectedDuration:t.duration completion:^(BOOL hasVideo) {
        typeof(self) s = weakSelf;
        if (!s) return;
        [s.loadingSpinner stopAnimating];
        if (hasVideo) {
            [mgr attachLayerToView:s.videoHost aspectFit:YES];
            [mgr.player play];
        }
        [s syncStatusUI];
    }];
}

- (void)syncStatusUI {
    SGMVManager *mgr = [SGMVManager sharedManager];
    if (mgr.loadState == SGMVLoadStateSearching) {
        [self.loadingSpinner startAnimating];
    } else {
        [self.loadingSpinner stopAnimating];
    }
    if (mgr.activeCandidate) {
        self.nowSubLabel.text = [NSString stringWithFormat:@"%@ • %@ (%@)",
                                 mgr.activeCandidate.channelName,
                                 mgr.resolvedSourceLabel ?: @"YouTube",
                                 mgr.activeCandidate.isOfficial ? @"Official MV" : @"Video"];
    } else if (mgr.loadState == SGMVLoadStateUnavailable) {
        self.nowSubLabel.text = @"No YouTube MV found for this track";
    }
    BOOL playing = mgr.player.rate > 0.01f;
    NSString *sym = playing ? @"pause.fill" : @"play.fill";
    [self.playPauseBtn setImage:[UIImage systemImageNamed:sym withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
}

- (void)updateScrubber {
    if (self.userScrubbing) return;
    AVPlayer *p = [SGMVManager sharedManager].player;
    AVPlayerItem *item = p.currentItem;
    if (!item || item.status != AVPlayerItemStatusReadyToPlay) return;
    double dur = CMTimeGetSeconds(item.duration);
    double cur = CMTimeGetSeconds(p.currentTime);
    if (isfinite(dur) && dur > 0 && isfinite(cur)) {
        self.scrubber.value = (float)MAX(0.0, MIN(1.0, cur / dur));
    }
}

#pragma mark - Controls

- (void)didTapClose {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didTapPlayPause {
    AVPlayer *p = [SGMVManager sharedManager].player;
    if (p.rate > 0.01f) [p pause];
    else [p play];
    [self syncStatusUI];
}

- (void)didTapPrev {
    if (self.currentIndex > 0) [self loadTrackAtIndex:self.currentIndex - 1];
}

- (void)didTapNext {
    if (self.currentIndex + 1 < (NSInteger)self.snapshot.tracks.count) [self loadTrackAtIndex:self.currentIndex + 1];
}

- (void)didTapVersions {
    [[SGMVManager sharedManager] presentCandidatePickerFrom:self sourceView:self.versionsBtn];
}

- (void)didTapFullscreen {
    [[SGMVManager sharedManager] presentFullscreenMVFrom:self];
}

- (void)onScrubStart { self.userScrubbing = YES; }
- (void)onScrubEnd {
    AVPlayerItem *item = [SGMVManager sharedManager].player.currentItem;
    double dur = CMTimeGetSeconds(item.duration);
    if (isfinite(dur) && dur > 0) {
        [[SGMVManager sharedManager] seekToTime:dur * self.scrubber.value];
    }
    self.userScrubbing = NO;
}

#pragma mark - TableView

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.snapshot.tracks.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"MVRow"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"MVRow"];
        cell.backgroundColor = UIColor.clearColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    SGMixTrack *t = self.snapshot.tracks[(NSUInteger)indexPath.row];
    BOOL active = (indexPath.row == self.currentIndex);
    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = t.title;
    cfg.textProperties.font = [UIFont systemFontOfSize:15 weight:active ? UIFontWeightBold : UIFontWeightSemibold];
    cfg.textProperties.color = active ? [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0] : UIColor.whiteColor;
    cfg.secondaryText = t.artist;
    cfg.secondaryTextProperties.color = [UIColor colorWithWhite:0.60 alpha:1.0];
    cfg.image = t.artworkImage;
    cfg.imageProperties.maximumSize = CGSizeMake(42, 42);
    cfg.imageProperties.cornerRadius = 6;
    cell.contentConfiguration = cfg;
    cell.accessoryType = active ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryDisclosureIndicator;
    cell.tintColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    SGPlayFeedback(SGFeedbackToggle);
    [self loadTrackAtIndex:indexPath.row];
}

@end
