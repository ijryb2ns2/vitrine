#import "SGAutoMixDSP.h"
#import "Core/SGCore.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import "Headers/SPTPlayer.h"
#import <AVFoundation/AVFoundation.h>
#import <math.h>
#import <objc/runtime.h>
#import <stdatomic.h>

#pragma mark - Pure-C Lock-Free Biquad + Delay DSP Engine

enum { kCurveSteps = 64, kMaxDelaySamples = 24000 };

typedef struct {
    double b0, b1, b2, a1, a2;
    double z1[2], z2[2];
} SGMixBiquad;

typedef struct {
    SGMixBiquad bassShelf;
    SGMixBiquad sweepFilter;
    float delayL[kMaxDelaySamples];
    float delayR[kMaxDelaySamples];
    uint32_t delayWrite;
    double lastRate;
} SGMixDeckDSP;

typedef struct {
    float volOut[kCurveSteps + 1];
    float volIn[kCurveSteps + 1];
    float eqOut[kCurveSteps + 1];
    float eqIn[kCurveSteps + 1];
    float fltOut[kCurveSteps + 1];
    float fltIn[kCurveSteps + 1];
    float fxOut[kCurveSteps + 1];
    float fxIn[kCurveSteps + 1];
    BOOL filterIsLowPass;
} SGMixBakedAutomation;

static inline void SGBiquadReset(SGMixBiquad *q) {
    q->b0 = 1.0; q->b1 = 0.0; q->b2 = 0.0; q->a1 = 0.0; q->a2 = 0.0;
    q->z1[0] = q->z2[0] = q->z1[1] = q->z2[1] = 0.0;
}

static inline void SGDeckDSPReset(SGMixDeckDSP *d, double rate) {
    memset(d, 0, sizeof(*d));
    SGBiquadReset(&d->bassShelf);
    SGBiquadReset(&d->sweepFilter);
    d->lastRate = rate > 0 ? rate : 44100.0;
}

static void SGConfigureLowShelf(SGMixBiquad *q, double sr, double freq, double gain01) {
    // Centerline 0.50 -> 0 dB neutral; 0.0 -> -20 dB bass cut; 1.0 -> +4 dB gentle lift
    double dB = (gain01 <= 0.5) ? (-20.0 + (gain01 / 0.5) * 20.0) : (((gain01 - 0.5) / 0.5) * 4.0);
    double A = pow(10.0, dB / 40.0);
    double w0 = 2.0 * M_PI * freq / sr;
    double cs = cos(w0), sn = sin(w0);
    double alpha = sn / 2.0 * sqrt(2.0);
    double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;

    double a0 = (A + 1.0) + (A - 1.0) * cs + twoSqrtAAlpha;
    q->b0 = (A * ((A + 1.0) - (A - 1.0) * cs + twoSqrtAAlpha)) / a0;
    q->b1 = (2.0 * A * ((A - 1.0) - (A + 1.0) * cs)) / a0;
    q->b2 = (A * ((A + 1.0) - (A - 1.0) * cs - twoSqrtAAlpha)) / a0;
    q->a1 = (-2.0 * ((A - 1.0) + (A + 1.0) * cs)) / a0;
    q->a2 = ((A + 1.0) + (A - 1.0) * cs - twoSqrtAAlpha) / a0;
}

static void SGConfigureHighPass(SGMixBiquad *q, double sr, double cutoffHz) {
    double fc = fmax(24.0, fmin(sr * 0.42, cutoffHz));
    double w0 = 2.0 * M_PI * fc / sr;
    double cs = cos(w0), sn = sin(w0);
    double alpha = sn / (2.0 * 0.7071);
    double a0 = 1.0 + alpha;
    q->b0 = ((1.0 + cs) * 0.5) / a0;
    q->b1 = (-(1.0 + cs)) / a0;
    q->b2 = ((1.0 + cs) * 0.5) / a0;
    q->a1 = (-2.0 * cs) / a0;
    q->a2 = (1.0 - alpha) / a0;
}

