#import "SGAutoMixPlaylistSheet.h"
#import "SGAutoMixAnalyzer.h"
#import "SGAutoMixEditorViewController.h"
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/PlayerState.h"
#import <AVFoundation/AVFoundation.h>

#pragma mark - SGMixPlaylistCell

static NSString *SGFormatMixDuration(NSTimeInterval dur, BOOL analyzed) {
    if (dur < 5.0 || dur > 36000.0) return @"";
    if (!analyzed && fabs(dur - 200.0) < 0.01) return @"";
    NSInteger sec = (NSInteger)llround(dur);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(sec / 60), (long)(sec % 60)];
}

static UIImage * _Nullable SGSparkleBadgeImage(BOOL isAuto) {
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

@interface SGMixPlaylistCell : UITableViewCell
@property (nonatomic, copy, nullable) void (^onTapDelete)(void);
@property (nonatomic, copy, nullable) void (^onTapPreview)(void);
@property (nonatomic, copy, nullable) void (^onTapTransition)(void);

- (void)configureTrack:(SGMixTrack *)track
             nextTrack:(nullable SGMixTrack *)nextTrack
                recipe:(nullable SGMixRecipe *)recipe
             editOrder:(BOOL)editMode
           multiSelect:(BOOL)multiSelect
              selected:(BOOL)isSelected
             mixActive:(BOOL)mixActive
            previewing:(BOOL)previewing;
@end

@implementation SGMixPlaylistCell {
    UIButton *_leftActionBtn;
    UIImageView *_art;
    UIView *_artPreviewBadge;
    UIImageView *_artPreviewIcon;
    UILabel *_title;
    UILabel *_artist;
    UILabel *_bpm;
    UILabel *_camelot;
    UILabel *_durationLabel;
    UIImageView *_dragHandle;
    UIView *_transContainer;
    UIButton *_transPill;
    UIImageView *_transChevron;
    UIView *_matchDot;
    UILabel *_matchLabel;
    NSLayoutConstraint *_bottomRowHeight;
    NSLayoutConstraint *_leftBtnWidth;
    NSLayoutConstraint *_dragHandleWidth;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (self = [super initWithStyle:style reuseIdentifier:reuseIdentifier]) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _leftActionBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _leftActionBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [_leftActionBtn addTarget:self action:@selector(didTapLeftAction) forControlEvents:UIControlEventTouchUpInside];

        _art = [UIImageView new];
        _art.translatesAutoresizingMaskIntoConstraints = NO;
        _art.contentMode = UIViewContentModeScaleAspectFill;
        _art.layer.cornerRadius = 6;
        _art.layer.cornerCurve = kCACornerCurveContinuous;
        _art.clipsToBounds = YES;
        _art.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
        _art.userInteractionEnabled = YES;

        UITapGestureRecognizer *artTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(didTapArtwork)];
        [_art addGestureRecognizer:artTap];

        _artPreviewBadge = [UIView new];
        _artPreviewBadge.translatesAutoresizingMaskIntoConstraints = NO;
        _artPreviewBadge.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.56];
        _artPreviewBadge.layer.cornerRadius = 11;
        _artPreviewBadge.userInteractionEnabled = NO;

        _artPreviewIcon = [UIImageView new];
        _artPreviewIcon.translatesAutoresizingMaskIntoConstraints = NO;
        _artPreviewIcon.tintColor = UIColor.whiteColor;
        _artPreviewIcon.contentMode = UIViewContentModeScaleAspectFit;
        _artPreviewIcon.image = [UIImage systemImageNamed:@"play.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightBold]];
        [_artPreviewBadge addSubview:_artPreviewIcon];
        [_art addSubview:_artPreviewBadge];

        _title = [UILabel new];
        _title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        _title.textColor = UIColor.whiteColor;
        _title.lineBreakMode = NSLineBreakByTruncatingTail;

        _artist = [UILabel new];
        _artist.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        _artist.textColor = [UIColor colorWithWhite:0.62 alpha:1.0];
        _artist.lineBreakMode = NSLineBreakByTruncatingTail;

        UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _artist]];
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 3;
        textStack.translatesAutoresizingMaskIntoConstraints = NO;

        _bpm = [UILabel new];
        _bpm.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightMedium];
        _bpm.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
        _bpm.textAlignment = NSTextAlignmentRight;
        _bpm.translatesAutoresizingMaskIntoConstraints = NO;
        [_bpm setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _camelot = [UILabel new];
        _camelot.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightBold];
        _camelot.textColor = UIColor.blackColor;
        _camelot.textAlignment = NSTextAlignmentCenter;
        _camelot.layer.cornerRadius = 4;
        _camelot.clipsToBounds = YES;
        _camelot.translatesAutoresizingMaskIntoConstraints = NO;
        [_camelot setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _durationLabel = [UILabel new];
        _durationLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightRegular];
        _durationLabel.textColor = [UIColor colorWithWhite:0.66 alpha:1.0];
        _durationLabel.textAlignment = NSTextAlignmentRight;
        _durationLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_durationLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *keyDurRow = [[UIStackView alloc] initWithArrangedSubviews:@[_camelot, _durationLabel]];
        keyDurRow.axis = UILayoutConstraintAxisHorizontal;
        keyDurRow.spacing = 6;
        keyDurRow.alignment = UIStackViewAlignmentCenter;
        keyDurRow.translatesAutoresizingMaskIntoConstraints = NO;

        UIStackView *rightMetaStack = [[UIStackView alloc] initWithArrangedSubviews:@[_bpm, keyDurRow]];
        rightMetaStack.axis = UILayoutConstraintAxisVertical;
        rightMetaStack.alignment = UIStackViewAlignmentTrailing;
        rightMetaStack.spacing = 4;
        rightMetaStack.translatesAutoresizingMaskIntoConstraints = NO;
        [rightMetaStack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [rightMetaStack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _dragHandle = [UIImageView new];
        _dragHandle.translatesAutoresizingMaskIntoConstraints = NO;
        _dragHandle.contentMode = UIViewContentModeCenter;
        _dragHandle.tintColor = [UIColor colorWithWhite:0.52 alpha:1.0];
        _dragHandle.image = [UIImage systemImageNamed:@"line.3.horizontal" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium]];

        _transContainer = [UIView new];
        _transContainer.translatesAutoresizingMaskIntoConstraints = NO;
        _transContainer.clipsToBounds = YES;

        UIButtonConfiguration *transCfg = [UIButtonConfiguration plainButtonConfiguration];
        transCfg.baseForegroundColor = UIColor.whiteColor;
        transCfg.background.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.96];
        transCfg.background.cornerRadius = 8;
        transCfg.background.strokeWidth = 0.5;
        transCfg.background.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        transCfg.imagePadding = 8;
        transCfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 8, 6, 26);
        transCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
            NSMutableDictionary *d = [attrs mutableCopy];
            d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return d;
        };
        _transPill = [UIButton buttonWithType:UIButtonTypeSystem];
        _transPill.translatesAutoresizingMaskIntoConstraints = NO;
        _transPill.configuration = transCfg;
        [_transPill addTarget:self action:@selector(didTapTrans) forControlEvents:UIControlEventTouchUpInside];

        _transChevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
                                                                  withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]]];
        _transChevron.translatesAutoresizingMaskIntoConstraints = NO;
        _transChevron.tintColor = [UIColor colorWithWhite:0.75 alpha:1.0];
        _transChevron.userInteractionEnabled = NO;
        [_transPill addSubview:_transChevron];

        _matchDot = [UIView new];
        _matchDot.translatesAutoresizingMaskIntoConstraints = NO;
        _matchDot.backgroundColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
        _matchDot.layer.cornerRadius = 3;

        _matchLabel = [UILabel new];
        _matchLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _matchLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
        _matchLabel.textColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];

        [_transContainer addSubview:_transPill];
        [_transContainer addSubview:_matchDot];
        [_transContainer addSubview:_matchLabel];

        [self.contentView addSubview:_leftActionBtn];
        [self.contentView addSubview:_art];
        [self.contentView addSubview:textStack];
        [self.contentView addSubview:rightMetaStack];
        [self.contentView addSubview:_dragHandle];
        [self.contentView addSubview:_transContainer];

        _leftBtnWidth = [_leftActionBtn.widthAnchor constraintEqualToConstant:30];
        _dragHandleWidth = [_dragHandle.widthAnchor constraintEqualToConstant:26];
        _bottomRowHeight = [_transContainer.heightAnchor constraintEqualToConstant:44];

        [NSLayoutConstraint activateConstraints:@[
            [_leftActionBtn.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:12],
            [_leftActionBtn.centerYAnchor constraintEqualToAnchor:_art.centerYAnchor],
            _leftBtnWidth,
            [_leftActionBtn.heightAnchor constraintEqualToConstant:30],

            [_art.leadingAnchor constraintEqualToAnchor:_leftActionBtn.trailingAnchor constant:8],
            [_art.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:8],
            [_art.widthAnchor constraintEqualToConstant:48],
            [_art.heightAnchor constraintEqualToConstant:48],

            [_artPreviewBadge.centerXAnchor constraintEqualToAnchor:_art.centerXAnchor],
            [_artPreviewBadge.centerYAnchor constraintEqualToAnchor:_art.centerYAnchor],
            [_artPreviewBadge.widthAnchor constraintEqualToConstant:22],
            [_artPreviewBadge.heightAnchor constraintEqualToConstant:22],
            [_artPreviewIcon.centerXAnchor constraintEqualToAnchor:_artPreviewBadge.centerXAnchor],
            [_artPreviewIcon.centerYAnchor constraintEqualToAnchor:_artPreviewBadge.centerYAnchor],

            [textStack.leadingAnchor constraintEqualToAnchor:_art.trailingAnchor constant:11],
            [textStack.centerYAnchor constraintEqualToAnchor:_art.centerYAnchor],
            [textStack.trailingAnchor constraintLessThanOrEqualToAnchor:rightMetaStack.leadingAnchor constant:-10],

            [_dragHandle.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
            [_dragHandle.centerYAnchor constraintEqualToAnchor:_art.centerYAnchor],
            _dragHandleWidth,
            [_dragHandle.heightAnchor constraintEqualToConstant:26],

            [rightMetaStack.trailingAnchor constraintEqualToAnchor:_dragHandle.leadingAnchor constant:-10],
            [rightMetaStack.centerYAnchor constraintEqualToAnchor:_art.centerYAnchor],

            [_camelot.widthAnchor constraintGreaterThanOrEqualToConstant:28],
            [_camelot.heightAnchor constraintEqualToConstant:18],

            [_transContainer.topAnchor constraintEqualToAnchor:_art.bottomAnchor constant:2],
            [_transContainer.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_transContainer.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_transContainer.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            _bottomRowHeight,

            [_transPill.leadingAnchor constraintEqualToAnchor:_art.leadingAnchor],
            [_transPill.centerYAnchor constraintEqualToAnchor:_transContainer.centerYAnchor],
            [_transPill.heightAnchor constraintEqualToConstant:32],

            [_transChevron.trailingAnchor constraintEqualToAnchor:_transPill.trailingAnchor constant:-10],
            [_transChevron.centerYAnchor constraintEqualToAnchor:_transPill.centerYAnchor],

            [_matchDot.leadingAnchor constraintEqualToAnchor:_transPill.trailingAnchor constant:10],
            [_matchDot.centerYAnchor constraintEqualToAnchor:_transContainer.centerYAnchor],
            [_matchDot.widthAnchor constraintEqualToConstant:6],
            [_matchDot.heightAnchor constraintEqualToConstant:6],

            [_matchLabel.leadingAnchor constraintEqualToAnchor:_matchDot.trailingAnchor constant:5],
            [_matchLabel.centerYAnchor constraintEqualToAnchor:_transContainer.centerYAnchor],
            [_matchLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor constant:-14],
        ]];
    }
    return self;
}

