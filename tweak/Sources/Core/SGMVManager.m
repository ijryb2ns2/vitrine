#import "SGMVManager.h"
#import "SGCore.h"
#import <AVKit/AVKit.h>
#import <JavaScriptCore/JavaScriptCore.h>

NSNotificationName const SGMVManagerStatusDidChangeNotification = @"SGMVManagerStatusDidChangeNotification";
NSNotificationName const SGMVAvailabilityDidChangeNotification = @"SGMVAvailabilityDidChangeNotification";
NSNotificationName const SGMVPlaylistVideoFilterDidChangeNotification = @"SGMVPlaylistVideoFilterDidChangeNotification";

static NSString *const SGKeyMVAvailCache = @"spotifyglass.mv.availCache.v1";

static NSString *const kWebUserAgent =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15";
static NSString *const kIOSUserAgent =
    @"com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)";
static NSString *const kAndroidVRUserAgent =
    @"com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
static NSString *const kWebClientVersion = @"2.20251201.01.00";

static NSArray<NSString *> *PipedMirrors(void) {
    return @[
        @"https://pipedapi.kavin.rocks",
        @"https://api.piped.private.coffee",
        @"https://pipedapi.adminforge.de",
    ];
}

static NSArray<NSString *> *InvidiousMirrors(void) {
    return @[
        @"https://inv.nadeko.net",
        @"https://invidious.fdn.fr",
        @"https://invidious.privacyredirect.com",
    ];
}

@implementation SGMVCandidate
@end

#pragma mark - Text Normalization, Cleaning & Official MV Scoring

static NSString *SGCleanTrackTitleForSearch(NSString *raw) {
    if (!raw.length) return @"";
    static NSRegularExpression *parenRe, *dashRe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        parenRe = [NSRegularExpression regularExpressionWithPattern:
            @"\\s*[\\(\\[](?:feat\\.?|ft\\.?|with|explicit|deluxe|remaster|bonus|radio edit|album version|single version)[^\\)\\]]*[\\)\\]]"
                                                           options:NSRegularExpressionCaseInsensitive
                                                             error:nil];
        dashRe = [NSRegularExpression regularExpressionWithPattern:
            @"\\s*-\\s*(?:remaster(?:ed)?|radio edit|single version|deluxe|bonus|explicit|from\\s+.*).*$"
                                                          options:NSRegularExpressionCaseInsensitive
                                                            error:nil];
    });
    NSString *s = [parenRe stringByReplacingMatchesInString:raw options:0 range:NSMakeRange(0, raw.length) withTemplate:@""];
    s = [dashRe stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@""];
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length ? s : raw;
}

static NSString *SGNormalizeTokenString(NSString *raw) {
    if (!raw.length) return @"";
    NSString *folded = [raw stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch
                                                locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    static NSRegularExpression *nonAlnum;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Preserve Unicode letters & numbers (CJK, accented Latin, Cyrillic, etc.) alongside ASCII!
        nonAlnum = [NSRegularExpression regularExpressionWithPattern:@"[^\\p{L}\\p{N}\\s]+" options:0 error:nil];
    });
    NSString *clean = [nonAlnum stringByReplacingMatchesInString:folded options:0 range:NSMakeRange(0, folded.length) withTemplate:@" "];
    NSArray<NSString *> *parts = [clean componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *p in parts) {
        if (p.length > 0) [kept addObject:p];
    }
    return [kept componentsJoinedByString:@" "];
}

static NSString *SGPrimaryArtistForMV(NSString *raw) {
    if (!raw.length) return @"";
    static NSRegularExpression *sep;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sep = [NSRegularExpression regularExpressionWithPattern:@"\\s*(?:,|&|/|\\bfeat\\.?\\b|\\bft\\.?\\b|\\band\\b|\\bx\\b)\\s*"
                                                       options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSRange r = [sep rangeOfFirstMatchInString:raw options:0 range:NSMakeRange(0, raw.length)];
    NSString *first = (r.location != NSNotFound && r.location > 0) ? [raw substringToIndex:r.location] : raw;
    return [first stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL SGTokenMatches(NSString *haystack, NSString *token) {
    if (!token.length || !haystack.length) return NO;
    // Allow 1-char CJK tokens while requiring >= 2 chars for ASCII words to reduce false hits.
    if (token.length == 1 && [token characterAtIndex:0] < 0x2E80) return NO;
    return [haystack containsString:token];
}

static NSTimeInterval SGParseLengthText(NSString *text) {
    if (!text.length) return 0;
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@":"];
    if (parts.count < 2 || parts.count > 3) return 0;
    NSTimeInterval total = 0;
    for (NSString *part in parts) {
        total = total * 60.0 + part.doubleValue;
    }
    return total;
}

static NSInteger SGScoreMVCandidate(SGMVCandidate *cand,
                                    NSString *trackNorm,
                                    NSString *artistNorm,
                                    NSTimeInterval expectedDuration) {
    NSString *titleNorm = SGNormalizeTokenString(cand.title);
    NSString *chanNorm = SGNormalizeTokenString(cand.channelName);
    NSInteger score = 0;
    BOOL officialFlag = NO;

    NSArray<NSString *> *artistWords = artistNorm.length ? [artistNorm componentsSeparatedByString:@" "] : @[];
    NSInteger artistMatches = 0;
    for (NSString *w in artistWords) {
        if (SGTokenMatches(titleNorm, w) || SGTokenMatches(chanNorm, w)) artistMatches++;
    }
    score += artistMatches * 22;

    NSArray<NSString *> *trackWords = trackNorm.length ? [trackNorm componentsSeparatedByString:@" "] : @[];
    NSInteger trackMatches = 0;
    NSInteger trackCount = 0;
    for (NSString *w in trackWords) {
        if (w.length == 1 && [w characterAtIndex:0] < 0x2E80) continue;
        trackCount++;
        if ([titleNorm containsString:w]) trackMatches++;
    }
    if (trackCount > 0) {
        score += (trackMatches * 50) / trackCount;
        if (trackMatches == 0) score -= 70;
    }

    if ([chanNorm containsString:@"vevo"]) {
        score += 75;
        officialFlag = YES;
    }
    BOOL chanMatchesArtist = (artistNorm.length && [chanNorm containsString:artistNorm]);
    if (!chanMatchesArtist) {
        for (NSString *w in artistWords) {
            if (w.length >= 3 && [chanNorm containsString:w]) { chanMatchesArtist = YES; break; }
        }
    }
    if (chanMatchesArtist) {
        score += 50;
        officialFlag = YES;
    }
    if ([chanNorm hasSuffix:@" topic"] || [cand.channelName hasSuffix:@"- Topic"]) {
        score -= 120;
    }

    if ([titleNorm containsString:@"official music video"]) {
        score += 90;
        officialFlag = YES;
    } else if ([titleNorm containsString:@"official video"]) {
        score += 75;
        officialFlag = YES;
    } else if ([titleNorm containsString:@"official mv"] || [titleNorm containsString:@" m v"] || [titleNorm hasSuffix:@" mv"]) {
        score += 65;
        officialFlag = YES;
    } else if ([titleNorm containsString:@"music video"] || [titleNorm containsString:@"official visualizer"]) {
        score += 45;
        officialFlag = YES;
    }

    NSArray<NSString *> *badTokens = @[@"lyric", @"lyrics", @"official audio", @"audio only", @"karaoke",
                                       @"reaction", @"cover", @"instrumental", @"slowed", @"sped up",
                                       @"nightcore", @"teaser", @"trailer", @"shorts", @"1 hour"];
    for (NSString *bad in badTokens) {
        if ([titleNorm containsString:bad] && ![trackNorm containsString:bad]) score -= 95;
    }
    if ([titleNorm containsString:@" live"] && ![trackNorm containsString:@"live"]) score -= 45;
    if ([titleNorm containsString:@"remix"] && ![trackNorm containsString:@"remix"]) score -= 45;

    if (expectedDuration > 20 && cand.durationSeconds > 5) {
        double diff = fabs(cand.durationSeconds - expectedDuration);
        if (diff <= 15.0) score += 45;
        else if (diff <= 45.0) score += 18;
        else if (cand.durationSeconds < 50.0) score -= 85;
        else if (diff > 180.0) score -= 70;
    } else if (cand.durationSeconds > 0 && cand.durationSeconds < 45.0) {
        score -= 60;
    }

    cand.isOfficial = officialFlag && score > 0;
    return score;
}

#pragma mark - Balanced JS Extraction Helper (JavaScriptCore Cipher)

static NSString *SGExtractBalancedBlock(NSString *source, NSUInteger openBraceIndex) {
    if (openBraceIndex >= source.length || [source characterAtIndex:openBraceIndex] != '{') return nil;
    NSInteger depth = 0;
    BOOL inSingle = NO, inDouble = NO, escaped = NO;
    NSUInteger len = source.length;
    for (NSUInteger i = openBraceIndex; i < len && (i - openBraceIndex) < 20000; i++) {
        unichar c = [source characterAtIndex:i];
        if (escaped) {
            escaped = NO;
            continue;
        }
        if (c == '\\') {
            escaped = YES;
            continue;
        }
        if (inSingle) {
            if (c == '\'') inSingle = NO;
            continue;
        }
        if (inDouble) {
            if (c == '"') inDouble = NO;
            continue;
        }
        if (c == '\'') { inSingle = YES; continue; }
        if (c == '"') { inDouble = YES; continue; }
        if (c == '{') depth++;
        else if (c == '}') {
            depth--;
            if (depth == 0) return [source substringWithRange:NSMakeRange(openBraceIndex, i - openBraceIndex + 1)];
        }
    }
    return nil;
}

static NSDictionary<NSString *, NSString *> *SGParseFormQuery(NSString *query) {
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[pair substringToIndex:eq.location] stringByRemovingPercentEncoding] ?: @"";
        NSString *v = [[pair substringFromIndex:eq.location + 1] stringByRemovingPercentEncoding] ?: @"";
        if (k.length) out[k] = v;
    }
    return out;
}

#pragma mark - SGMVManager

@interface SGMVManager ()
@property (nonatomic, strong, readwrite) AVPlayer *player;
@property (nonatomic, strong, readwrite) AVPlayerLayer *playerLayer;
@property (nonatomic, assign, readwrite) SGMVLoadState loadState;
@property (nonatomic, copy, readwrite, nullable) NSString *currentTrackTitle;
@property (nonatomic, copy, readwrite, nullable) NSString *currentArtistName;
@property (nonatomic, strong, readwrite, nullable) SGMVCandidate *activeCandidate;
@property (nonatomic, copy, readwrite) NSArray<SGMVCandidate *> *candidates;
@property (nonatomic, copy, readwrite, nullable) NSString *resolvedSourceLabel;