static void SGConfigureLowPass(SGMixBiquad *q, double sr, double cutoffHz) {
    double fc = fmax(80.0, fmin(sr * 0.45, cutoffHz));
    double w0 = 2.0 * M_PI * fc / sr;
    double cs = cos(w0), sn = sin(w0);
    double alpha = sn / (2.0 * 0.7071);
    double a0 = 1.0 + alpha;
    q->b0 = ((1.0 - cs) * 0.5) / a0;
    q->b1 = (1.0 - cs) / a0;
    q->b2 = ((1.0 - cs) * 0.5) / a0;
    q->a1 = (-2.0 * cs) / a0;
    q->a2 = (1.0 - alpha) / a0;
}

static inline float SGBiquadProcess(SGMixBiquad *q, int ch, float x) {
    double y = q->b0 * x + q->z1[ch];
    q->z1[ch] = q->b1 * x - q->a1 * y + q->z2[ch];
    q->z2[ch] = q->b2 * x - q->a2 * y;
    return (float)y;
}

static inline float SGLookupCurve(const float table[kCurveSteps + 1], double t) {
    double clamped = fmax(0.0, fmin(1.0, t)) * kCurveSteps;
    int idx = (int)clamped;
    if (idx >= kCurveSteps) return table[kCurveSteps];
    double frac = clamped - idx;
    return (float)(table[idx] * (1.0 - frac) + table[idx + 1] * frac);
}

static void SGProcessDeckStereo(SGMixDeckDSP *dsp,
                                double sr,
                                uint32_t frames,
                                float *left,
                                float *right,
                                float vol,
                                float eqVal,
                                float fltVal,
                                BOOL lowPassMode,
                                float fxVal) {
    if (fabs(dsp->lastRate - sr) > 1.0) SGDeckDSPReset(dsp, sr);

    SGConfigureLowShelf(&dsp->bassShelf, sr, 240.0, eqVal);
    BOOL applySweep = NO;
    if (fltVal < 0.48f || (lowPassMode && fltVal < 0.49f)) {
        double amt = fmax(0.0, fmin(1.0, (0.50 - fltVal) / 0.50));
        double cutoff = 18000.0 * pow(280.0 / 18000.0, amt);
        SGConfigureLowPass(&dsp->sweepFilter, sr, cutoff);
        applySweep = YES;
    } else if (fltVal > 0.52f) {
        double amt = fmax(0.0, fmin(1.0, (fltVal - 0.50) / 0.50));
        double cutoff = 25.0 * pow(110.0, amt);
        SGConfigureHighPass(&dsp->sweepFilter, sr, cutoff);
        applySweep = YES;
    }

    uint32_t delaySamples = (uint32_t)fmin((double)(kMaxDelaySamples - 1), sr * 0.36);
    float feedback = fminf(0.55f, 0.25f + fxVal * 0.30f);

    for (uint32_t i = 0; i < frames; i++) {
        float l = left[i];
        float r = right ? right[i] : l;

        l = SGBiquadProcess(&dsp->bassShelf, 0, l);
        r = SGBiquadProcess(&dsp->bassShelf, 1, r);

        if (applySweep) {
            l = SGBiquadProcess(&dsp->sweepFilter, 0, l);
            r = SGBiquadProcess(&dsp->sweepFilter, 1, r);
        }

        // Apply volume before echo send so echo tail lingers cleanly!
        l *= vol;
        r *= vol;

        if (fxVal > 0.02f) {
            uint32_t readIdx = (dsp->delayWrite + kMaxDelaySamples - delaySamples) % kMaxDelaySamples;
            float tapL = dsp->delayL[readIdx];
            float tapR = dsp->delayR[readIdx];
            dsp->delayL[dsp->delayWrite] = l + tapR * feedback;
            dsp->delayR[dsp->delayWrite] = r + tapL * feedback;
            dsp->delayWrite = (dsp->delayWrite + 1) % kMaxDelaySamples;
            l += tapL * fxVal * 0.55f;
            r += tapR * fxVal * 0.55f;
        } else {
            dsp->delayL[dsp->delayWrite] = 0.0f;
            dsp->delayR[dsp->delayWrite] = 0.0f;
            dsp->delayWrite = (dsp->delayWrite + 1) % kMaxDelaySamples;
        }

        left[i] = fmaxf(-1.0f, fminf(1.0f, l));
        if (right) right[i] = fmaxf(-1.0f, fminf(1.0f, r));
    }
}