- (void)didTapLeftAction {
    if (self.onTapDelete) self.onTapDelete();
}

- (void)didTapArtwork {
    if (self.onTapPreview) self.onTapPreview();
}

- (void)didTapTrans {
    if (self.onTapTransition) self.onTapTransition();
}

- (void)configureTrack:(SGMixTrack *)track
             nextTrack:(nullable SGMixTrack *)nextTrack
                recipe:(nullable SGMixRecipe *)recipe
             editOrder:(BOOL)editMode
           multiSelect:(BOOL)multiSelect
              selected:(BOOL)isSelected
             mixActive:(BOOL)mixActive
            previewing:(BOOL)previewing {
    _title.text = track.title;
    _artist.text = track.artist.length ? track.artist : @"Spotify";
    _bpm.text = (track.bpm > 20) ? [NSString stringWithFormat:@"%.0f BPM", track.bpm] : @"-- BPM";
    _camelot.text = track.camelotKey.length ? track.camelotKey : @"5A";
    _camelot.backgroundColor = [track camelotBadgeColor];
    NSString *durStr = SGFormatMixDuration(track.duration, track.analyzed);
    _durationLabel.text = durStr;
    _durationLabel.hidden = (durStr.length == 0);
    _art.image = track.artworkImage;
    if (!track.artworkImage && track.artworkURL.length) {
        NSURL *u = [NSURL URLWithString:track.artworkURL];
        if (u) {
            __weak UIImageView *weakArt = _art;
            [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
                UIImage *img = data ? [UIImage imageWithData:data] : nil;
                if (img) dispatch_async(dispatch_get_main_queue(), ^{ weakArt.image = img; });
            }] resume];
        }
    }

    // Left action icon: multiSelect ○ / ✓ vs normal Edit ⊖
    _leftBtnWidth.constant = 30;
    _leftActionBtn.hidden = NO;
    if (multiSelect) {
        NSString *sym = isSelected ? @"checkmark.circle.fill" : @"circle";
        _leftActionBtn.tintColor = isSelected ? [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0] : [UIColor colorWithWhite:0.50 alpha:1.0];
        [_leftActionBtn setImage:[UIImage systemImageNamed:sym withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium]] forState:UIControlStateNormal];
        _dragHandle.hidden = YES;
        _dragHandleWidth.constant = 0;
    } else {
        _leftActionBtn.tintColor = [UIColor colorWithRed:0.95 green:0.28 blue:0.26 alpha:1.0];
        [_leftActionBtn setImage:[UIImage systemImageNamed:@"minus.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium]] forState:UIControlStateNormal];
        _dragHandle.hidden = NO;
        _dragHandleWidth.constant = 26;
    }

    // Artwork preview overlay (matches IMG_0094.PNG)
    _artPreviewBadge.backgroundColor = previewing
        ? [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:0.92]
        : [UIColor colorWithWhite:0.0 alpha:0.56];
    _artPreviewIcon.tintColor = previewing ? UIColor.blackColor : UIColor.whiteColor;
    _artPreviewIcon.image = [UIImage systemImageNamed:(previewing ? @"stop.fill" : @"play.fill")
                                    withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightBold]];

    if (!nextTrack || !mixActive) {
        _bottomRowHeight.constant = 8;
        _transPill.hidden = YES;
        _matchDot.hidden = YES;
        _matchLabel.hidden = YES;
        return;
    }

    _bottomRowHeight.constant = 44;
    _transPill.hidden = NO;

    SGMixPreset preset = recipe ? recipe.preset : SGMixPresetAuto;
    BOOL isAuto = (preset == SGMixPresetAuto);
    NSString *pName = isAuto ? @"Auto" : [SGMixRecipe nameForPreset:preset];
    UIButtonConfiguration *cfg = _transPill.configuration;
    if (cfg) {
        cfg.title = pName;
        cfg.image = SGSparkleBadgeImage(isAuto);
        _transPill.configuration = cfg;
    }

    NSString *reason = nil;
    BOOL high = NO;
    [SGMixPlanner compatibilityScoreFrom:track to:nextTrack reason:&reason isHighMatch:&high];
    _matchDot.hidden = !high;
    _matchLabel.hidden = (reason.length == 0);
    _matchLabel.text = reason ?: @"";
    _matchLabel.textColor = high ? [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0] : [UIColor colorWithWhite:0.55 alpha:1.0];
}