@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSURL *> *streamCache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<SGMVCandidate *> *> *searchCache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *playerJSMap; // playerURL -> base.js text
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *availMap;    // availKey -> @(SGMVAvailability)
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *availCompletions;
@property (nonatomic, strong) NSMutableSet<NSString *> *videoFilterPlaylists;
@property (nonatomic, strong) dispatch_semaphore_t availConcurrencySem;
@property (nonatomic, strong) dispatch_queue_t availQueue;
@property (nonatomic, copy, nullable) NSString *currentTrackKey;
@property (nonatomic, strong, nullable) NSURL *currentVideoURL;
@property (atomic, assign) NSUInteger requestToken;
@property (nonatomic, weak, nullable) UIView *attachedView;
@property (nonatomic, assign) BOOL aspectFitMode;
@property (nonatomic, assign) NSTimeInterval lastSyncSeekTarget;
@property (nonatomic, strong) id endObserver;
@end

@implementation SGMVManager

@synthesize isVideoModeEnabled = _isVideoModeEnabled;
@synthesize isStandaloneAudioEnabled = _isStandaloneAudioEnabled;

+ (instancetype)sharedManager {
    static SGMVManager *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[SGMVManager alloc] init];
    });
    return shared;
}

- (instancetype)init {
    if (self = [super init]) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 10.0;
        cfg.timeoutIntervalForResource = 20.0;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _streamCache = [NSMutableDictionary dictionary];
        _searchCache = [NSMutableDictionary dictionary];
        _playerJSMap = [NSMutableDictionary dictionary];
        _availMap = [NSMutableDictionary dictionary];
        _availCompletions = [NSMutableDictionary dictionary];
        _videoFilterPlaylists = [NSMutableSet set];
        _availConcurrencySem = dispatch_semaphore_create(4);
        _availQueue = dispatch_queue_create("com.vitrine.mv.avail", DISPATCH_QUEUE_CONCURRENT);
        _candidates = @[];

        // Load persistent availability cache (7d TTL for hits, 12h TTL for misses)
        NSDictionary *persisted = [NSUserDefaults.standardUserDefaults dictionaryForKey:SGKeyMVAvailCache];
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if ([persisted isKindOfClass:NSDictionary.class]) {
            [persisted enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
                if (![key isKindOfClass:NSString.class] || ![val isKindOfClass:NSDictionary.class]) return;
                BOOL has = [val[@"has"] boolValue];
                NSTimeInterval ts = [val[@"ts"] doubleValue];
                NSTimeInterval ttl = has ? (7.0 * 86400.0) : (12.0 * 3600.0);
                if (now - ts < ttl) {
                    self->_availMap[key] = @(has ? SGMVAvailabilityAvailable : SGMVAvailabilityUnavailable);
                }
            }];
        }

        _player = [[AVPlayer alloc] init];
        _player.muted = YES;
        _player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
        _playerLayer = [AVPlayerLayer playerLayerWithPlayer:_player];
        _playerLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
        _playerLayer.hidden = YES;

        __weak typeof(self) weakSelf = self;
        _endObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf || note.object != strongSelf.player.currentItem) return;
                [strongSelf.player pause];
            });
        }];
    }
    return self;
}

- (void)dealloc {
    if (_endObserver) [[NSNotificationCenter defaultCenter] removeObserver:_endObserver];
}

- (BOOL)isMVFeatureEnabled {
    return SGEnabled(SGKeyMVEnabled);
}

#pragma mark - Playlist Video Filter & Availability Badges

- (NSString *)availabilityKeyForTrack:(NSString *)trackName artist:(nullable NSString *)artistName {
    NSString *cleanTrack = SGNormalizeTokenString(SGCleanTrackTitleForSearch(trackName ?: @""));
    NSString *cleanArtist = SGNormalizeTokenString(artistName ?: @"");
    return [NSString stringWithFormat:@"%@|%@", cleanArtist, cleanTrack];
}

- (SGMVAvailability)availabilityForTrack:(NSString *)trackName artist:(nullable NSString *)artistName {
    if (!trackName.length || ![self isMVFeatureEnabled]) return SGMVAvailabilityUnknown;
    NSString *key = [self availabilityKeyForTrack:trackName artist:artistName];
    @synchronized (self.availMap) {
        NSNumber *n = self.availMap[key];
        if (n) return (SGMVAvailability)n.integerValue;
    }
    return SGMVAvailabilityUnknown;
}

- (void)recordAvailability:(BOOL)available forKey:(NSString *)key {
    if (!key.length) return;
    NSArray *callbacks = nil;
    @synchronized (self.availMap) {
        self.availMap[key] = @(available ? SGMVAvailabilityAvailable : SGMVAvailabilityUnavailable);
        callbacks = [self.availCompletions[key] copy];
        [self.availCompletions removeObjectForKey:key];
    }

    // Persist compact availability cache asynchronously
    static NSObject *availDiskLock;
    static dispatch_once_t lockOnce;
    dispatch_once(&lockOnce, ^{ availDiskLock = [NSObject new]; });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized (availDiskLock) {
            NSMutableDictionary *disk = [[NSUserDefaults.standardUserDefaults dictionaryForKey:SGKeyMVAvailCache] mutableCopy]
                ?: [NSMutableDictionary dictionary];
            if (disk.count > 900) {
                NSArray *keys = disk.allKeys;
                for (NSUInteger i = 0; i < 200 && i < keys.count; i++) [disk removeObjectForKey:keys[i]];
            }
            disk[key] = @{ @"has": @(available), @"ts": @([NSDate date].timeIntervalSince1970) };
            [NSUserDefaults.standardUserDefaults setObject:disk forKey:SGKeyMVAvailCache];
        }
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^cb)(BOOL) in callbacks) cb(available);
        [[NSNotificationCenter defaultCenter] postNotificationName:SGMVAvailabilityDidChangeNotification
                                                            object:self
                                                          userInfo:@{ @"key": key, @"available": @(available) }];
    });
}

- (void)checkMVAvailabilityForTrack:(NSString *)trackName
                             artist:(nullable NSString *)artistName
                         completion:(nullable void (^)(BOOL available))completion {
    if (!trackName.length || ![self isMVFeatureEnabled]) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        return;
    }
    NSString *key = [self availabilityKeyForTrack:trackName artist:artistName];
    @synchronized (self.availMap) {
        NSNumber *cur = self.availMap[key];
        if (cur && cur.integerValue == SGMVAvailabilityAvailable) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); });
            return;
        }
        if (cur && cur.integerValue == SGMVAvailabilityUnavailable) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
            return;
        }
        if (completion) {
            NSMutableArray *list = self.availCompletions[key];
            if (!list) {
                list = [NSMutableArray array];
                self.availCompletions[key] = list;
            }
            [list addObject:[completion copy]];
        }
        if (cur && cur.integerValue == SGMVAvailabilityChecking) return;
        self.availMap[key] = @(SGMVAvailabilityChecking);
    }

    NSString *cleanTrack = SGCleanTrackTitleForSearch(trackName);
    NSString *safeArtist = artistName ?: @"";
    NSString *searchArtist = SGPrimaryArtistForMV(safeArtist);
    if (!searchArtist.length) searchArtist = safeArtist;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.availQueue, ^{
        typeof(self) s = weakSelf;
        if (!s) return;
        dispatch_semaphore_wait(s.availConcurrencySem, DISPATCH_TIME_FOREVER);

        NSString *q1 = [NSString stringWithFormat:@"%@ %@ official music video", searchArtist, cleanTrack];
        [s performInnerTubeSearchWithQuery:q1 track:cleanTrack artist:safeArtist expectedDuration:0 completion:^(NSArray<SGMVCandidate *> *ranked) {
            BOOL hit = (ranked.firstObject && ranked.firstObject.score >= 10);
            if (hit) {
                dispatch_semaphore_signal(s.availConcurrencySem);
                [s recordAvailability:YES forKey:key];
                return;
            }
            // Fallback: check YouTube HTML /results or broad query + iTunes musicVideo search
            NSString *q2 = [NSString stringWithFormat:@"%@ %@", searchArtist, cleanTrack];
            [s performYouTubeWebResultsFallbackWithQuery:q2 track:cleanTrack artist:safeArtist expectedDuration:0 completion:^(NSArray<SGMVCandidate *> *webRanked) {
                BOOL webHit = NO;
                for (SGMVCandidate *c in webRanked) {
                    if (c.score >= 20 || c.isOfficial) { webHit = YES; break; }
                }
                if (webHit) {
                    dispatch_semaphore_signal(s.availConcurrencySem);
                    [s recordAvailability:YES forKey:key];
                    return;
                }
                [s checkITunesMusicVideoExistsForTrack:cleanTrack artist:searchArtist completion:^(BOOL itunesHit) {
                    dispatch_semaphore_signal(s.availConcurrencySem);
                    [s recordAvailability:itunesHit forKey:key];
                }];
            }];
        }];
    });
}

- (BOOL)isPlaylistVideoFilterEnabled:(NSString *)playlistKey {
    if (!playlistKey.length) return NO;
    @synchronized (self.videoFilterPlaylists) {
        return [self.videoFilterPlaylists containsObject:playlistKey];
    }
}

- (void)setPlaylistVideoFilterEnabled:(BOOL)enabled forPlaylist:(NSString *)playlistKey {
    if (!playlistKey.length) return;
    @synchronized (self.videoFilterPlaylists) {
        if (enabled) [self.videoFilterPlaylists addObject:playlistKey];
        else [self.videoFilterPlaylists removeObject:playlistKey];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:SGMVPlaylistVideoFilterDidChangeNotification
                                                            object:self
                                                          userInfo:@{ @"playlistKey": playlistKey, @"enabled": @(enabled) }];
    });
}

- (BOOL)togglePlaylistVideoFilter:(NSString *)playlistKey {
    BOOL next = ![self isPlaylistVideoFilterEnabled:playlistKey];
    [self setPlaylistVideoFilterEnabled:next forPlaylist:playlistKey];
    return next;
}

- (BOOL)hasVideo {
    return self.currentVideoURL != nil && self.loadState == SGMVLoadStateReady;
}

- (NSInteger)preferredQualityHeight {
    NSInteger q = SGInt(SGKeyMVQuality, 1);
    if (q <= 0) return 480;
    if (q == 2) return 1080;
    return 720;
}

#pragma mark - Per-Track Offset Persistence

- (NSTimeInterval)timeOffset {
    if (self.currentTrackKey.length) {
        NSDictionary *dict = [NSUserDefaults.standardUserDefaults dictionaryForKey:SGKeyMVTrackOffsets];
        NSNumber *saved = [dict[self.currentTrackKey] isKindOfClass:NSNumber.class] ? dict[self.currentTrackKey] : nil;
        if (saved) return saved.doubleValue;
    }
    return [NSUserDefaults.standardUserDefaults doubleForKey:SGKeyMVTimeOffset];
}