static void SGBakeRecipe(SGMixRecipe *recipe, SGMixBakedAutomation *out) {
    memset(out, 0, sizeof(*out));
    out->filterIsLowPass = [recipe.filter.modeName isEqualToString:@"Low pass"];
    for (int i = 0; i <= kCurveSteps; i++) {
        double t = (double)i / (double)kCurveSteps;
        out->volOut[i] = (float)[recipe.volume evaluateOutgoing:YES atProgress:t];
        out->volIn[i]  = (float)[recipe.volume evaluateOutgoing:NO  atProgress:t];
        out->eqOut[i]  = (float)[recipe.eq     evaluateOutgoing:YES atProgress:t];
        out->eqIn[i]   = (float)[recipe.eq     evaluateOutgoing:NO  atProgress:t];
        out->fltOut[i] = (float)[recipe.filter evaluateOutgoing:YES atProgress:t];
        out->fltIn[i]  = (float)[recipe.filter evaluateOutgoing:NO  atProgress:t];
        out->fxOut[i]  = (float)[recipe.effects evaluateOutgoing:YES atProgress:t];
        out->fxIn[i]   = (float)[recipe.effects evaluateOutgoing:NO  atProgress:t];
    }
}

#pragma mark - Live Spotify Render-Thread Processor State

static SGMixBakedAutomation sg_liveBaked;
static SGMixDeckDSP sg_liveDeck;
static atomic_bool sg_liveActive = false;
static atomic_bool sg_liveOutgoing = true;
static _Atomic(uint64_t) sg_liveFramesDone = 0;
static _Atomic(uint64_t) sg_liveTotalFrames = 1;

static void SGLiveMixRenderCallback(double sampleRate, UInt32 channels, UInt32 frames, float * _Nonnull const * _Nonnull lanes) {
    if (!atomic_load_explicit(&sg_liveActive, memory_order_relaxed) || channels == 0 || frames == 0) return;
    uint64_t done = atomic_fetch_add_explicit(&sg_liveFramesDone, frames, memory_order_relaxed);
    uint64_t total = atomic_load_explicit(&sg_liveTotalFrames, memory_order_relaxed);
    double t = total > 0 ? fmin(1.0, (double)done / (double)total) : 0.0;
    BOOL outgoing = atomic_load_explicit(&sg_liveOutgoing, memory_order_relaxed);

    float vol = SGLookupCurve(outgoing ? sg_liveBaked.volOut : sg_liveBaked.volIn, t);
    float eq  = SGLookupCurve(outgoing ? sg_liveBaked.eqOut  : sg_liveBaked.eqIn,  t);
    float flt = SGLookupCurve(outgoing ? sg_liveBaked.fltOut : sg_liveBaked.fltIn, t);
    float fx  = SGLookupCurve(outgoing ? sg_liveBaked.fxOut  : sg_liveBaked.fxIn,  t);

    float *left = lanes[0];
    float *right = channels > 1 ? lanes[1] : NULL;
    SGProcessDeckStereo(&sg_liveDeck, sampleRate, frames, left, right, vol, eq, flt, sg_liveBaked.filterIsLowPass, fx);
}

#pragma mark - SGAutoMixDSP Implementation

@interface SGAutoMixDSP () <SGPlayerStateObserver>
@property (nonatomic, assign, readwrite) BOOL isPreviewPlaying;
@property (nonatomic, strong, nullable) AVAudioEngine *previewEngine;
@property (nonatomic, strong, nullable) AVAudioSourceNode *previewNode;
@property (nonatomic, strong, nullable) NSTimer *previewProgressTimer;
@property (nonatomic, strong, nullable) NSTimer *liveMonitorTimer;
@property (nonatomic, copy, nullable) NSString *activeLiveTrackURI;
@property (nonatomic, copy, nullable) NSString *nextLiveTrackURI;
@property (nonatomic, strong, nullable) SGMixRecipe *activeLiveRecipe;
@property (nonatomic, assign) NSTimeInterval activeLiveDuration;
@property (nonatomic, assign) BOOL liveMonitoringStarted;
@end