@end

#pragma mark - SGAutoMixPlaylistSheet

@interface SGAutoMixPlaylistSheet () <UITableViewDataSource, UITableViewDelegate, UITableViewDragDelegate, UITableViewDropDelegate>
@property (nonatomic, strong) SGPlaylistSnapshot *snapshot;
@property (nonatomic, strong) NSMutableArray<SGMixTrack *> *tracks;
@property (nonatomic, strong) NSMutableArray<NSArray<SGMixTrack *> *> *undoStack;
@property (nonatomic, strong) NSMutableArray<NSArray<SGMixTrack *> *> *redoStack;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedIDs;
@property (nonatomic, assign) BOOL multiSelectMode;
@property (nonatomic, assign) BOOL mixActive;
@property (nonatomic, copy, nullable) NSString *previewingTrackID;
@property (nonatomic, strong, nullable) AVPlayer *snippetPlayer;

@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIButton *undoButton;
@property (nonatomic, strong) UIButton *redoButton;
@property (nonatomic, strong) UIButton *selectButton;
@property (nonatomic, strong) UIButton *mixPillButton;
@property (nonatomic, strong) UIButton *smartReorderButton;
@property (nonatomic, strong) UIButton *removeSelectedButton;
@end

@implementation SGAutoMixPlaylistSheet

