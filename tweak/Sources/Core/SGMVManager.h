#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

#define SGKeyMVEnabled @"spotifyglass.mv.enabled"
#define SGKeyMVOfficialOnly @"spotifyglass.mv.officialOnly"
#define SGKeyMVQuality @"spotifyglass.mv.quality"         // 0 = 480p, 1 = 720p (default), 2 = 1080p
#define SGKeyMVMirrors @"spotifyglass.mv.mirrors"
#define SGKeyMVTimeOffset @"spotifyglass.mv.offset"
#define SGKeyMVTrackOffsets @"spotifyglass.mv.trackOffsets"
#define SGKeyHidePlaylistVideo @"spotifyglass.hide.playlistVideo"

extern NSNotificationName const SGMVManagerStatusDidChangeNotification;
extern NSNotificationName const SGMVAvailabilityDidChangeNotification;
extern NSNotificationName const SGMVPlaylistVideoFilterDidChangeNotification;

typedef NS_ENUM(NSInteger, SGMVLoadState) {
    SGMVLoadStateIdle = 0,
    SGMVLoadStateSearching,
    SGMVLoadStateReady,
    SGMVLoadStateUnavailable,
};

typedef NS_ENUM(NSInteger, SGMVAvailability) {
    SGMVAvailabilityUnknown = 0,
    SGMVAvailabilityChecking,
    SGMVAvailabilityAvailable,
    SGMVAvailabilityUnavailable,
};

@interface SGMVCandidate : NSObject
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *channelName;
@property (nonatomic, assign) NSTimeInterval durationSeconds;
@property (nonatomic, copy, nullable) NSString *thumbnailURL;
@property (nonatomic, assign) NSInteger score;
@property (nonatomic, assign) BOOL isOfficial;
@end

@interface SGMVManager : NSObject

@property (nonatomic, strong, readonly) AVPlayer *player;
@property (nonatomic, strong, readonly) AVPlayerLayer *playerLayer;
@property (nonatomic, assign, readonly) SGMVLoadState loadState;
@property (nonatomic, assign, readonly) BOOL hasVideo;
@property (nonatomic, assign, setter=setVideoModeEnabled:) BOOL isVideoModeEnabled;
@property (nonatomic, assign, setter=setStandaloneAudioEnabled:) BOOL isStandaloneAudioEnabled;
@property (nonatomic, assign) NSTimeInterval timeOffset;
@property (nonatomic, copy, readonly, nullable) NSString *currentTrackTitle;
@property (nonatomic, copy, readonly, nullable) NSString *currentArtistName;
@property (nonatomic, strong, readonly, nullable) SGMVCandidate *activeCandidate;
@property (nonatomic, copy, readonly) NSArray<SGMVCandidate *> *candidates;
@property (nonatomic, copy, readonly, nullable) NSString *resolvedSourceLabel;

+ (instancetype)sharedManager;

- (void)fetchMVForTrack:(NSString *)trackName
                 artist:(NSString *)artistName
             completion:(nullable void (^)(BOOL hasVideo))completion;

- (void)fetchMVForTrack:(NSString *)trackName
                 artist:(NSString *)artistName
       expectedDuration:(NSTimeInterval)duration
             completion:(nullable void (^)(BOOL hasVideo))completion;

- (void)selectCandidate:(SGMVCandidate *)candidate
             completion:(nullable void (^)(BOOL hasVideo))completion;

// Resolves a direct AAC/M4A audio-only stream URL for on-device AutoMix waveform/beat analysis.
- (void)fetchAudioStreamForTrack:(NSString *)trackName
                          artist:(NSString *)artistName
                      completion:(void (^)(NSURL * _Nullable audioURL, NSTimeInterval duration))completion;

- (void)attachToContainerView:(UIView *)containerView;
- (void)attachLayerToView:(UIView *)containerView aspectFit:(BOOL)aspectFit;
- (void)detach;

- (void)syncWithPlaybackPosition:(NSTimeInterval)seconds isPlaying:(BOOL)isPlaying;
- (void)seekToTime:(NSTimeInterval)seconds;
- (void)toggleVideoMode;

// Returns YES if MV feature is enabled in Mod Settings.
- (BOOL)isMVFeatureEnabled;

// Lightweight cached MV availability check for playlist row badges & inline video filtering.
- (SGMVAvailability)availabilityForTrack:(NSString *)trackName artist:(nullable NSString *)artistName;
- (void)checkMVAvailabilityForTrack:(NSString *)trackName
                             artist:(nullable NSString *)artistName
                         completion:(nullable void (^)(BOOL available))completion;

// Inline playlist Video filter mode (keeps only tracks with a music video in the playlist).
- (BOOL)isPlaylistVideoFilterEnabled:(NSString *)playlistKey;
- (void)setPlaylistVideoFilterEnabled:(BOOL)enabled forPlaylist:(NSString *)playlistKey;
- (BOOL)togglePlaylistVideoFilter:(NSString *)playlistKey;

// Presents a responsive fullscreen MV viewer (adaptive for iPhone & iPad, with PiP on iPad).
- (void)presentFullscreenMVFrom:(UIViewController *)presenter;
// Presents an action sheet to switch between candidate YouTube videos or adjust time offset.
- (void)presentCandidatePickerFrom:(UIViewController *)presenter;
- (void)presentCandidatePickerFrom:(UIViewController *)presenter sourceView:(nullable UIView *)sourceView;

@end

NS_ASSUME_NONNULL_END