@implementation SGAutoMixDSP

+ (instancetype)sharedDSP {
    static SGAutoMixDSP *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [SGAutoMixDSP new]; });
    return d;
}

#pragma mark - Dual-Deck Preview Engine

- (void)startPreviewWithRecipe:(SGMixRecipe *)recipe
                      outTrack:(SGMixTrack *)outTrack
                       inTrack:(SGMixTrack *)inTrack
                        outPCM:(nullable SGMixPCMBuffer *)outPCM
                         inPCM:(nullable SGMixPCMBuffer *)inPCM
                      progress:(void (^)(double progress))progressBlock
                    completion:(nullable void (^)(void))completion {
    [self stopPreview];

    const double sr = 44100.0;
    NSTimeInterval transDur = [recipe transitionDurationForOutBPM:outTrack.bpm inBPM:inTrack.bpm];
    UInt32 totalFrames = (UInt32)(transDur * sr);
    if (totalFrames < 44100) totalFrames = 44100;

    __block SGMixBakedAutomation baked;
    SGBakeRecipe(recipe, &baked);

    __block SGMixDeckDSP deckA, deckB;
    SGDeckDSPReset(&deckA, sr);
    SGDeckDSPReset(&deckB, sr);

    double outBPM = MAX(50.0, outTrack.bpm);
    double inBPM = MAX(50.0, inTrack.bpm);
    double tempoRatioB = outBPM / inBPM;
    // Clamp pitch/rate match to natural DJ range
    if (tempoRatioB < 0.75 || tempoRatioB > 1.35) tempoRatioB = 1.0;

    const float *outL = outPCM.leftPointer;
    const float *outR = outPCM.rightPointer;
    const UInt32 outCount = outPCM ? outPCM.frameCount : 0;

    const float *inL = inPCM.leftPointer;
    const float *inR = inPCM.rightPointer;
    const UInt32 inCount = inPCM ? inPCM.frameCount : 0;

    _Atomic(uint32_t) *cursorPtr = (_Atomic(uint32_t) *)calloc(1, sizeof(_Atomic(uint32_t)));
    __block double inPhase = 0.0;
    __block double synthPhaseA = 0.0, synthPhaseB = 0.0;

    // Pre-allocate small scratch buffers captured by source node (max 4096 frames per callback)
    float *bufAL = (float *)calloc(4096, sizeof(float));
    float *bufAR = (float *)calloc(4096, sizeof(float));
    float *bufBL = (float *)calloc(4096, sizeof(float));
    float *bufBR = (float *)calloc(4096, sizeof(float));

    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:sr channels:2];
    __weak typeof(self) weakSelf = self;

    AVAudioSourceNode *node = [[AVAudioSourceNode alloc] initWithFormat:format
                                                           renderBlock:^OSStatus(BOOL *isSilence, const AudioTimeStamp *timestamp, AVAudioFrameCount frameCount, AudioBufferList *outputData) {
        UInt32 n = MIN((UInt32)frameCount, 4096u);
        float *dstL = (float *)outputData->mBuffers[0].mData;
        float *dstR = outputData->mNumberBuffers > 1 ? (float *)outputData->mBuffers[1].mData : NULL;

        uint32_t curPos = atomic_load_explicit(cursorPtr, memory_order_relaxed);
        if (curPos >= totalFrames) {
            memset(dstL, 0, n * sizeof(float));
            if (dstR) memset(dstR, 0, n * sizeof(float));
            *isSilence = YES;
            return noErr;
        }

        double t = (double)curPos / (double)totalFrames;
        for (UInt32 i = 0; i < n; i++) {
            uint32_t idx = curPos + i;
            if (idx < totalFrames) {
                if (outL && outCount > 0) {
                    uint32_t oIdx = idx % outCount;
                    bufAL[i] = outL[oIdx];
                    bufAR[i] = outR ? outR[oIdx] : outL[oIdx];
                } else {
                    // Subtle warm metronome + chord preview when offline PCM isn't downloaded
                    double beatPos = fmod((double)idx / sr * (outBPM / 60.0), 1.0);
                    double env = exp(-beatPos * 10.0);
                    synthPhaseA += 2.0 * M_PI * 110.0 / sr;
                    float s = (float)(sin(synthPhaseA) * 0.25 * env + sin(synthPhaseA * 1.5) * 0.12);
                    bufAL[i] = s; bufAR[i] = s;
                }

                if (inL && inCount > 0) {
                    uint32_t i0 = ((uint32_t)inPhase) % inCount;
                    uint32_t i1 = (i0 + 1) % inCount;
                    float frac = (float)(inPhase - floor(inPhase));
                    bufBL[i] = inL[i0] * (1.0f - frac) + inL[i1] * frac;
                    bufBR[i] = inR ? (inR[i0] * (1.0f - frac) + inR[i1] * frac) : bufBL[i];
                    inPhase += tempoRatioB;
                } else {
                    double beatPos = fmod((double)idx / sr * (outBPM / 60.0), 1.0);
                    double env = exp(-beatPos * 12.0);
                    synthPhaseB += 2.0 * M_PI * 164.81 / sr;
                    float s = (float)(sin(synthPhaseB) * 0.22 * env + sin(synthPhaseB * 2.0) * 0.10);
                    bufBL[i] = s; bufBR[i] = s;
                }
            } else {
                bufAL[i] = bufAR[i] = bufBL[i] = bufBR[i] = 0.0f;
            }
        }

        SGProcessDeckStereo(&deckA, sr, n, bufAL, bufAR,
                            SGLookupCurve(baked.volOut, t),
                            SGLookupCurve(baked.eqOut, t),
                            SGLookupCurve(baked.fltOut, t),
                            baked.filterIsLowPass,
                            SGLookupCurve(baked.fxOut, t));

        SGProcessDeckStereo(&deckB, sr, n, bufBL, bufBR,
                            SGLookupCurve(baked.volIn, t),
                            SGLookupCurve(baked.eqIn, t),
                            SGLookupCurve(baked.fltIn, t),
                            baked.filterIsLowPass,
                            SGLookupCurve(baked.fxIn, t));

        for (UInt32 i = 0; i < n; i++) {
            dstL[i] = fmaxf(-1.0f, fminf(1.0f, bufAL[i] + bufBL[i]));
            if (dstR) dstR[i] = fmaxf(-1.0f, fminf(1.0f, bufAR[i] + bufBR[i]));
        }
        atomic_store_explicit(cursorPtr, curPos + n, memory_order_release);
        *isSilence = NO;
        return noErr;
    }];

    AVAudioEngine *engine = [[AVAudioEngine alloc] init];
    [engine attachNode:node];
    [engine connect:node to:engine.mainMixerNode format:format];

    NSError *err = nil;
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryMixWithOthers error:nil];
    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    [engine startAndReturnError:&err];
    if (err) {
        free(cursorPtr); free(bufAL); free(bufAR); free(bufBL); free(bufBR);
        SGLog(@"automix preview engine error: %@", err);
        if (completion) completion();
        return;
    }

    self.previewEngine = engine;
    self.previewNode = node;
    self.isPreviewPlaying = YES;

    // Free audio buffers when preview stops via associated data object on engine
    static char kBufGuardKey;
    NSData *cleanupGuard = [NSData dataWithBytesNoCopy:bufAL length:4096 * sizeof(float) freeWhenDone:YES];
    NSData *cleanupGuard2 = [NSData dataWithBytesNoCopy:bufAR length:4096 * sizeof(float) freeWhenDone:YES];
    NSData *cleanupGuard3 = [NSData dataWithBytesNoCopy:bufBL length:4096 * sizeof(float) freeWhenDone:YES];
    NSData *cleanupGuard4 = [NSData dataWithBytesNoCopy:bufBR length:4096 * sizeof(float) freeWhenDone:YES];
    NSData *cleanupCursor = [NSData dataWithBytesNoCopy:cursorPtr length:sizeof(_Atomic(uint32_t)) freeWhenDone:YES];
    objc_setAssociatedObject(engine, &kBufGuardKey, @[cleanupGuard, cleanupGuard2, cleanupGuard3, cleanupGuard4, cleanupCursor], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    self.previewProgressTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30.0 repeats:YES block:^(NSTimer *timer) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isPreviewPlaying) {
            [timer invalidate];
            return;
        }
        uint32_t c = atomic_load_explicit(cursorPtr, memory_order_acquire);
        double p = MIN(1.0, (double)c / (double)totalFrames);
        if (progressBlock) progressBlock(p);
        if (c >= totalFrames) {
            [strongSelf stopPreview];
            if (completion) completion();
        }
    }];
}