- (void)setTimeOffset:(NSTimeInterval)timeOffset {
    NSTimeInterval clamped = MAX(-15.0, MIN(15.0, timeOffset));
    if (self.currentTrackKey.length) {
        NSMutableDictionary *dict = [[NSUserDefaults.standardUserDefaults dictionaryForKey:SGKeyMVTrackOffsets] mutableCopy] ?: [NSMutableDictionary dictionary];
        dict[self.currentTrackKey] = @(clamped);
        [NSUserDefaults.standardUserDefaults setObject:dict forKey:SGKeyMVTrackOffsets];
    } else {
        [NSUserDefaults.standardUserDefaults setDouble:clamped forKey:SGKeyMVTimeOffset];
    }
}

#pragma mark - Status & Notifications

- (void)notifyStatusChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:SGMVManagerStatusDidChangeNotification object:self];
    });
}

#pragma mark - Public Fetch API

- (void)fetchMVForTrack:(NSString *)trackName
                 artist:(NSString *)artistName
             completion:(nullable void (^)(BOOL hasVideo))completion {
    [self fetchMVForTrack:trackName artist:artistName expectedDuration:0 completion:completion];
}

- (void)fetchMVForTrack:(NSString *)trackName
                 artist:(NSString *)artistName
       expectedDuration:(NSTimeInterval)duration
             completion:(nullable void (^)(BOOL hasVideo))completion {
    if (![self isMVFeatureEnabled] || !trackName.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.loadState = SGMVLoadStateUnavailable;
            if (completion) completion(NO);
            [self notifyStatusChanged];
        });
        return;
    }

    NSString *safeArtist = artistName ?: @"";
    NSString *key = [NSString stringWithFormat:@"%@ - %@", safeArtist.lowercaseString, trackName.lowercaseString];

    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self.currentTrackKey isEqualToString:key]) {
            if (self.loadState == SGMVLoadStateReady && self.currentVideoURL) {
                if (completion) completion(YES);
                return;
            }
            if (self.loadState == SGMVLoadStateSearching) {
                return;
            }
        }

        self.requestToken++;
        NSUInteger token = self.requestToken;

        self.currentTrackKey = key;
        self.currentTrackTitle = trackName;
        self.currentArtistName = safeArtist;
        self.currentVideoURL = nil;
        self.activeCandidate = nil;
        self.candidates = @[];
        self.resolvedSourceLabel = nil;
        self.loadState = SGMVLoadStateSearching;
        [self.player pause];
        [self.player replaceCurrentItemWithPlayerItem:nil];
        self.playerLayer.hidden = YES;
        [self notifyStatusChanged];

        NSURL *cachedURL = self.streamCache[key];
        NSArray<SGMVCandidate *> *cachedCands = self.searchCache[key];
        if (cachedURL && cachedCands.count) {
            self.candidates = cachedCands;
            self.activeCandidate = cachedCands.firstObject;
            self.resolvedSourceLabel = @"Cached stream";
            [self applyResolvedVideoURL:cachedURL token:token completion:completion];
            return;
        }

        [self searchYouTubeMVForTrack:trackName artist:safeArtist expectedDuration:duration token:token completion:completion];
    });
}

- (void)selectCandidate:(SGMVCandidate *)candidate completion:(nullable void (^)(BOOL hasVideo))completion {
    if (!candidate.videoId.length) {
        if (completion) completion(NO);
        return;
    }
    NSUInteger token = ++self.requestToken;
    self.activeCandidate = candidate;
    self.currentVideoURL = nil;
    self.loadState = SGMVLoadStateSearching;
    [self.player pause];
    self.playerLayer.hidden = YES;
    [self notifyStatusChanged];

    NSString *cacheKey = self.currentTrackKey;
    [self resolveVideoStreamForVideoID:candidate.videoId
                         audioRequired:self.isStandaloneAudioEnabled
                                 token:token
                            completion:^(NSURL * _Nullable url, NSString * _Nullable sourceLabel) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != self.requestToken) return;
            if (url) {
                if (cacheKey.length) self.streamCache[cacheKey] = url;
                self.resolvedSourceLabel = sourceLabel;
                [self applyResolvedVideoURL:url token:token completion:completion];
            } else {
                self.loadState = SGMVLoadStateUnavailable;
                [self notifyStatusChanged];
                if (completion) completion(NO);
            }
        });
    }];
}

#pragma mark - InnerTube + YouTube Web Search + iTunes MV Fallback

- (void)searchYouTubeMVForTrack:(NSString *)track
                         artist:(NSString *)artist
               expectedDuration:(NSTimeInterval)duration
                          token:(NSUInteger)token
                     completion:(nullable void (^)(BOOL hasVideo))completion {
    NSString *cleanTrack = SGCleanTrackTitleForSearch(track);
    NSString *searchArtist = SGPrimaryArtistForMV(artist);
    if (!searchArtist.length) searchArtist = artist ?: @"";
    BOOL officialOnly = SGEnabled(SGKeyMVOfficialOnly);
    NSString *query1 = officialOnly
        ? [NSString stringWithFormat:@"%@ %@ official music video", searchArtist, cleanTrack]
        : [NSString stringWithFormat:@"%@ %@ music video", searchArtist, cleanTrack];

    [self performCombinedYouTubeSearchWithQuery:query1
                                          track:cleanTrack
                                         artist:artist
                               expectedDuration:duration
                                     completion:^(NSArray<SGMVCandidate *> *ranked) {
        if (token != self.requestToken) return;
        if (ranked.count > 0) {
            [self finishSearchWithCandidates:ranked track:cleanTrack artist:artist token:token completion:completion];
            return;
        }
        // Broad fallback without "official music video" so tracks titled just "Artist - Title" or visualizers match!
        NSString *broadQuery = [NSString stringWithFormat:@"%@ %@", searchArtist, cleanTrack];
        [self performCombinedYouTubeSearchWithQuery:broadQuery
                                              track:cleanTrack
                                             artist:artist
                                   expectedDuration:duration
                                         completion:^(NSArray<SGMVCandidate *> *fallbackRanked) {
            if (token != self.requestToken) return;
            if (fallbackRanked.count > 0) {
                [self finishSearchWithCandidates:fallbackRanked track:cleanTrack artist:artist token:token completion:completion];
                return;
            }
            if (SGEnabled(SGKeyMVMirrors)) {
                [self searchPipedMirrorsForQuery:query1 track:cleanTrack artist:searchArtist expectedDuration:duration index:0 token:token completion:completion];
            } else {
                [self fallbackToITunesMVForTrack:cleanTrack artist:searchArtist token:token completion:completion];
            }
        }];
    }];
}

- (void)performCombinedYouTubeSearchWithQuery:(NSString *)query
                                        track:(NSString *)track
                                       artist:(NSString *)artist
                             expectedDuration:(NSTimeInterval)duration
                                   completion:(void (^)(NSArray<SGMVCandidate *> *ranked))completion {
    [self performInnerTubeSearchWithQuery:query track:track artist:artist expectedDuration:duration completion:^(NSArray<SGMVCandidate *> *ranked) {
        if (ranked.count > 0) {
            if (completion) completion(ranked);
            return;
        }
        [self performYouTubeWebResultsFallbackWithQuery:query track:track artist:artist expectedDuration:duration completion:completion];
    }];
}

- (void)performYouTubeWebResultsFallbackWithQuery:(NSString *)query
                                            track:(NSString *)track
                                           artist:(NSString *)artist
                                 expectedDuration:(NSTimeInterval)duration
                                       completion:(void (^)(NSArray<SGMVCandidate *> *ranked))completion {
    NSString *encoded = [query stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: @"";
    NSString *urlStr = [NSString stringWithFormat:@"https://www.youtube.com/results?search_query=%@&sp=EgIQAQ%%253D%%253D", encoded];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(@[]);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"en-US,en;q=0.9" forHTTPHeaderField:@"Accept-Language"];

    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSMutableArray<SGMVCandidate *> *found = [NSMutableArray array];
        if (data && !err) {
            NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (html.length) {
                NSRange marker = [html rangeOfString:@"var ytInitialData = "];
                if (marker.location == NSNotFound) marker = [html rangeOfString:@"window[\"ytInitialData\"] = "];
                if (marker.location != NSNotFound) {
                    NSUInteger start = NSMaxRange(marker);
                    NSRange brace = [html rangeOfString:@"{" options:0 range:NSMakeRange(start, MIN(32, html.length - start))];
                    if (brace.location != NSNotFound) {
                        // Extract balanced JSON object up to 800KB
                        NSInteger depth = 0;
                        BOOL inStr = NO, esc = NO;
                        NSUInteger len = html.length, end = NSNotFound;
                        for (NSUInteger i = brace.location; i < len && (i - brace.location) < 850000; i++) {
                            unichar c = [html characterAtIndex:i];
                            if (esc) { esc = NO; continue; }
                            if (c == '\\') { esc = YES; continue; }
                            if (c == '"') { inStr = !inStr; continue; }
                            if (inStr) continue;
                            if (c == '{') depth++;
                            else if (c == '}') {
                                depth--;
                                if (depth == 0) { end = i; break; }
                            }
                        }
                        if (end != NSNotFound) {
                            NSString *jsonStr = [html substringWithRange:NSMakeRange(brace.location, end - brace.location + 1)];
                            NSData *jsonData = [jsonStr dataUsingEncoding:NSUTF8StringEncoding];
                            id root = jsonData ? [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil] : nil;
                            [self collectVideoRenderersFromNode:root into:found];
                        }
                    }
                }
            }
        }
        NSArray<SGMVCandidate *> *ranked = [self rankCandidates:found track:track artist:artist expectedDuration:duration];
        if (completion) completion(ranked);
    }] resume];
}

- (void)performInnerTubeSearchWithQuery:(NSString *)query
                                  track:(NSString *)track
                                 artist:(NSString *)artist
                       expectedDuration:(NSTimeInterval)duration
                             completion:(void (^)(NSArray<SGMVCandidate *> *ranked))completion {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/search?prettyPrint=false"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"1" forHTTPHeaderField:@"X-YouTube-Client-Name"];
    [req setValue:kWebClientVersion forHTTPHeaderField:@"X-YouTube-Client-Version"];

    NSDictionary *payload = @{
        @"context": @{
            @"client": @{
                @"clientName": @"WEB",
                @"clientVersion": kWebClientVersion,
                @"hl": @"en",
                @"gl": @"US",
            }
        },
        @"query": query,
        @"params": @"EgIQAQ==" // Video filter
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];

    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSMutableArray<SGMVCandidate *> *found = [NSMutableArray array];
        if (data && !err) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            [self collectVideoRenderersFromNode:root into:found];
        }
        NSArray<SGMVCandidate *> *ranked = [self rankCandidates:found track:track artist:artist expectedDuration:duration];
        if (completion) completion(ranked);
    }] resume];
}