+ (void)presentFromPageView:(nullable UIView *)pageView playlistTitle:(nullable NSString *)title {
    [self presentFromPageView:pageView playlistTitle:title onDone:nil];
}

+ (void)presentFromPageView:(nullable UIView *)pageView playlistTitle:(nullable NSString *)title onDone:(nullable void (^)(void))onDone {
    dispatch_async(dispatch_get_main_queue(), ^{
        SGPlaylistSnapshot *snap = [SGPlaylistTrackReader snapshotFromPageView:pageView playlistTitle:title];
        SGAutoMixPlaylistSheet *vc = [[SGAutoMixPlaylistSheet alloc] initWithSnapshot:snap];
        vc.onSaveChanges = ^(NSArray<SGMixTrack *> *tracks) {
            if (onDone) onDone();
        };
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.navigationBarHidden = YES;
        BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        nav.modalPresentationStyle = isPad ? UIModalPresentationFormSheet : UIModalPresentationPageSheet;
        if (isPad) nav.preferredContentSize = CGSizeMake(740, 820);
        SGPresentDark(nav);
        [SGTopController() presentViewController:nav animated:YES completion:nil];
    });
}

- (instancetype)initWithSnapshot:(SGPlaylistSnapshot *)snapshot {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _snapshot = snapshot;
        _tracks = [snapshot.tracks mutableCopy];
        _undoStack = [NSMutableArray array];
        _redoStack = [NSMutableArray array];
        _selectedIDs = [NSMutableSet set];
        _mixActive = [[SGMixStore sharedStore] isPlaylistMixEnabled:snapshot.playlistKey];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.06 blue:0.07 alpha:1.0];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self buildUI];
    [self refreshToolbarState];
    [self runAnalysisPass];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopSnippetPreview];
}