- (void)stopPreview {
    [self.previewProgressTimer invalidate];
    self.previewProgressTimer = nil;
    if (self.previewEngine) {
        [self.previewEngine stop];
        if (self.previewNode) [self.previewEngine detachNode:self.previewNode];
    }
    self.previewNode = nil;
    self.previewEngine = nil;
    self.isPreviewPlaying = NO;
}

#pragma mark - Live Spotify AutoMix Monitoring

- (void)startLiveMonitoring {
    if (self.liveMonitoringStarted) return;
    self.liveMonitoringStarted = YES;
    SGAddPlayerStateObserver(self);

    __weak typeof(self) weakSelf = self;
    self.liveMonitorTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        [weakSelf evaluateLiveTransitionTick];
    }];
}

static NSString *SGURIString(id uri) {
    if ([uri isKindOfClass:NSURL.class]) return ((NSURL *)uri).absoluteString;
    if ([uri isKindOfClass:NSString.class]) return (NSString *)uri;
    return nil;
}

static SPTPlayerTrack * _Nullable SGNextFutureTrack(SPTPlayerState *state) {
    for (id obj in state.future) {
        if ([obj isKindOfClass:SPTPlayerTrack.class]) return (SPTPlayerTrack *)obj;
    }
    return nil;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (!SGFlag(SGKeyAutoMixStudio, YES)) {
        [self clearLiveDSP];
        return;
    }
    NSString *curURI = SGURIString(state.track.URI) ?: state.track.trackTitle ?: @"";
    if (!curURI.length || [curURI isEqualToString:self.activeLiveTrackURI]) return;

    BOOL wasTransitioningOut = (self.activeLiveTrackURI.length > 0 && [curURI isEqualToString:self.nextLiveTrackURI]);
    self.activeLiveTrackURI = curURI;

    SPTPlayerTrack *nextTrack = SGNextFutureTrack(state);
    NSString *nextURI = SGURIString(nextTrack.URI) ?: nextTrack.trackTitle ?: @"";
    self.nextLiveTrackURI = nextURI;

    SGMixTrack *curModel = [[SGMixStore sharedStore] cachedTrackForID:curURI]
        ?: [[SGMixStore sharedStore] cachedTrackForTitle:state.track.trackTitle artist:state.track.artistName];
    SGMixTrack *nextModel = nil;
    if (nextTrack) {
        nextModel = [[SGMixStore sharedStore] cachedTrackForID:nextURI]
            ?: [[SGMixStore sharedStore] cachedTrackForTitle:nextTrack.trackTitle artist:nextTrack.artistName];
    }
    if (curModel && nextModel) {
        self.activeLiveRecipe = [[SGMixStore sharedStore] recipeFromTrack:curModel toTrack:nextModel];
        self.activeLiveDuration = [self.activeLiveRecipe transitionDurationForOutBPM:curModel.bpm inBPM:nextModel.bpm];
    } else {
        self.activeLiveRecipe = nil;
        self.activeLiveDuration = 6.0;
    }

    if (wasTransitioningOut && atomic_load(&sg_liveActive)) {
        // Incoming track just started: smoothly bring incoming EQ/Filter/Volume in!
        atomic_store_explicit(&sg_liveOutgoing, false, memory_order_release);
        atomic_store_explicit(&sg_liveFramesDone, 0, memory_order_relaxed);
    } else {
        [self clearLiveDSP];
    }
}

