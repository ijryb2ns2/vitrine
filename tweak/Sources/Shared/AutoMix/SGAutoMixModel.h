#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#define SGKeyAutoMixStudio @"spotifyglass.automix.studio"
#define SGKeyAutoMixDualCover @"spotifyglass.automix.dualcover"

extern NSNotificationName const SGAutoMixTransitionNotification;
extern NSNotificationName const SGMixPlaylistStateDidChangeNotification;
// userInfo keys for SGAutoMixTransitionNotification:
// @"active" (NSNumber BOOL), @"progress" (NSNumber double 0..1),
// @"outgoingImage" (UIImage nullable), @"incomingImage" (UIImage nullable),
// @"outgoingTitle" (NSString nullable), @"incomingTitle" (NSString nullable)

typedef struct {
    float low;
    float mid;
    float high;
    float peak;
} SGMixWaveBin;

typedef NS_ENUM(NSInteger, SGMixPreset) {
    SGMixPresetCustom = 0,
    SGMixPresetAuto,
    SGMixPresetFade,
    SGMixPresetRise,
    SGMixPresetBlend,
};

typedef NS_ENUM(NSInteger, SGMixParamKind) {
    SGMixParamVolume = 0, // Cyan
    SGMixParamEQ,         // Yellow
    SGMixParamFilter,     // Pink
    SGMixParamEffects,    // Lavender
};

typedef NS_ENUM(NSInteger, SGMixTrackSource) {
    SGMixTrackSourceEstimated = 0,
    SGMixTrackSourceReccoBeats,
    SGMixTrackSourcePreviewAudio,
    SGMixTrackSourceFullAudio,
    SGMixTrackSourceLosslessLocal,
};

@interface SGMixPoint : NSObject <NSCopying>
@property (nonatomic, assign) double x; // 0.0 .. 1.0 along transition window
@property (nonatomic, assign) double y; // 0.0 .. 1.0 parameter value
+ (instancetype)pointWithX:(double)x y:(double)y;
@end

@interface SGMixEnvelope : NSObject <NSCopying>
@property (nonatomic, assign) SGMixParamKind kind;
@property (nonatomic, copy) NSString *modeName;
@property (nonatomic, strong) NSMutableArray<SGMixPoint *> *outgoingPoints;
@property (nonatomic, strong) NSMutableArray<SGMixPoint *> *incomingPoints;
- (double)evaluateOutgoing:(BOOL)outgoing atProgress:(double)t;
@end

@interface SGMixTrack : NSObject <NSCopying>
@property (nonatomic, copy) NSString *trackID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy, nullable) NSString *artworkURL;
@property (nonatomic, strong, nullable) UIImage *artworkImage;
@property (nonatomic, copy, nullable) NSString *localFilePath;
@property (nonatomic, assign) NSTimeInterval duration;
@property (nonatomic, assign) double bpm;
@property (nonatomic, copy) NSString *camelotKey; // e.g. "2A", "5A", "11B"
@property (nonatomic, assign) float energy;       // 0.0 .. 1.0
@property (nonatomic, assign) double firstBeatTime;
@property (nonatomic, strong, nullable) NSData *waveformBins; // array of SGMixWaveBin
@property (nonatomic, assign) SGMixTrackSource sourceKind;
@property (nonatomic, assign) BOOL analyzed;

- (NSInteger)camelotNumber;
- (unichar)camelotLetter; // 'A' or 'B'
- (UIColor *)camelotBadgeColor;
+ (UIColor *)camelotColorForKey:(NSString *)key;
- (NSUInteger)binCount;
- (const SGMixWaveBin * _Nullable)binsPointer;
- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface SGMixRecipe : NSObject <NSCopying>
@property (nonatomic, copy) NSString *pairKey;
@property (nonatomic, assign) SGMixPreset preset;
@property (nonatomic, assign) NSInteger bars; // 2, 4, 8, 16
@property (nonatomic, assign) NSTimeInterval outStartTime;
@property (nonatomic, assign) NSTimeInterval inStartTime;
@property (nonatomic, assign) NSTimeInterval beatOffsetSeconds;
@property (nonatomic, strong) SGMixEnvelope *volume;
@property (nonatomic, strong) SGMixEnvelope *eq;
@property (nonatomic, strong) SGMixEnvelope *filter;
@property (nonatomic, strong) SGMixEnvelope *effects;

+ (instancetype)defaultRecipeFrom:(SGMixTrack *)outTrack to:(SGMixTrack *)inTrack;
+ (NSString *)pairKeyFrom:(NSString *)outID to:(NSString *)inID;
+ (NSString *)nameForPreset:(SGMixPreset)preset;
+ (NSArray<NSString *> *)modeNamesForParam:(SGMixParamKind)kind;
+ (UIColor *)colorForParam:(SGMixParamKind)kind;

- (SGMixEnvelope *)envelopeForParam:(SGMixParamKind)kind;
- (void)applyPreset:(SGMixPreset)preset outTrack:(nullable SGMixTrack *)outTrack inTrack:(nullable SGMixTrack *)inTrack;
- (void)applyModeName:(NSString *)modeName forParam:(SGMixParamKind)kind;
- (NSTimeInterval)transitionDurationForOutBPM:(double)outBPM inBPM:(double)inBPM;
- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface SGMixPlanner : NSObject
+ (NSString *)camelotFromPitchClass:(NSInteger)pitchClass isMajor:(BOOL)isMajor;
+ (double)compatibilityScoreFrom:(SGMixTrack *)a to:(SGMixTrack *)b reason:(NSString * _Nullable * _Nullable)reason isHighMatch:(BOOL * _Nullable)isHighMatch;
+ (NSArray<SGMixTrack *> *)smartReorderTracks:(NSArray<SGMixTrack *> *)tracks;
+ (NSData *)syntheticWaveformForSeed:(NSString *)seed energy:(float)energy bins:(NSUInteger)binCount;
@end

@interface SGMixStore : NSObject
+ (instancetype)sharedStore;
- (BOOL)isPlaylistMixEnabled:(NSString *)playlistKey;
- (void)setPlaylistMixEnabled:(BOOL)enabled forPlaylist:(NSString *)playlistKey;
- (nullable NSArray<NSString *> *)orderedTrackIDsForPlaylist:(NSString *)playlistKey;
- (void)setOrderedTrackIDs:(nullable NSArray<NSString *> *)trackIDs forPlaylist:(NSString *)playlistKey;
- (nullable SGMixTrack *)cachedTrackForID:(NSString *)trackID;
- (nullable SGMixTrack *)cachedTrackForTitle:(NSString *)title artist:(nullable NSString *)artist;
- (void)saveTrack:(SGMixTrack *)track;
- (SGMixRecipe *)recipeFromTrack:(SGMixTrack *)outTrack toTrack:(SGMixTrack *)inTrack;
- (void)saveRecipe:(SGMixRecipe *)recipe;
- (void)resetRecipeFromTrack:(SGMixTrack *)outTrack toTrack:(SGMixTrack *)inTrack;
@end

NS_ASSUME_NONNULL_END