- (void)collectVideoRenderersFromNode:(id)node into:(NSMutableArray<SGMVCandidate *> *)out {
    if (out.count >= 12 || !node) return;
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)node) {
            [self collectVideoRenderersFromNode:child into:out];
            if (out.count >= 12) break;
        }
        return;
    }
    if (![node isKindOfClass:NSDictionary.class]) return;
    NSDictionary *dict = (NSDictionary *)node;
    NSDictionary *renderer = [dict[@"videoRenderer"] isKindOfClass:NSDictionary.class]
        ? dict[@"videoRenderer"]
        : ([dict[@"compactVideoRenderer"] isKindOfClass:NSDictionary.class] ? dict[@"compactVideoRenderer"] : nil);
    if (renderer) {
        NSString *vid = [renderer[@"videoId"] isKindOfClass:NSString.class] ? renderer[@"videoId"] : nil;
        if (vid.length == 11) {
            SGMVCandidate *c = [SGMVCandidate new];
            c.videoId = vid;
            c.title = [self extractTextFromYTTextObject:renderer[@"title"]] ?: @"";
            c.channelName = [self extractTextFromYTTextObject:renderer[@"ownerText"]]
                ?: [self extractTextFromYTTextObject:renderer[@"longBylineText"]]
                ?: [self extractTextFromYTTextObject:renderer[@"shortBylineText"]]
                ?: @"";
            NSString *lenText = [self extractTextFromYTTextObject:renderer[@"lengthText"]];
            c.durationSeconds = SGParseLengthText(lenText);
            NSArray *thumbs = [renderer valueForKeyPath:@"thumbnail.thumbnails"];
            if ([thumbs isKindOfClass:NSArray.class] && thumbs.count) {
                NSDictionary *last = thumbs.lastObject;
                if ([last isKindOfClass:NSDictionary.class] && [last[@"url"] isKindOfClass:NSString.class]) {
                    c.thumbnailURL = last[@"url"];
                }
            }
            if (!c.thumbnailURL.length) {
                c.thumbnailURL = [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid];
            }
            if (c.title.length) [out addObject:c];
        }
        return;
    }
    for (id val in dict.allValues) {
        [self collectVideoRenderersFromNode:val into:out];
        if (out.count >= 12) break;
    }
}

- (nullable NSString *)extractTextFromYTTextObject:(id)obj {
    if ([obj isKindOfClass:NSString.class]) return (NSString *)obj;
    if (![obj isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *d = (NSDictionary *)obj;
    if ([d[@"simpleText"] isKindOfClass:NSString.class]) return d[@"simpleText"];
    if ([d[@"runs"] isKindOfClass:NSArray.class]) {
        NSMutableString *s = [NSMutableString string];
        for (id run in (NSArray *)d[@"runs"]) {
            if ([run isKindOfClass:NSDictionary.class] && [run[@"text"] isKindOfClass:NSString.class]) {
                [s appendString:run[@"text"]];
            }
        }
        return s.length ? s : nil;
    }
    return nil;
}

- (NSArray<SGMVCandidate *> *)rankCandidates:(NSArray<SGMVCandidate *> *)candidates
                                       track:(NSString *)track
                                      artist:(NSString *)artist
                            expectedDuration:(NSTimeInterval)expectedDuration {
    NSString *trackNorm = SGNormalizeTokenString(track);
    NSString *artistNorm = SGNormalizeTokenString(artist);
    BOOL officialOnly = SGEnabled(SGKeyMVOfficialOnly);

    NSMutableSet<NSString *> *seenIds = [NSMutableSet set];
    NSMutableArray<SGMVCandidate *> *filtered = [NSMutableArray array];
    NSMutableArray<SGMVCandidate *> *relaxed = [NSMutableArray array];
    for (SGMVCandidate *c in candidates) {
        if (!c.videoId.length || [seenIds containsObject:c.videoId]) continue;
        [seenIds addObject:c.videoId];
        c.score = SGScoreMVCandidate(c, trackNorm, artistNorm, expectedDuration);
        if (c.score >= -85) [relaxed addObject:c];
        if (officialOnly && c.score < -45) continue;
        [filtered addObject:c];
    }
    NSArray<SGMVCandidate *> *pool = filtered.count > 0 ? filtered : relaxed;
    NSMutableArray<SGMVCandidate *> *sorted = [pool mutableCopy];
    [sorted sortUsingComparator:^NSComparisonResult(SGMVCandidate *a, SGMVCandidate *b) {
        if (a.score > b.score) return NSOrderedAscending;
        if (a.score < b.score) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    if (sorted.count > 6) return [sorted subarrayWithRange:NSMakeRange(0, 6)];
    return sorted;
}

- (void)finishSearchWithCandidates:(NSArray<SGMVCandidate *> *)ranked
                             track:(NSString *)track
                            artist:(NSString *)artist
                             token:(NSUInteger)token
                        completion:(nullable void (^)(BOOL hasVideo))completion {
    if (!ranked.count) {
        [self fallbackToITunesMVForTrack:track artist:artist token:token completion:completion];
        return;
    }

    NSString *cacheKey = self.currentTrackKey;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (token != self.requestToken) return;
        self.candidates = ranked;
        self.activeCandidate = ranked.firstObject;
        if (cacheKey.length) self.searchCache[cacheKey] = ranked;
    });

    [self resolveCandidatesSequentially:ranked
                                  index:0
                                  track:track
                                 artist:artist
                               cacheKey:cacheKey
                                  token:token
                             completion:completion];
}

- (void)resolveCandidatesSequentially:(NSArray<SGMVCandidate *> *)ranked
                                index:(NSUInteger)idx
                                track:(NSString *)track
                               artist:(NSString *)artist
                             cacheKey:(nullable NSString *)cacheKey
                                token:(NSUInteger)token
                           completion:(nullable void (^)(BOOL hasVideo))completion {
    if (token != self.requestToken) return;
    if (idx >= ranked.count || idx >= 4) {
        [self fallbackToITunesMVForTrack:track artist:artist token:token completion:completion];
        return;
    }
    SGMVCandidate *cand = ranked[idx];
    [self resolveVideoStreamForVideoID:cand.videoId
                         audioRequired:self.isStandaloneAudioEnabled
                                 token:token
                            completion:^(NSURL * _Nullable url, NSString * _Nullable sourceLabel) {
        if (token != self.requestToken) return;
        if (url) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (token != self.requestToken) return;
                self.activeCandidate = cand;
                if (cacheKey.length) self.streamCache[cacheKey] = url;
                self.resolvedSourceLabel = sourceLabel;
                NSString *availKey = [self availabilityKeyForTrack:self.currentTrackTitle ?: track artist:self.currentArtistName ?: artist];
                [self recordAvailability:YES forKey:availKey];
                [self applyResolvedVideoURL:url token:token completion:completion];
            });
        } else {
            [self resolveCandidatesSequentially:ranked index:idx + 1 track:track artist:artist cacheKey:cacheKey token:token completion:completion];
        }
    }];
}

#pragma mark - iTunes Music Video Fallback

- (void)checkITunesMusicVideoExistsForTrack:(NSString *)track
                                     artist:(NSString *)artist
                                 completion:(void (^)(BOOL exists))completion {
    [self queryITunesMusicVideoForTrack:track artist:artist completion:^(NSURL * _Nullable previewURL) {
        if (completion) completion(previewURL != nil);
    }];
}

- (void)fallbackToITunesMVForTrack:(NSString *)track
                            artist:(NSString *)artist
                             token:(NSUInteger)token
                        completion:(nullable void (^)(BOOL hasVideo))completion {
    [self queryITunesMusicVideoForTrack:track artist:artist completion:^(NSURL * _Nullable previewURL) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != self.requestToken) return;
            if (previewURL) {
                if (self.currentTrackKey.length) self.streamCache[self.currentTrackKey] = previewURL;
                self.resolvedSourceLabel = @"Apple Music Video";
                NSString *availKey = [self availabilityKeyForTrack:self.currentTrackTitle ?: track artist:self.currentArtistName ?: artist];
                [self recordAvailability:YES forKey:availKey];
                [self applyResolvedVideoURL:previewURL token:token completion:completion];
            } else {
                self.loadState = SGMVLoadStateUnavailable;
                [self notifyStatusChanged];
                if (completion) completion(NO);
            }
        });
    }];
}

- (void)queryITunesMusicVideoForTrack:(NSString *)track
                               artist:(NSString *)artist
                           completion:(void (^)(NSURL * _Nullable previewURL))completion {
    NSString *term = [NSString stringWithFormat:@"%@ %@", artist ?: @"", SGCleanTrackTitleForSearch(track ?: @"")];
    NSString *encoded = [term stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: @"";
    NSString *urlStr = [NSString stringWithFormat:@"https://itunes.apple.com/search?term=%@&entity=musicVideo&limit=5", encoded];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(nil);
        return;
    }
    [[self.session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSURL *found = nil;
        if (data && !err) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *results = [root isKindOfClass:NSDictionary.class] && [root[@"results"] isKindOfClass:NSArray.class] ? root[@"results"] : nil;
            NSString *tNorm = SGNormalizeTokenString(SGCleanTrackTitleForSearch(track ?: @""));
            NSString *aNorm = SGNormalizeTokenString(artist ?: @"");
            for (id item in results) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *pUrl = [item[@"previewUrl"] isKindOfClass:NSString.class] ? item[@"previewUrl"] : nil;
                if (!pUrl.length) continue;
                NSString *rTrack = SGNormalizeTokenString([item[@"trackName"] isKindOfClass:NSString.class] ? item[@"trackName"] : @"");
                NSString *rArt = SGNormalizeTokenString([item[@"artistName"] isKindOfClass:NSString.class] ? item[@"artistName"] : @"");
                BOOL trackOK = (!tNorm.length || [rTrack containsString:tNorm] || [tNorm containsString:rTrack]);
                BOOL artistOK = (!aNorm.length || [rArt containsString:aNorm] || [aNorm containsString:rArt]);
                if (trackOK && artistOK) {
                    found = [NSURL URLWithString:pUrl];
                    break;
                }
            }
        }
        if (completion) completion(found);
    }] resume];
}

#pragma mark - Mirror Search Fallback (Piped)