- (void)buildUI {
    // 1. Top Bar: [ Cancel ]   [ ↶ | ↷ ]   [ Save ] (matches IMG_0094.PNG)
    UIView *topBar = [UIView new];
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topBar];

    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    cancelBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [cancelBtn setTitle:@"Cancel" forState:UIControlStateNormal];
    cancelBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    cancelBtn.tintColor = UIColor.whiteColor;
    [cancelBtn addTarget:self action:@selector(didTapCancel) forControlEvents:UIControlEventTouchUpInside];

    UIView *undoGroup = [UIView new];
    undoGroup.translatesAutoresizingMaskIntoConstraints = NO;
    undoGroup.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    undoGroup.layer.cornerRadius = 17;

    self.undoButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.undoButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.undoButton setImage:[UIImage systemImageNamed:@"arrow.uturn.backward" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    [self.undoButton addTarget:self action:@selector(didTapUndo) forControlEvents:UIControlEventTouchUpInside];

    UIView *undoSep = [UIView new];
    undoSep.translatesAutoresizingMaskIntoConstraints = NO;
    undoSep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];

    self.redoButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.redoButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.redoButton setImage:[UIImage systemImageNamed:@"arrow.uturn.forward" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    [self.redoButton addTarget:self action:@selector(didTapRedo) forControlEvents:UIControlEventTouchUpInside];

    [undoGroup addSubview:self.undoButton];
    [undoGroup addSubview:undoSep];
    [undoGroup addSubview:self.redoButton];

    UIButtonConfiguration *saveCfg = [UIButtonConfiguration plainButtonConfiguration];
    saveCfg.title = @"Save";
    saveCfg.baseForegroundColor = UIColor.blackColor;
    saveCfg.background.backgroundColor = [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0];
    saveCfg.background.cornerRadius = 17;
    saveCfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 16, 6, 16);
    saveCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
        NSMutableDictionary *d = [attrs mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
        return d;
    };
    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    saveBtn.translatesAutoresizingMaskIntoConstraints = NO;
    saveBtn.configuration = saveCfg;
    [saveBtn addTarget:self action:@selector(didTapSave) forControlEvents:UIControlEventTouchUpInside];

    [topBar addSubview:cancelBtn];
    [topBar addSubview:undoGroup];
    [topBar addSubview:saveBtn];

    // 2. Playlist Title & Status Subheader
    UIView *titleHeader = [UIView new];
    titleHeader.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:titleHeader];

    UILabel *titleLbl = [UILabel new];
    titleLbl.text = self.snapshot.playlistTitle ?: @"Edit Playlist";
    titleLbl.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    titleLbl.textColor = UIColor.whiteColor;
    titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;

    self.subtitleLabel = [UILabel new];
    self.subtitleLabel.text = [NSString stringWithFormat:@"%lu songs • Analyzing BPM & Camelot...", (unsigned long)self.tracks.count];
    self.subtitleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    self.subtitleLabel.textColor = [UIColor colorWithWhite:0.58 alpha:1.0];

    UIStackView *titleStack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, self.subtitleLabel]];
    titleStack.axis = UILayoutConstraintAxisVertical;
    titleStack.spacing = 2;
    titleStack.translatesAutoresizingMaskIntoConstraints = NO;
    [titleHeader addSubview:titleStack];

    // 3. Action Strip: [ Select ]   [ Mix On/Off ]   [ ✨ Smart Reorder ]
    UIView *toolsRow = [UIView new];
    toolsRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:toolsRow];

    self.selectButton = [self pillButtonWithTitle:@"Select" fg:UIColor.whiteColor bg:[UIColor colorWithWhite:0.16 alpha:1.0] action:@selector(didTapSelectToggle)];
    self.mixPillButton = [self pillButtonWithTitle:@"Mix" fg:UIColor.whiteColor bg:[UIColor colorWithWhite:0.16 alpha:1.0] action:@selector(didTapMixToggle)];
    self.smartReorderButton = [self pillButtonWithTitle:@"✨ Smart Reorder" fg:UIColor.blackColor bg:[UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0] action:@selector(didTapSmartReorder)];
    self.removeSelectedButton = [self pillButtonWithTitle:@"Remove" fg:UIColor.whiteColor bg:[UIColor colorWithRed:0.86 green:0.22 blue:0.22 alpha:1.0] action:@selector(didTapRemoveSelected)];
    self.removeSelectedButton.hidden = YES;

    [toolsRow addSubview:self.selectButton];
    [toolsRow addSubview:self.mixPillButton];
    [toolsRow addSubview:self.smartReorderButton];
    [toolsRow addSubview:self.removeSelectedButton];

    // 4. Track List with Drag & Drop reordering
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.dragDelegate = self;
    self.tableView.dropDelegate = self;
    self.tableView.dragInteractionEnabled = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 96;
    [self.tableView registerClass:SGMixPlaylistCell.class forCellReuseIdentifier:@"SGMixPlaylistCell"];
    [self.view addSubview:self.tableView];

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [topBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [topBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [topBar.heightAnchor constraintEqualToConstant:40],

        [cancelBtn.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor],
        [cancelBtn.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [undoGroup.centerXAnchor constraintEqualToAnchor:topBar.centerXAnchor],
        [undoGroup.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [undoGroup.heightAnchor constraintEqualToConstant:34],
        [undoGroup.widthAnchor constraintEqualToConstant:92],

        [self.undoButton.leadingAnchor constraintEqualToAnchor:undoGroup.leadingAnchor],
        [self.undoButton.topAnchor constraintEqualToAnchor:undoGroup.topAnchor],
        [self.undoButton.bottomAnchor constraintEqualToAnchor:undoGroup.bottomAnchor],
        [self.undoButton.widthAnchor constraintEqualToConstant:45.5],

        [undoSep.centerXAnchor constraintEqualToAnchor:undoGroup.centerXAnchor],
        [undoSep.centerYAnchor constraintEqualToAnchor:undoGroup.centerYAnchor],
        [undoSep.widthAnchor constraintEqualToConstant:0.8],
        [undoSep.heightAnchor constraintEqualToConstant:18],

        [self.redoButton.trailingAnchor constraintEqualToAnchor:undoGroup.trailingAnchor],
        [self.redoButton.topAnchor constraintEqualToAnchor:undoGroup.topAnchor],
        [self.redoButton.bottomAnchor constraintEqualToAnchor:undoGroup.bottomAnchor],
        [self.redoButton.widthAnchor constraintEqualToConstant:45.5],

        [saveBtn.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor],
        [saveBtn.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [titleHeader.topAnchor constraintEqualToAnchor:topBar.bottomAnchor constant:10],
        [titleHeader.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [titleHeader.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],

        [titleStack.topAnchor constraintEqualToAnchor:titleHeader.topAnchor],
        [titleStack.leadingAnchor constraintEqualToAnchor:titleHeader.leadingAnchor],
        [titleStack.trailingAnchor constraintEqualToAnchor:titleHeader.trailingAnchor],
        [titleStack.bottomAnchor constraintEqualToAnchor:titleHeader.bottomAnchor],

        [toolsRow.topAnchor constraintEqualToAnchor:titleHeader.bottomAnchor constant:12],
        [toolsRow.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [toolsRow.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [toolsRow.heightAnchor constraintEqualToConstant:36],

        [self.selectButton.leadingAnchor constraintEqualToAnchor:toolsRow.leadingAnchor],
        [self.selectButton.centerYAnchor constraintEqualToAnchor:toolsRow.centerYAnchor],

        [self.mixPillButton.leadingAnchor constraintEqualToAnchor:self.selectButton.trailingAnchor constant:8],
        [self.mixPillButton.centerYAnchor constraintEqualToAnchor:toolsRow.centerYAnchor],

        [self.removeSelectedButton.leadingAnchor constraintEqualToAnchor:self.selectButton.trailingAnchor constant:8],
        [self.removeSelectedButton.centerYAnchor constraintEqualToAnchor:toolsRow.centerYAnchor],

        [self.smartReorderButton.trailingAnchor constraintEqualToAnchor:toolsRow.trailingAnchor],
        [self.smartReorderButton.centerYAnchor constraintEqualToAnchor:toolsRow.centerYAnchor],

        [self.tableView.topAnchor constraintEqualToAnchor:toolsRow.bottomAnchor constant:8],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (UIButton *)pillButtonWithTitle:(NSString *)title fg:(UIColor *)fg bg:(UIColor *)bg action:(SEL)sel {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.title = title;
    cfg.baseForegroundColor = fg;
    cfg.background.backgroundColor = bg;
    cfg.background.cornerRadius = 16;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 13, 6, 13);
    cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
        NSMutableDictionary *d = [attrs mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        return d;
    };
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.configuration = cfg;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)runAnalysisPass {
    __weak typeof(self) weakSelf = self;
    [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTracks:self.tracks progress:^(NSUInteger completed, NSUInteger total, SGMixTrack *updated) {
        typeof(self) s = weakSelf;
        if (!s) return;
        for (NSUInteger i = 0; i < s.tracks.count; i++) {
            if ([s.tracks[i].trackID isEqualToString:updated.trackID]) {
                s.tracks[i] = updated;
                break;
            }
        }
        s.subtitleLabel.text = (completed < total)
            ? [NSString stringWithFormat:@"Analyzing %lu/%lu • BPM & Camelot...", (unsigned long)completed, (unsigned long)total]
            : [NSString stringWithFormat:@"%lu songs • Harmonic AutoMix Ready", (unsigned long)s.tracks.count];
        [s.tableView reloadData];
    } completion:nil];
}

#pragma mark - Undo / Redo & UI Refresh

- (void)pushUndoSnapshot {
    [self.undoStack addObject:[self.tracks copy]];
    if (self.undoStack.count > 25) [self.undoStack removeObjectAtIndex:0];
    [self.redoStack removeAllObjects];
    [self refreshToolbarState];
}

- (void)refreshToolbarState {
    self.undoButton.enabled = (self.undoStack.count > 0);
    self.undoButton.tintColor = self.undoButton.enabled ? UIColor.whiteColor : [UIColor colorWithWhite:0.35 alpha:1.0];

    self.redoButton.enabled = (self.redoStack.count > 0);
    self.redoButton.tintColor = self.redoButton.enabled ? UIColor.whiteColor : [UIColor colorWithWhite:0.35 alpha:1.0];

    UIButtonConfiguration *selCfg = self.selectButton.configuration;
    selCfg.title = self.multiSelectMode ? @"Done" : @"Select";
    selCfg.background.backgroundColor = self.multiSelectMode ? UIColor.whiteColor : [UIColor colorWithWhite:0.16 alpha:1.0];
    selCfg.baseForegroundColor = self.multiSelectMode ? UIColor.blackColor : UIColor.whiteColor;
    self.selectButton.configuration = selCfg;

    UIButtonConfiguration *mixCfg = self.mixPillButton.configuration;
    mixCfg.title = self.mixActive ? @"Mix On" : @"Mix Off";
    mixCfg.background.strokeWidth = self.mixActive ? 1.4 : 0.0;
    mixCfg.background.strokeColor = self.mixActive ? [UIColor colorWithWhite:0.92 alpha:0.95] : UIColor.clearColor;
    mixCfg.background.backgroundColor = self.mixActive ? [UIColor colorWithWhite:0.22 alpha:1.0] : [UIColor colorWithWhite:0.14 alpha:1.0];
    self.mixPillButton.configuration = mixCfg;

    self.mixPillButton.hidden = self.multiSelectMode;
    self.removeSelectedButton.hidden = !(self.multiSelectMode && self.selectedIDs.count > 0);
    if (!self.removeSelectedButton.hidden) {
        UIButtonConfiguration *remCfg = self.removeSelectedButton.configuration;
        remCfg.title = [NSString stringWithFormat:@"Remove (%lu)", (unsigned long)self.selectedIDs.count];
        self.removeSelectedButton.configuration = remCfg;
    }

    self.subtitleLabel.text = [NSString stringWithFormat:@"%lu songs • %@",
        (unsigned long)self.tracks.count,
        self.mixActive ? @"Harmonic AutoMix Active" : @"Standard Playback"];
}

#pragma mark - Snippet Audio Preview

- (void)stopSnippetPreview {
    if (self.snippetPlayer) {
        [self.snippetPlayer pause];
        self.snippetPlayer = nil;
    }
    self.previewingTrackID = nil;
}

- (void)togglePreviewForTrack:(SGMixTrack *)track {
    if ([self.previewingTrackID isEqualToString:track.trackID]) {
        [self stopSnippetPreview];
        [self.tableView reloadData];
        return;
    }

    [self stopSnippetPreview];
    self.previewingTrackID = track.trackID;
    [self.tableView reloadData];

    // Pause Spotify main playback while previewing a row snippet
    id<SPTPlayer> player = SGPlayer();
    if (player && !SGPlayerState().isPaused) [player pause:nil];

    __weak typeof(self) weakSelf = self;
    NSString *targetID = [track.trackID copy];
    void (^playSnippetURL)(NSURL *) = ^(NSURL *u) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) s = weakSelf;
            if (!s || ![s.previewingTrackID isEqualToString:targetID] || !u) return;
            [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
            [[AVAudioSession sharedInstance] setActive:YES error:nil];
            s.snippetPlayer = [AVPlayer playerWithURL:u];
            [s.snippetPlayer play];
        });
    };

    [[SGAutoMixAnalyzer sharedAnalyzer] analyzeTrack:track completion:^(SGMixTrack *updated) {
        if (![weakSelf.previewingTrackID isEqualToString:targetID]) return;
        NSURL *localAudio = [[SGAutoMixAnalyzer sharedAnalyzer] cachedAudioFileForTrack:updated];
        if (localAudio) {
            playSnippetURL(localAudio);
            return;
        }
        [[SGMVManager sharedManager] fetchAudioStreamForTrack:updated.title
                                                       artist:updated.artist
                                                   completion:^(NSURL * _Nullable audioURL, NSTimeInterval dur) {
            if (audioURL) {
                playSnippetURL(audioURL);
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (![weakSelf.previewingTrackID isEqualToString:targetID]) return;
                    [weakSelf stopSnippetPreview];
                    [weakSelf.tableView reloadData];
                });
            }
        }];
    }];
}

#pragma mark - Actions

- (void)didTapCancel {
    [self stopSnippetPreview];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didTapSave {
    [self stopSnippetPreview];
    NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:self.tracks.count];
    for (SGMixTrack *t in self.tracks) {
        if (t.trackID.length) [ids addObject:t.trackID];
    }
    SGMixStore *store = [SGMixStore sharedStore];
    [store setPlaylistMixEnabled:self.mixActive forPlaylist:self.snapshot.playlistKey];
    [store setOrderedTrackIDs:ids forPlaylist:self.snapshot.playlistKey];
    SGPlayFeedback(SGFeedbackToggle);
    if (self.onSaveChanges) self.onSaveChanges([self.tracks copy]);
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didTapUndo {
    if (self.undoStack.count == 0) return;
    [self.redoStack addObject:[self.tracks copy]];
    self.tracks = [self.undoStack.lastObject mutableCopy];
    [self.undoStack removeLastObject];
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshToolbarState];
    [self.tableView reloadData];
}

- (void)didTapRedo {
    if (self.redoStack.count == 0) return;
    [self.undoStack addObject:[self.tracks copy]];
    self.tracks = [self.redoStack.lastObject mutableCopy];
    [self.redoStack removeLastObject];
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshToolbarState];
    [self.tableView reloadData];
}

- (void)didTapSelectToggle {
    self.multiSelectMode = !self.multiSelectMode;
    if (!self.multiSelectMode) [self.selectedIDs removeAllObjects];
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshToolbarState];
    [self.tableView reloadData];
}

