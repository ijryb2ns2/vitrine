#import <Foundation/Foundation.h>
#import "SGAutoMixModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface SGMixPCMBuffer : NSObject
@property (nonatomic, assign) double sampleRate;
@property (nonatomic, assign) UInt32 frameCount;
@property (nonatomic, strong) NSData *leftSamples;  // float[frameCount]
@property (nonatomic, strong) NSData *rightSamples; // float[frameCount]
- (const float *)leftPointer;
- (const float *)rightPointer;
@end

@interface SGAutoMixAnalyzer : NSObject

+ (instancetype)sharedAnalyzer;

// Analyzes track metadata, BPM, Camelot key, and 3-band RGB waveform (local lossless -> ReccoBeats + preview/YT audio -> fallback).
- (void)analyzeTrack:(SGMixTrack *)track completion:(void (^)(SGMixTrack *analyzedTrack))completion;

// Batch analyzes a playlist array with concurrency throttling.
- (void)analyzeTracks:(NSArray<SGMixTrack *> *)tracks
             progress:(nullable void (^)(NSUInteger completed, NSUInteger total, SGMixTrack *updated))progress
           completion:(nullable void (^)(void))completion;

// Resolves and decodes a stereo 44.1 kHz Float32 audio window for Transition Editor dual-deck preview.
- (void)loadPreviewPCMForTrack:(SGMixTrack *)track
                     startTime:(NSTimeInterval)startTime
                      duration:(NSTimeInterval)duration
                    completion:(void (^)(SGMixPCMBuffer * _Nullable buffer))completion;

// Returns a locally cached lossless/preview audio file URL for `track`, if already available on disk.
- (nullable NSURL *)cachedAudioFileForTrack:(SGMixTrack *)track;

@end

NS_ASSUME_NONNULL_END