- (void)searchPipedMirrorsForQuery:(NSString *)query
                             track:(NSString *)track
                            artist:(NSString *)artist
                  expectedDuration:(NSTimeInterval)duration
                             index:(NSUInteger)idx
                             token:(NSUInteger)token
                        completion:(nullable void (^)(BOOL hasVideo))completion {
    NSArray<NSString *> *mirrors = PipedMirrors();
    if (idx >= mirrors.count) {
        [self fallbackToITunesMVForTrack:track artist:artist token:token completion:completion];
        return;
    }

    NSString *encoded = [query stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    NSString *urlStr = [NSString stringWithFormat:@"%@/search?q=%@&filter=videos", mirrors[idx], encoded];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self searchPipedMirrorsForQuery:query track:track artist:artist expectedDuration:duration index:idx + 1 token:token completion:completion];
        return;
    }

    [[self.session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (token != self.requestToken) return;
        NSMutableArray<SGMVCandidate *> *parsed = [NSMutableArray array];
        if (data && !err) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *items = [root isKindOfClass:NSDictionary.class] && [root[@"items"] isKindOfClass:NSArray.class] ? root[@"items"] : nil;
            for (id item in items) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *rel = [item[@"url"] isKindOfClass:NSString.class] ? item[@"url"] : nil;
                NSRange r = [rel rangeOfString:@"v="];
                if (r.location == NSNotFound) continue;
                NSString *vid = [rel substringFromIndex:NSMaxRange(r)];
                if (vid.length > 11) vid = [vid substringToIndex:11];
                if (vid.length != 11) continue;
                SGMVCandidate *c = [SGMVCandidate new];
                c.videoId = vid;
                c.title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : @"";
                c.channelName = [item[@"uploaderName"] isKindOfClass:NSString.class] ? item[@"uploaderName"] : @"";
                c.durationSeconds = [item[@"duration"] isKindOfClass:NSNumber.class] ? [item[@"duration"] doubleValue] : 0;
                c.thumbnailURL = [item[@"thumbnail"] isKindOfClass:NSString.class] ? item[@"thumbnail"] : nil;
                [parsed addObject:c];
            }
        }
        NSArray<SGMVCandidate *> *ranked = [self rankCandidates:parsed track:track artist:artist expectedDuration:duration];
        if (ranked.count > 0) {
            [self finishSearchWithCandidates:ranked track:track artist:artist token:token completion:completion];
        } else {
            [self searchPipedMirrorsForQuery:query track:track artist:artist expectedDuration:duration index:idx + 1 token:token completion:completion];
        }
    }] resume];
}

#pragma mark - Multi-Client Stream Resolution (AndroidVR -> iOS -> WatchHTML -> TV -> MWEB -> Web+JSC -> Mirrors)

- (void)resolveVideoStreamForVideoID:(NSString *)videoId
                       audioRequired:(BOOL)audioRequired
                               token:(NSUInteger)token
                          completion:(void (^)(NSURL * _Nullable url, NSString * _Nullable sourceLabel))completion {
    [self fetchInnerTubePlayerForVideoID:videoId clientKind:2 completion:^(NSDictionary * _Nullable vrJSON) {
        if (token != self.requestToken) return;
        NSURL *u1 = [self extractBestVideoURLFromPlayerJSON:vrJSON audioRequired:audioRequired];
        if (u1) {
            if (completion) completion(u1, @"YouTube VR");
            return;
        }
        [self fetchInnerTubePlayerForVideoID:videoId clientKind:0 completion:^(NSDictionary * _Nullable iosJSON) {
            if (token != self.requestToken) return;
            NSURL *u2 = [self extractBestVideoURLFromPlayerJSON:iosJSON audioRequired:audioRequired];
            if (u2) {
                if (completion) completion(u2, @"YouTube iOS");
                return;
            }
            [self resolveViaWatchHTMLForVideoID:videoId audioRequired:audioRequired audioOnly:NO completion:^(NSURL * _Nullable htmlURL, NSTimeInterval unusedDur) {
                if (token != self.requestToken) return;
                if (htmlURL) {
                    if (completion) completion(htmlURL, @"YouTube Watch");
                    return;
                }
                [self fetchInnerTubePlayerForVideoID:videoId clientKind:1 completion:^(NSDictionary * _Nullable tvJSON) {
                    if (token != self.requestToken) return;
                    NSURL *u3 = [self extractBestVideoURLFromPlayerJSON:tvJSON audioRequired:audioRequired];
                    if (u3) {
                        if (completion) completion(u3, @"YouTube TV");
                        return;
                    }
                    [self fetchInnerTubePlayerForVideoID:videoId clientKind:4 completion:^(NSDictionary * _Nullable mwebJSON) {
                        if (token != self.requestToken) return;
                        NSURL *u4 = [self extractBestVideoURLFromPlayerJSON:mwebJSON audioRequired:audioRequired];
                        if (u4) {
                            if (completion) completion(u4, @"YouTube MWeb");
                            return;
                        }
                        [self resolveViaWebAndJavaScriptCoreForVideoID:videoId
                                                         audioRequired:audioRequired
                                                             audioOnly:NO
                                                            completion:^(NSURL * _Nullable webURL, NSTimeInterval unusedDur2) {
                            if (token != self.requestToken) return;
                            if (webURL) {
                                if (completion) completion(webURL, @"YouTube Web + JSC");
                                return;
                            }
                            if (SGEnabled(SGKeyMVMirrors)) {
                                [self resolveViaMirrorsForVideoID:videoId audioOnly:NO mirrorIndex:0 token:token completion:^(NSURL * _Nullable mirrorURL, NSString * _Nullable label, NSTimeInterval unused) {
                                    if (completion) completion(mirrorURL, label);
                                }];
                            } else {
                                if (completion) completion(nil, nil);
                            }
                        }];
                    }];
                }];
            }];
        }];
    }];
}

- (void)fetchInnerTubePlayerForVideoID:(NSString *)videoId
                            clientKind:(NSInteger)kind
                            completion:(void (^)(NSDictionary * _Nullable json))completion {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/player?prettyPrint=false"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];

    NSDictionary *clientDict = nil;
    if (kind == 0) {
        [req setValue:kIOSUserAgent forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"5" forHTTPHeaderField:@"X-YouTube-Client-Name"];
        [req setValue:@"20.10.4" forHTTPHeaderField:@"X-YouTube-Client-Version"];
        clientDict = @{
            @"clientName": @"IOS",
            @"clientVersion": @"20.10.4",
            @"deviceMake": @"Apple",
            @"deviceModel": @"iPhone16,2",
            @"osName": @"iPhone",
            @"osVersion": @"18.3.2.22D82",
            @"hl": @"en",
            @"gl": @"US",
        };
    } else if (kind == 1) {
        [req setValue:@"Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) AppleWebKit/537.36 (KHTML, like Gecko) Version/7.0 TV Safari/537.36" forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"7" forHTTPHeaderField:@"X-YouTube-Client-Name"];
        [req setValue:@"7.20250923.16.00" forHTTPHeaderField:@"X-YouTube-Client-Version"];
        clientDict = @{
            @"clientName": @"TVHTML5",
            @"clientVersion": @"7.20250923.16.00",
            @"hl": @"en",
            @"gl": @"US",
        };
    } else if (kind == 2) {
        [req setValue:kAndroidVRUserAgent forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"28" forHTTPHeaderField:@"X-YouTube-Client-Name"];
        [req setValue:@"1.62.27" forHTTPHeaderField:@"X-YouTube-Client-Version"];
        clientDict = @{
            @"clientName": @"ANDROID_VR",
            @"clientVersion": @"1.62.27",
            @"deviceMake": @"Oculus",
            @"deviceModel": @"Quest 3",
            @"osName": @"Android",
            @"osVersion": @"12L",
            @"androidSdkVersion": @32,
            @"hl": @"en",
            @"gl": @"US",
        };
    } else if (kind == 4) {
        [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1" forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"2" forHTTPHeaderField:@"X-YouTube-Client-Name"];
        [req setValue:kWebClientVersion forHTTPHeaderField:@"X-YouTube-Client-Version"];
        clientDict = @{
            @"clientName": @"MWEB",
            @"clientVersion": kWebClientVersion,
            @"hl": @"en",
            @"gl": @"US",
        };
    } else {
        [req setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"1" forHTTPHeaderField:@"X-YouTube-Client-Name"];
        [req setValue:kWebClientVersion forHTTPHeaderField:@"X-YouTube-Client-Version"];
        clientDict = @{
            @"clientName": @"WEB",
            @"clientVersion": kWebClientVersion,
            @"hl": @"en",
            @"gl": @"US",
        };
    }

    NSMutableDictionary *context = [@{ @"client": clientDict } mutableCopy];
    NSDictionary *body = @{
        @"context": context,
        @"videoId": videoId,
        @"contentCheckOk": @YES,
        @"racyCheckOk": @YES,
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data || err) {
            if (completion) completion(nil);
            return;
        }
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (completion) completion([obj isKindOfClass:NSDictionary.class] ? obj : nil);
    }] resume];
}

- (nullable NSURL *)extractBestVideoURLFromPlayerJSON:(nullable NSDictionary *)json audioRequired:(BOOL)audioRequired {
    if (!json) return nil;
    NSString *status = [json valueForKeyPath:@"playabilityStatus.status"];
    if ([status isKindOfClass:NSString.class] && ![status isEqualToString:@"OK"]) return nil;

    NSDictionary *streaming = [json[@"streamingData"] isKindOfClass:NSDictionary.class] ? json[@"streamingData"] : nil;
    if (!streaming) return nil;

    NSString *hls = [streaming[@"hlsManifestUrl"] isKindOfClass:NSString.class] ? streaming[@"hlsManifestUrl"] : nil;
    if (hls.length) {
        NSURL *u = [NSURL URLWithString:hls];
        if (u) return u;
    }

    NSInteger targetH = [self preferredQualityHeight];
    NSArray *muxed = [streaming[@"formats"] isKindOfClass:NSArray.class] ? streaming[@"formats"] : @[];
    NSDictionary *bestMuxed = nil;
    NSInteger bestMuxedDelta = NSIntegerMax;
    for (id item in muxed) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *uStr = [item[@"url"] isKindOfClass:NSString.class] ? item[@"url"] : nil;
        NSString *mime = [item[@"mimeType"] isKindOfClass:NSString.class] ? item[@"mimeType"] : @"";
        if (!uStr.length || ![mime containsString:@"video/mp4"]) continue;
        NSInteger h = [item[@"height"] isKindOfClass:NSNumber.class] ? [item[@"height"] integerValue] : 360;
        NSInteger delta = labs(h - targetH);
        if (!bestMuxed || delta < bestMuxedDelta || (delta == bestMuxedDelta && h > [bestMuxed[@"height"] integerValue])) {
            bestMuxed = item;
            bestMuxedDelta = delta;
        }
    }
    if (bestMuxed[@"url"]) return [NSURL URLWithString:bestMuxed[@"url"]];

    if (!audioRequired) {
        // Muted player overlay can play crisp video-only H.264 adaptive MP4 directly synced to Spotify audio.
        NSArray *adaptive = [streaming[@"adaptiveFormats"] isKindOfClass:NSArray.class] ? streaming[@"adaptiveFormats"] : @[];
        NSDictionary *bestVideo = nil;
        NSInteger bestDelta = NSIntegerMax;
        for (id item in adaptive) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSString *uStr = [item[@"url"] isKindOfClass:NSString.class] ? item[@"url"] : nil;
            NSString *mime = [item[@"mimeType"] isKindOfClass:NSString.class] ? item[@"mimeType"] : @"";
            if (!uStr.length || ![mime containsString:@"video/mp4"] || ![mime containsString:@"avc1"]) continue;
            NSInteger h = [item[@"height"] isKindOfClass:NSNumber.class] ? [item[@"height"] integerValue] : 0;
            if (h <= 0) continue;
            NSInteger delta = labs(h - targetH);
            if (!bestVideo || delta < bestDelta) {
                bestVideo = item;
                bestDelta = delta;
            }
        }
        if (bestVideo[@"url"]) return [NSURL URLWithString:bestVideo[@"url"]];
    }
    return nil;
}