- (void)didTapMixToggle {
    self.mixActive = !self.mixActive;
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshToolbarState];
    [self.tableView reloadData];
}

- (void)didTapRemoveSelected {
    if (self.selectedIDs.count == 0) return;
    [self pushUndoSnapshot];
    NSMutableArray<SGMixTrack *> *kept = [NSMutableArray arrayWithCapacity:self.tracks.count];
    for (SGMixTrack *t in self.tracks) {
        if (![self.selectedIDs containsObject:t.trackID]) [kept addObject:t];
    }
    self.tracks = kept;
    [self.selectedIDs removeAllObjects];
    self.multiSelectMode = NO;
    SGPlayFeedback(SGFeedbackGrab);
    [self refreshToolbarState];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)didTapSmartReorder {
    [self pushUndoSnapshot];
    if (self.multiSelectMode && self.selectedIDs.count >= 2) {
        NSMutableArray<SGMixTrack *> *subset = [NSMutableArray array];
        NSMutableArray<NSNumber *> *indices = [NSMutableArray array];
        for (NSUInteger i = 0; i < self.tracks.count; i++) {
            if ([self.selectedIDs containsObject:self.tracks[i].trackID]) {
                [subset addObject:self.tracks[i]];
                [indices addObject:@(i)];
            }
        }
        NSArray<SGMixTrack *> *orderedSub = [SGMixPlanner smartReorderTracks:subset];
        for (NSUInteger j = 0; j < indices.count && j < orderedSub.count; j++) {
            self.tracks[indices[j].unsignedIntegerValue] = orderedSub[j];
        }
    } else {
        self.tracks = [[SGMixPlanner smartReorderTracks:self.tracks] mutableCopy];
    }
    SGPlayFeedback(SGFeedbackGrab);
    [self refreshToolbarState];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationAutomatic];
}