- (void)evaluateLiveTransitionTick {
    if (!SGFlag(SGKeyAutoMixStudio, YES)) return;
    SPTPlayerState *state = SGPlayerState();
    if (!state || state.isPaused || state.duration <= 20.0) return;

    double pos = [state respondsToSelector:@selector(position)] ? state.position : 0;
    double dur = state.duration;
    double transDur = MAX(4.0, MIN(18.0, self.activeLiveDuration ?: 6.0));
    double rem = dur - pos;

    if (rem > 0 && rem <= transDur) {
        if (!atomic_load(&sg_liveActive)) {
            if (self.activeLiveRecipe) {
                SGBakeRecipe(self.activeLiveRecipe, &sg_liveBaked);
            } else {
                // Default transparent blend curve
                SGMixTrack *dummyA = [SGMixTrack new], *dummyB = [SGMixTrack new];
                SGMixRecipe *fallback = [SGMixRecipe defaultRecipeFrom:dummyA to:dummyB];
                SGBakeRecipe(fallback, &sg_liveBaked);
            }
            SGDeckDSPReset(&sg_liveDeck, 44100.0);
            atomic_store_explicit(&sg_liveOutgoing, true, memory_order_relaxed);
            atomic_store_explicit(&sg_liveFramesDone, 0, memory_order_relaxed);
            atomic_store_explicit(&sg_liveTotalFrames, (uint64_t)(transDur * 44100.0), memory_order_relaxed);
            atomic_store_explicit(&sg_liveActive, true, memory_order_release);
            SGPlayerSetMixProcessor(&SGLiveMixRenderCallback);
        }
        if (atomic_load(&sg_liveOutgoing) && SGFlag(SGKeyAutoMixDualCover, YES)) {
            double halfOut = MAX(0.0, MIN(1.0, (transDur - rem) / transDur));
            double prog = 0.50 * halfOut;
            [[NSNotificationCenter defaultCenter] postNotificationName:SGAutoMixTransitionNotification
                                                                object:self
                                                              userInfo:@{
                @"active": @YES,
                @"progress": @(prog),
                @"isIncomingPhase": @NO,
                @"outgoingTitle": state.track.trackTitle ?: @"",
                @"incomingTitle": SGNextFutureTrack(state).trackTitle ?: @"",
            }];
        }
    } else if (atomic_load(&sg_liveActive) && !atomic_load(&sg_liveOutgoing)) {
        double incomingAnimDur = MAX(2.5, MIN(5.0, transDur));
        if (pos <= incomingAnimDur) {
            if (SGFlag(SGKeyAutoMixDualCover, YES)) {
                double halfIn = MAX(0.0, MIN(1.0, pos / incomingAnimDur));
                double prog = 0.50 + 0.50 * halfIn;
                [[NSNotificationCenter defaultCenter] postNotificationName:SGAutoMixTransitionNotification
                                                                    object:self
                                                                  userInfo:@{
                    @"active": @YES,
                    @"progress": @(prog),
                    @"isIncomingPhase": @YES,
                    @"incomingTitle": state.track.trackTitle ?: @"",
                }];
            }
        } else if (pos <= transDur) {
            // Animation finished expanding to 100%; hide dual-cover smoothly while DSP tail finishes
            [[NSNotificationCenter defaultCenter] postNotificationName:SGAutoMixTransitionNotification
                                                                object:self
                                                              userInfo:@{ @"active": @NO, @"progress": @1.0 }];
        } else {
            [self clearLiveDSP];
        }
    } else if (pos > transDur && atomic_load(&sg_liveActive)) {
        [self clearLiveDSP];
    }
}

- (void)clearLiveDSP {
    if (atomic_load(&sg_liveActive)) {
        atomic_store_explicit(&sg_liveActive, false, memory_order_release);
        SGPlayerSetMixProcessor(NULL);
        [[NSNotificationCenter defaultCenter] postNotificationName:SGAutoMixTransitionNotification
                                                            object:self
                                                          userInfo:@{ @"active": @NO, @"progress": @0.0 }];
    }
}

@end