- (nullable NSURL *)extractBestAudioURLFromPlayerJSON:(nullable NSDictionary *)json outDuration:(NSTimeInterval *)outDur {
    if (!json) return nil;
    NSString *status = [json valueForKeyPath:@"playabilityStatus.status"];
    if ([status isKindOfClass:NSString.class] && ![status isEqualToString:@"OK"]) return nil;
    if (outDur) {
        NSString *lenStr = [json valueForKeyPath:@"videoDetails.lengthSeconds"];
        if ([lenStr isKindOfClass:NSString.class]) *outDur = lenStr.doubleValue;
    }
    NSDictionary *streaming = [json[@"streamingData"] isKindOfClass:NSDictionary.class] ? json[@"streamingData"] : nil;
    NSArray *adaptive = [streaming[@"adaptiveFormats"] isKindOfClass:NSArray.class] ? streaming[@"adaptiveFormats"] : @[];
    for (id item in adaptive) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *uStr = [item[@"url"] isKindOfClass:NSString.class] ? item[@"url"] : nil;
        NSString *mime = [item[@"mimeType"] isKindOfClass:NSString.class] ? item[@"mimeType"] : @"";
        if (uStr.length && [mime containsString:@"audio/mp4"]) {
            return [NSURL URLWithString:uStr];
        }
    }
    return nil;
}

#pragma mark - Watch Page HTML + JavaScriptCore Web Cipher Solver

- (void)resolveViaWatchHTMLForVideoID:(NSString *)videoId
                        audioRequired:(BOOL)audioRequired
                            audioOnly:(BOOL)audioOnly
                           completion:(void (^)(NSURL * _Nullable url, NSTimeInterval duration))completion {
    NSString *watchStr = [NSString stringWithFormat:@"https://www.youtube.com/watch?v=%@&bpctr=9999999999&has_verified=1", videoId];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:watchStr]];
    [req setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"en-US,en;q=0.9" forHTTPHeaderField:@"Accept-Language"];

    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data || err) {
            if (completion) completion(nil, 0);
            return;
        }
        NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!html.length) {
            if (completion) completion(nil, 0);
            return;
        }
        NSDictionary *playerJSON = nil;
        NSRange marker = [html rangeOfString:@"var ytInitialPlayerResponse = "];
        if (marker.location == NSNotFound) marker = [html rangeOfString:@"ytInitialPlayerResponse = "];
        if (marker.location != NSNotFound) {
            NSUInteger start = NSMaxRange(marker);
            NSRange brace = [html rangeOfString:@"{" options:0 range:NSMakeRange(start, MIN(32, html.length - start))];
            if (brace.location != NSNotFound) {
                NSInteger depth = 0;
                BOOL inStr = NO, esc = NO;
                NSUInteger len = html.length, end = NSNotFound;
                for (NSUInteger i = brace.location; i < len && (i - brace.location) < 600000; i++) {
                    unichar c = [html characterAtIndex:i];
                    if (esc) { esc = NO; continue; }
                    if (c == '\\') { esc = YES; continue; }
                    if (c == '"') { inStr = !inStr; continue; }
                    if (inStr) continue;
                    if (c == '{') depth++;
                    else if (c == '}') {
                        depth--;
                        if (depth == 0) { end = i; break; }
                    }
                }
                if (end != NSNotFound) {
                    NSString *jsonStr = [html substringWithRange:NSMakeRange(brace.location, end - brace.location + 1)];
                    id obj = [NSJSONSerialization JSONObjectWithData:[jsonStr dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                    if ([obj isKindOfClass:NSDictionary.class]) playerJSON = obj;
                }
            }
        }
        if (!playerJSON) {
            if (completion) completion(nil, 0);
            return;
        }
        NSTimeInterval dur = 0;
        NSString *lenStr = [playerJSON valueForKeyPath:@"videoDetails.lengthSeconds"];
        if ([lenStr isKindOfClass:NSString.class]) dur = lenStr.doubleValue;

        NSURL *direct = audioOnly
            ? [self extractBestAudioURLFromPlayerJSON:playerJSON outDuration:nil]
            : [self extractBestVideoURLFromPlayerJSON:playerJSON audioRequired:audioRequired];
        if (direct) {
            if (completion) completion(direct, dur);
            return;
        }

        // Check ciphered formats with base.js from the same HTML
        NSString *cipherStr = [self extractBestCipherFromPlayerJSON:playerJSON audioRequired:audioRequired audioOnly:audioOnly];
        if (!cipherStr.length) {
            if (completion) completion(nil, dur);
            return;
        }
        static NSRegularExpression *jsRegex;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            jsRegex = [NSRegularExpression regularExpressionWithPattern:@"\"(/s/player/[^\"']+/base\\.js)\"" options:0 error:nil];
        });
        NSTextCheckingResult *m = [jsRegex firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        if (!m || m.numberOfRanges < 2) {
            if (completion) completion(nil, dur);
            return;
        }
        NSString *fullJSURL = [@"https://www.youtube.com" stringByAppendingString:[html substringWithRange:[m rangeAtIndex:1]]];
        NSString *cachedJS = nil;
        @synchronized (self.playerJSMap) { cachedJS = self.playerJSMap[fullJSURL]; }
        if (cachedJS.length) {
            if (completion) completion([self decipherFormatString:cipherStr usingPlayerJS:cachedJS], dur);
            return;
        }
        NSMutableURLRequest *jsReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:fullJSURL]];
        [jsReq setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];
        [[self.session dataTaskWithRequest:jsReq completionHandler:^(NSData *jsData, NSURLResponse *jsResp, NSError *jsErr) {
            NSString *js = (jsData && !jsErr) ? [[NSString alloc] initWithData:jsData encoding:NSUTF8StringEncoding] : nil;
            if (js.length) {
                @synchronized (self.playerJSMap) { self.playerJSMap[fullJSURL] = js; }
            }
            NSURL *deciphered = js.length ? [self decipherFormatString:cipherStr usingPlayerJS:js] : nil;
            if (completion) completion(deciphered, dur);
        }] resume];
    }] resume];
}

- (nullable NSString *)extractBestCipherFromPlayerJSON:(NSDictionary *)json audioRequired:(BOOL)audioRequired audioOnly:(BOOL)audioOnly {
    NSDictionary *streaming = [json[@"streamingData"] isKindOfClass:NSDictionary.class] ? json[@"streamingData"] : nil;
    NSMutableArray *candidates = [NSMutableArray array];
    if ([streaming[@"formats"] isKindOfClass:NSArray.class]) [candidates addObjectsFromArray:streaming[@"formats"]];
    if ([streaming[@"adaptiveFormats"] isKindOfClass:NSArray.class]) [candidates addObjectsFromArray:streaming[@"adaptiveFormats"]];
    NSDictionary *targetFmt = nil;
    for (id item in candidates) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *mime = [item[@"mimeType"] isKindOfClass:NSString.class] ? item[@"mimeType"] : @"";
        NSString *cipher = [item[@"signatureCipher"] isKindOfClass:NSString.class]
            ? item[@"signatureCipher"]
            : ([item[@"cipher"] isKindOfClass:NSString.class] ? item[@"cipher"] : nil);
        if (!cipher.length) continue;
        if (audioOnly && [mime containsString:@"audio/mp4"]) { targetFmt = item; break; }
        if (!audioOnly && [mime containsString:@"video/mp4"] && (!audioRequired || item[@"audioQuality"])) {
            targetFmt = item;
            if ([item[@"height"] integerValue] >= 720) break;
        }
    }
    return targetFmt[@"signatureCipher"] ?: targetFmt[@"cipher"];
}

- (void)resolveViaWebAndJavaScriptCoreForVideoID:(NSString *)videoId
                                   audioRequired:(BOOL)audioRequired
                                       audioOnly:(BOOL)audioOnly
                                      completion:(void (^)(NSURL * _Nullable url, NSTimeInterval duration))completion {
    [self fetchInnerTubePlayerForVideoID:videoId clientKind:3 completion:^(NSDictionary * _Nullable webJSON) {
        if (!webJSON) {
            if (completion) completion(nil, 0);
            return;
        }
        NSTimeInterval dur = 0;
        NSString *lenStr = [webJSON valueForKeyPath:@"videoDetails.lengthSeconds"];
        if ([lenStr isKindOfClass:NSString.class]) dur = lenStr.doubleValue;

        if (audioOnly) {
            NSURL *directAudio = [self extractBestAudioURLFromPlayerJSON:webJSON outDuration:nil];
            if (directAudio) {
                if (completion) completion(directAudio, dur);
                return;
            }
        } else {
            NSURL *directVideo = [self extractBestVideoURLFromPlayerJSON:webJSON audioRequired:audioRequired];
            if (directVideo) {
                if (completion) completion(directVideo, dur);
                return;
            }
        }

        // Look for ciphered formats that need JavaScriptCore base.js execution
        NSDictionary *streaming = [webJSON[@"streamingData"] isKindOfClass:NSDictionary.class] ? webJSON[@"streamingData"] : nil;
        NSMutableArray *candidates = [NSMutableArray array];
        if ([streaming[@"formats"] isKindOfClass:NSArray.class]) [candidates addObjectsFromArray:streaming[@"formats"]];
        if ([streaming[@"adaptiveFormats"] isKindOfClass:NSArray.class]) [candidates addObjectsFromArray:streaming[@"adaptiveFormats"]];

        NSDictionary *targetFmt = nil;
        for (id item in candidates) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSString *mime = [item[@"mimeType"] isKindOfClass:NSString.class] ? item[@"mimeType"] : @"";
            NSString *cipher = [item[@"signatureCipher"] isKindOfClass:NSString.class]
                ? item[@"signatureCipher"]
                : ([item[@"cipher"] isKindOfClass:NSString.class] ? item[@"cipher"] : nil);
            if (!cipher.length) continue;
            if (audioOnly && [mime containsString:@"audio/mp4"]) { targetFmt = item; break; }
            if (!audioOnly && [mime containsString:@"video/mp4"] && (!audioRequired || item[@"audioQuality"])) {
                targetFmt = item;
                if ([item[@"height"] integerValue] >= 720) break;
            }
        }
        NSString *cipherStr = targetFmt[@"signatureCipher"] ?: targetFmt[@"cipher"];
        if (!cipherStr.length) {
            if (completion) completion(nil, dur);
            return;
        }

        [self fetchPlayerJSForVideoID:videoId completion:^(NSString * _Nullable playerJS) {
            if (!playerJS.length) {
                if (completion) completion(nil, dur);
                return;
            }
            NSURL *deciphered = [self decipherFormatString:cipherStr usingPlayerJS:playerJS];
            if (completion) completion(deciphered, dur);
        }];
    }];
}