#pragma mark - UITableViewDataSource / Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.tracks.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SGMixPlaylistCell *cell = [tableView dequeueReusableCellWithIdentifier:@"SGMixPlaylistCell" forIndexPath:indexPath];
    SGMixTrack *cur = self.tracks[(NSUInteger)indexPath.row];
    SGMixTrack *next = (indexPath.row + 1 < (NSInteger)self.tracks.count) ? self.tracks[(NSUInteger)indexPath.row + 1] : nil;
    SGMixRecipe *recipe = next ? [[SGMixStore sharedStore] recipeFromTrack:cur toTrack:next] : nil;

    [cell configureTrack:cur
               nextTrack:next
                  recipe:recipe
               editOrder:YES
             multiSelect:self.multiSelectMode
                selected:[self.selectedIDs containsObject:cur.trackID]
               mixActive:self.mixActive
              previewing:[self.previewingTrackID isEqualToString:cur.trackID]];

    __weak typeof(self) weakSelf = self;
    __weak SGMixPlaylistCell *weakCell = cell;
    cell.onTapDelete = ^{
        typeof(self) s = weakSelf;
        SGMixPlaylistCell *c = weakCell;
        if (!s || !c) return;
        NSIndexPath *liveIP = [s.tableView indexPathForCell:c];
        if (!liveIP || (NSUInteger)liveIP.row >= s.tracks.count) return;
        SGMixTrack *target = s.tracks[(NSUInteger)liveIP.row];
        if (s.multiSelectMode) {
            if ([s.selectedIDs containsObject:target.trackID]) [s.selectedIDs removeObject:target.trackID];
            else [s.selectedIDs addObject:target.trackID];
            SGPlayFeedback(SGFeedbackToggle);
            [s refreshToolbarState];
            [s.tableView reloadRowsAtIndexPaths:@[liveIP] withRowAnimation:UITableViewRowAnimationNone];
        } else {
            [s pushUndoSnapshot];
            [s.tracks removeObjectAtIndex:(NSUInteger)liveIP.row];
            SGPlayFeedback(SGFeedbackGrab);
            [s refreshToolbarState];
            [s.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationAutomatic];
        }
    };

    cell.onTapPreview = ^{
        [weakSelf togglePreviewForTrack:cur];
    };

    cell.onTapTransition = ^{
        if (!next) return;
        SGAutoMixEditorViewController *editor = [[SGAutoMixEditorViewController alloc] initWithOutTrack:cur inTrack:next recipe:recipe];
        BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
        editor.modalPresentationStyle = isPad ? UIModalPresentationFormSheet : UIModalPresentationPageSheet;
        if (isPad) editor.preferredContentSize = CGSizeMake(720, 820);
        editor.onSave = ^(SGMixRecipe *saved) {
            [weakSelf.tableView reloadData];
        };
        SGPresentDark(editor);
        [weakSelf presentViewController:editor animated:YES completion:nil];
    };
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!self.multiSelectMode || (NSUInteger)indexPath.row >= self.tracks.count) return;
    SGMixTrack *target = self.tracks[(NSUInteger)indexPath.row];
    if ([self.selectedIDs containsObject:target.trackID]) [self.selectedIDs removeObject:target.trackID];
    else [self.selectedIDs addObject:target.trackID];
    SGPlayFeedback(SGFeedbackToggle);
    [self refreshToolbarState];
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}