- (void)fetchPlayerJSForVideoID:(NSString *)videoId completion:(void (^)(NSString * _Nullable playerJS))completion {
    NSString *watchStr = [NSString stringWithFormat:@"https://www.youtube.com/watch?v=%@&bpctr=9999999999&has_verified=1", videoId];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:watchStr]];
    [req setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];

    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data || err) {
            if (completion) completion(nil);
            return;
        }
        NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!html.length) {
            if (completion) completion(nil);
            return;
        }
        static NSRegularExpression *jsRegex;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            jsRegex = [NSRegularExpression regularExpressionWithPattern:@"\"(/s/player/[^\"']+/base\\.js)\"" options:0 error:nil];
        });
        NSTextCheckingResult *m = [jsRegex firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        if (!m || m.numberOfRanges < 2) {
            if (completion) completion(nil);
            return;
        }
        NSString *relPath = [html substringWithRange:[m rangeAtIndex:1]];
        NSString *fullJSURL = [@"https://www.youtube.com" stringByAppendingString:relPath];
        NSString *cachedJS = nil;
        @synchronized (self.playerJSMap) {
            cachedJS = self.playerJSMap[fullJSURL];
        }
        if (cachedJS.length) {
            if (completion) completion(cachedJS);
            return;
        }

        NSMutableURLRequest *jsReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:fullJSURL]];
        [jsReq setValue:kWebUserAgent forHTTPHeaderField:@"User-Agent"];
        [[self.session dataTaskWithRequest:jsReq completionHandler:^(NSData *jsData, NSURLResponse *jsResp, NSError *jsErr) {
            NSString *js = (jsData && !jsErr) ? [[NSString alloc] initWithData:jsData encoding:NSUTF8StringEncoding] : nil;
            if (js.length) {
                @synchronized (self.playerJSMap) {
                    self.playerJSMap[fullJSURL] = js;
                }
            }
            if (completion) completion(js);
        }] resume];
    }] resume];
}

- (nullable NSURL *)decipherFormatString:(NSString *)cipherStr usingPlayerJS:(NSString *)playerJS {
    NSDictionary<NSString *, NSString *> *params = SGParseFormQuery(cipherStr);
    NSString *rawURL = params[@"url"];
    NSString *sParam = params[@"s"];
    NSString *spParam = params[@"sp"] ?: @"signature";
    if (!rawURL.length || !sParam.length) return nil;

    // 1. Locate signature function
    static NSRegularExpression *sigNameRegex, *sigBodyRegex, *helperCallRegex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sigNameRegex = [NSRegularExpression regularExpressionWithPattern:
            @"\\b[cs]\\s*&&\\s*[adf]\\.set\\([^,]+\\s*,\\s*encodeURIComponent\\(([a-zA-Z0-9$]+)\\(" options:0 error:nil];
        sigBodyRegex = [NSRegularExpression regularExpressionWithPattern:
            @"([a-zA-Z0-9$]{2,})\\s*=\\s*function\\(\\s*a\\s*\\)\\s*\\{\\s*a\\s*=\\s*a\\.split\\(\\s*\"\"\\s*\\)" options:0 error:nil];
        helperCallRegex = [NSRegularExpression regularExpressionWithPattern:
            @"([a-zA-Z0-9$]+)\\.[a-zA-Z0-9$]+\\(a," options:0 error:nil];
    });

    NSString *sigFnName = nil;
    NSTextCheckingResult *mName = [sigNameRegex firstMatchInString:playerJS options:0 range:NSMakeRange(0, playerJS.length)];
    if (mName && mName.numberOfRanges >= 2) sigFnName = [playerJS substringWithRange:[mName rangeAtIndex:1]];

    NSString *fnBlock = nil;
    if (sigFnName.length) {
        NSString *needle = [sigFnName stringByAppendingString:@"=function(a){"];
        NSRange r = [playerJS rangeOfString:needle];
        if (r.location != NSNotFound) {
            fnBlock = SGExtractBalancedBlock(playerJS, r.location + sigFnName.length + 12);
        }
    }
    if (!fnBlock.length) {
        NSTextCheckingResult *mBody = [sigBodyRegex firstMatchInString:playerJS options:0 range:NSMakeRange(0, playerJS.length)];
        if (mBody && mBody.numberOfRanges >= 1) {
            NSRange brace = [playerJS rangeOfString:@"{" options:0 range:NSMakeRange(mBody.range.location, mBody.range.length + 4)];
            if (brace.location != NSNotFound) fnBlock = SGExtractBalancedBlock(playerJS, brace.location);
        }
    }
    if (!fnBlock.length) return nil;

    NSTextCheckingResult *mHelper = [helperCallRegex firstMatchInString:fnBlock options:0 range:NSMakeRange(0, fnBlock.length)];
    if (!mHelper || mHelper.numberOfRanges < 2) return nil;
    NSString *helperName = [fnBlock substringWithRange:[mHelper rangeAtIndex:1]];
    NSString *escName = [NSRegularExpression escapedPatternForString:helperName];
    NSString *helperPattern = [NSString stringWithFormat:@"(?:var|let|const)\\s+%@\\s*=\\s*\\{", escName];
    NSRegularExpression *helperDeclRe = [NSRegularExpression regularExpressionWithPattern:helperPattern options:0 error:nil];
    NSTextCheckingResult *hMatch = [helperDeclRe firstMatchInString:playerJS options:0 range:NSMakeRange(0, playerJS.length)];
    if (!hMatch) return nil;
    NSString *helperBody = SGExtractBalancedBlock(playerJS, NSMaxRange(hMatch.range) - 1);
    if (!helperBody.length) return nil;

    JSContext *ctx = [[JSContext alloc] init];
    ctx.exceptionHandler = ^(JSContext *context, JSValue *exception) {
        SGLog(@"mv jsc: %@", exception);
    };
    NSString *script = [NSString stringWithFormat:@"var %@=%@; var sgSig=function(a)%@;", helperName, helperBody, fnBlock];
    [ctx evaluateScript:script];
    JSValue *fn = ctx[@"sgSig"];
    JSValue *res = [fn callWithArguments:@[sParam]];
    NSString *sig = res.isString ? res.toString : nil;
    if (!sig.length) return nil;

    NSString *escapedSig = [sig stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    NSString *joined = [rawURL containsString:@"?"]
        ? [NSString stringWithFormat:@"%@&%@=%@", rawURL, spParam, escapedSig]
        : [NSString stringWithFormat:@"%@?%@=%@", rawURL, spParam, escapedSig];
    return [NSURL URLWithString:joined];
}

#pragma mark - Piped & Invidious Mirror Fallback

- (void)resolveViaMirrorsForVideoID:(NSString *)videoId
                          audioOnly:(BOOL)audioOnly
                        mirrorIndex:(NSUInteger)idx
                              token:(NSUInteger)token
                         completion:(void (^)(NSURL * _Nullable url, NSString * _Nullable label, NSTimeInterval duration))completion {
    NSArray<NSString *> *piped = PipedMirrors();
    NSArray<NSString *> *invidious = InvidiousMirrors();
    NSUInteger total = piped.count + invidious.count;
    if (idx >= total) {
        if (completion) completion(nil, nil, 0);
        return;
    }

    BOOL isPiped = idx < piped.count;
    NSString *base = isPiped ? piped[idx] : invidious[idx - piped.count];
    NSString *urlStr = isPiped
        ? [NSString stringWithFormat:@"%@/streams/%@", base, videoId]
        : [NSString stringWithFormat:@"%@/api/v1/videos/%@", base, videoId];
    NSURL *reqURL = [NSURL URLWithString:urlStr];
    if (!reqURL) {
        [self resolveViaMirrorsForVideoID:videoId audioOnly:audioOnly mirrorIndex:idx + 1 token:token completion:completion];
        return;
    }

    [[self.session dataTaskWithURL:reqURL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (token != self.requestToken && token != 0) return;
        NSURL *found = nil;
        NSTimeInterval dur = 0;
        if (data && !err) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([root isKindOfClass:NSDictionary.class]) {
                if (isPiped) {
                    dur = [root[@"duration"] isKindOfClass:NSNumber.class] ? [root[@"duration"] doubleValue] : 0;
                    if (audioOnly) {
                        NSArray *audios = [root[@"audioStreams"] isKindOfClass:NSArray.class] ? root[@"audioStreams"] : nil;
                        for (id s in audios) {
                            if ([s isKindOfClass:NSDictionary.class] && [s[@"url"] isKindOfClass:NSString.class]) {
                                found = [NSURL URLWithString:s[@"url"]];
                                break;
                            }
                        }
                    } else {
                        NSString *hls = [root[@"hls"] isKindOfClass:NSString.class] ? root[@"hls"] : nil;
                        if (hls.length) found = [NSURL URLWithString:hls];
                        if (!found) {
                            NSArray *vStreams = [root[@"videoStreams"] isKindOfClass:NSArray.class] ? root[@"videoStreams"] : nil;
                            for (id s in vStreams) {
                                if (![s isKindOfClass:NSDictionary.class] || ![s[@"url"] isKindOfClass:NSString.class]) continue;
                                NSString *q = [s[@"quality"] isKindOfClass:NSString.class] ? s[@"quality"] : @"";
                                BOOL videoOnly = [s[@"videoOnly"] boolValue];
                                if (self.isStandaloneAudioEnabled && videoOnly) continue;
                                found = [NSURL URLWithString:s[@"url"]];
                                if ([q hasPrefix:@"720"] || [q hasPrefix:@"1080"]) break;
                            }
                        }
                    }
                } else {
                    dur = [root[@"lengthSeconds"] isKindOfClass:NSNumber.class] ? [root[@"lengthSeconds"] doubleValue] : 0;
                    if (audioOnly) {
                        NSArray *afmts = [root[@"adaptiveFormats"] isKindOfClass:NSArray.class] ? root[@"adaptiveFormats"] : nil;
                        for (id s in afmts) {
                            if (![s isKindOfClass:NSDictionary.class]) continue;
                            NSString *t = [s[@"type"] isKindOfClass:NSString.class] ? s[@"type"] : @"";
                            if ([t containsString:@"audio/mp4"] && [s[@"url"] isKindOfClass:NSString.class]) {
                                found = [NSURL URLWithString:s[@"url"]];
                                break;
                            }
                        }
                    } else {
                        NSArray *fmts = [root[@"formatStreams"] isKindOfClass:NSArray.class] ? root[@"formatStreams"] : nil;
                        for (id s in fmts) {
                            if ([s isKindOfClass:NSDictionary.class] && [s[@"url"] isKindOfClass:NSString.class]) {
                                found = [NSURL URLWithString:s[@"url"]];
                                NSString *qLabel = [s[@"qualityLabel"] isKindOfClass:NSString.class] ? s[@"qualityLabel"] : @"";
                                if ([qLabel containsString:@"720"]) break;
                            }
                        }
                    }
                }
            }
        }
        if (found) {
            if (completion) completion(found, isPiped ? @"Piped Mirror" : @"Invidious Mirror", dur);
        } else {
            [self resolveViaMirrorsForVideoID:videoId audioOnly:audioOnly mirrorIndex:idx + 1 token:token completion:completion];
        }
    }] resume];
}

#pragma mark - Audio-Only Stream Extraction for AutoMix Analyzer

- (void)fetchAudioStreamForTrack:(NSString *)trackName
                          artist:(NSString *)artistName
                      completion:(void (^)(NSURL * _Nullable audioURL, NSTimeInterval duration))completion {
    if (!trackName.length) {
        if (completion) completion(nil, 0);
        return;
    }
    NSString *cleanTrack = SGCleanTrackTitleForSearch(trackName);
    NSString *query = [NSString stringWithFormat:@"%@ %@ official audio", artistName ?: @"", cleanTrack];
    [self performCombinedYouTubeSearchWithQuery:query
                                          track:cleanTrack
                                         artist:artistName ?: @""
                               expectedDuration:0
                                     completion:^(NSArray<SGMVCandidate *> *ranked) {
        SGMVCandidate *cand = ranked.firstObject;
        if (!cand.videoId.length) {
            if (completion) completion(nil, 0);
            return;
        }
        [self fetchInnerTubePlayerForVideoID:cand.videoId clientKind:2 completion:^(NSDictionary * _Nullable vrJSON) {
            NSTimeInterval dur = cand.durationSeconds;
            NSURL *u = [self extractBestAudioURLFromPlayerJSON:vrJSON outDuration:&dur];
            if (u) {
                if (completion) completion(u, dur);
                return;
            }
            [self fetchInnerTubePlayerForVideoID:cand.videoId clientKind:0 completion:^(NSDictionary * _Nullable iosJSON) {
                NSTimeInterval dur2 = cand.durationSeconds;
                NSURL *u2 = [self extractBestAudioURLFromPlayerJSON:iosJSON outDuration:&dur2];
                if (u2) {
                    if (completion) completion(u2, dur2);
                    return;
                }
                [self resolveViaWatchHTMLForVideoID:cand.videoId audioRequired:YES audioOnly:YES completion:^(NSURL * _Nullable htmlAudio, NSTimeInterval durHtml) {
                    if (htmlAudio) {
                        if (completion) completion(htmlAudio, durHtml > 0 ? durHtml : cand.durationSeconds);
                        return;
                    }
                    [self resolveViaWebAndJavaScriptCoreForVideoID:cand.videoId audioRequired:YES audioOnly:YES completion:^(NSURL * _Nullable webAudio, NSTimeInterval dur3) {
                        if (webAudio) {
                            if (completion) completion(webAudio, dur3 > 0 ? dur3 : cand.durationSeconds);
                            return;
                        }
                        [self resolveViaMirrorsForVideoID:cand.videoId audioOnly:YES mirrorIndex:0 token:0 completion:^(NSURL * _Nullable mirrorAudio, NSString * _Nullable label, NSTimeInterval dur4) {
                            if (completion) completion(mirrorAudio, dur4 > 0 ? dur4 : cand.durationSeconds);
                        }];
                    }];
                }];
            }];
        }];
    }];
}

#pragma mark - AVPlayer Lifecycle & Synchronization

- (void)applyResolvedVideoURL:(NSURL *)url
                        token:(NSUInteger)token
                   completion:(nullable void (^)(BOOL hasVideo))completion {
    if (token != self.requestToken) return;
    self.currentVideoURL = url;
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    [self.player replaceCurrentItemWithPlayerItem:item];
    self.player.muted = !self.isStandaloneAudioEnabled;
    self.loadState = SGMVLoadStateReady;

    if (self.isVideoModeEnabled && self.attachedView) {
        self.playerLayer.hidden = NO;
        [self.player play];
    } else {
        self.playerLayer.hidden = YES;
        [self.player pause];
    }
    [self notifyStatusChanged];
    if (completion) completion(YES);
}

- (void)attachToContainerView:(UIView *)containerView {
    [self attachLayerToView:containerView aspectFit:NO];
}

- (void)attachLayerToView:(UIView *)containerView aspectFit:(BOOL)aspectFit {
    if (!containerView) return;
    void (^apply)(void) = ^{
        self.attachedView = containerView;
        self.aspectFitMode = aspectFit;
        self.playerLayer.videoGravity = aspectFit ? AVLayerVideoGravityResizeAspect : AVLayerVideoGravityResizeAspectFill;
        if (self.playerLayer.superlayer != containerView.layer) {
            [self.playerLayer removeFromSuperlayer];
            [containerView.layer addSublayer:self.playerLayer];
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.playerLayer.frame = containerView.bounds;
        [CATransaction commit];
        self.playerLayer.hidden = !(self.isVideoModeEnabled && self.currentVideoURL != nil);
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

- (void)detach {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.player pause];
        self.playerLayer.hidden = YES;
        [self.playerLayer removeFromSuperlayer];
        self.attachedView = nil;
    });
}

- (void)setStandaloneAudioEnabled:(BOOL)enabled {
    _isStandaloneAudioEnabled = enabled;
    self.player.muted = !enabled;
}

- (void)setVideoModeEnabled:(BOOL)enabled {
    _isVideoModeEnabled = enabled;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (enabled && self.currentVideoURL && self.attachedView) {
            self.playerLayer.hidden = NO;
            [self.player play];
        } else {
            self.playerLayer.hidden = YES;
            [self.player pause];
        }
        [self notifyStatusChanged];
    });
}

- (void)toggleVideoMode {
    [self setVideoModeEnabled:!self.isVideoModeEnabled];
}

- (void)seekToTime:(NSTimeInterval)seconds {
    if (!self.player.currentItem) return;
    CMTime target = CMTimeMakeWithSeconds(MAX(0, seconds), 600);
    [self.player seekToTime:target toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
}

- (void)syncWithPlaybackPosition:(NSTimeInterval)seconds isPlaying:(BOOL)isPlaying {
    if (!self.isVideoModeEnabled || !self.player.currentItem || self.isStandaloneAudioEnabled) return;
    if (self.player.currentItem.status != AVPlayerItemStatusReadyToPlay) return;

    if (isPlaying) {
        if (self.player.rate == 0.0f) [self.player play];
    } else {
        if (self.player.rate != 0.0f) [self.player pause];
    }

    NSTimeInterval targetTime = MAX(0.0, seconds + self.timeOffset);
    NSTimeInterval currentVideoTime = CMTimeGetSeconds(self.player.currentTime);
    if (isfinite(currentVideoTime) && fabs(currentVideoTime - targetTime) > 0.75) {
        if (fabs(targetTime - self.lastSyncSeekTarget) > 0.25) {
            self.lastSyncSeekTarget = targetTime;
            CMTime seekCM = CMTimeMakeWithSeconds(targetTime, 600);
            [self.player seekToTime:seekCM toleranceBefore:CMTimeMake(100, 600) toleranceAfter:CMTimeMake(100, 600)];
        }
    }
}

#pragma mark - Fullscreen & Candidate Picker UI (iPhone & iPad)

- (void)presentFullscreenMVFrom:(UIViewController *)presenter {
    if (!presenter || !self.currentVideoURL) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        AVPlayerViewController *avvc = [[AVPlayerViewController alloc] init];
        avvc.player = self.player;
        avvc.showsPlaybackControls = YES;
        avvc.allowsPictureInPicturePlayback = YES;
        avvc.canStartPictureInPictureAutomaticallyFromInline = YES;
        avvc.modalPresentationStyle = UIModalPresentationFullScreen;
        SGPresentDark(avvc);
        self.isVideoModeEnabled = YES;
        [self.player play];
        [presenter presentViewController:avvc animated:YES completion:nil];
    });
}

- (void)presentCandidatePickerFrom:(UIViewController *)presenter {
    [self presentCandidatePickerFrom:presenter sourceView:nil];
}

- (void)presentCandidatePickerFrom:(UIViewController *)presenter sourceView:(nullable UIView *)sourceView {
    if (!presenter) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *title = self.currentTrackTitle.length
            ? [NSString stringWithFormat:@"Music Video: %@", self.currentTrackTitle]
            : @"Music Video Options";
        NSString *sub = self.resolvedSourceLabel.length
            ? [NSString stringWithFormat:@"Source: %@ • Offset: %+.1fs", self.resolvedSourceLabel, self.timeOffset]
            : [NSString stringWithFormat:@"Offset: %+.1fs", self.timeOffset];

        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title
                                                                       message:sub
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        if (self.currentVideoURL) {
            [sheet addAction:[UIAlertAction actionWithTitle:@"Expand Fullscreen Video" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [self presentFullscreenMVFrom:presenter];
            }]];
        }

        [sheet addAction:[UIAlertAction actionWithTitle:@"Sync Offset -0.5s" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self.timeOffset = self.timeOffset - 0.5;
            [self notifyStatusChanged];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Sync Offset +0.5s" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self.timeOffset = self.timeOffset + 0.5;
            [self notifyStatusChanged];
        }]];

        for (SGMVCandidate *cand in self.candidates) {
            BOOL active = [cand.videoId isEqualToString:self.activeCandidate.videoId];
            NSString *prefix = active ? @"✓ " : @"";
            NSString *badge = cand.isOfficial ? @"[Official] " : @"";
            NSString *label = [NSString stringWithFormat:@"%@%@%@ — %@", prefix, badge, cand.title, cand.channelName];
            [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                self.isVideoModeEnabled = YES;
                [self selectCandidate:cand completion:nil];
            }]];
        }

        [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        // Required for iPad popover presentation!
        if (sheet.popoverPresentationController) {
            if (sourceView && sourceView.window) {
                sheet.popoverPresentationController.sourceView = sourceView;
                sheet.popoverPresentationController.sourceRect = sourceView.bounds;
                sheet.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionAny;
            } else {
                sheet.popoverPresentationController.sourceView = presenter.view;
                sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
                sheet.popoverPresentationController.permittedArrowDirections = 0;
            }
        }
        SGPresentDark(sheet);
        [presenter presentViewController:sheet animated:YES completion:nil];
    });
}

@end