#pragma mark - Drag & Drop Reordering

- (NSArray<UIDragItem *> *)tableView:(UITableView *)tableView itemsForBeginningDragSession:(id<UIDragSession>)session atIndexPath:(NSIndexPath *)indexPath {
    if (self.multiSelectMode || (NSUInteger)indexPath.row >= self.tracks.count) return @[];
    SGMixTrack *track = self.tracks[(NSUInteger)indexPath.row];
    NSItemProvider *provider = [[NSItemProvider alloc] initWithObject:track.trackID ?: @""];
    UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:provider];
    item.localObject = track;
    return @[item];
}

- (nullable UIDragPreviewParameters *)tableView:(UITableView *)tableView dragPreviewParametersForRowAtIndexPath:(NSIndexPath *)indexPath {
    UIDragPreviewParameters *params = [UIDragPreviewParameters new];
    params.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1.0];
    return params;
}

- (UITableViewDropProposal *)tableView:(UITableView *)tableView dropSessionDidUpdate:(id<UIDropSession>)session withDestinationIndexPath:(nullable NSIndexPath *)destinationIndexPath {
    if (tableView.hasActiveDrag) {
        return [[UITableViewDropProposal alloc] initWithDropOperation:UIDropOperationMove intent:UITableViewDropIntentInsertAtDestinationIndexPath];
    }
    return [[UITableViewDropProposal alloc] initWithDropOperation:UIDropOperationCancel];
}

- (void)tableView:(UITableView *)tableView performDropWithCoordinator:(id<UITableViewDropCoordinator>)coordinator {
    NSIndexPath *dest = coordinator.destinationIndexPath;
    if (!dest) return;
    id<UITableViewDropItem> dropItem = coordinator.items.firstObject;
    NSIndexPath *src = dropItem.sourceIndexPath;
    if (!src || (NSUInteger)src.row >= self.tracks.count) return;

    [self pushUndoSnapshot];
    SGMixTrack *moved = self.tracks[(NSUInteger)src.row];
    [self.tracks removeObjectAtIndex:(NSUInteger)src.row];
    NSUInteger targetRow = MIN(self.tracks.count, (NSUInteger)dest.row);
    [self.tracks insertObject:moved atIndex:targetRow];
    SGPlayFeedback(SGFeedbackGrab);
    [tableView reloadData];
}

@end
