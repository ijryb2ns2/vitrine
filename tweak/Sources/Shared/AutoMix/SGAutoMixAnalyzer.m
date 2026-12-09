#import "SGAutoMixAnalyzer.h"
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Shared/Lossless/SGLosslessStore.h"
#import <Accelerate/Accelerate.h>
#import <AudioToolbox/AudioToolbox.h>

@implementation SGMixPCMBuffer
- (const float *)leftPointer { return (const float *)self.leftSamples.bytes; }
- (const float *)rightPointer { return (const float *)self.rightSamples.bytes; }
@end

#pragma mark - Accelerate vDSP 3-Band Waveform + BPM + Camelot Key Engine

static const UInt32 kFFTSize = 1024;
static const UInt32 kFFTHop = 512;
static const UInt32 kLog2N = 10; // 2^10 = 1024
static const double kAnalysisRate = 44100.0;

// Krumhansl-Schmuckler tonal profiles (C .. B)
static const float kMajorProfile[12] = {6.35f, 2.23f, 3.48f, 2.33f, 4.38f, 4.09f, 2.52f, 5.19f, 2.39f, 3.66f, 2.29f, 2.88f};
static const float kMinorProfile[12] = {6.33f, 2.68f, 3.52f, 5.38f, 2.60f, 3.53f, 2.54f, 4.75f, 3.98f, 2.69f, 3.34f, 3.17f};

static NSString *SGDetectCamelotFromChroma(const float chroma[12]) {
    float sum = 0.0f;
    for (int i = 0; i < 12; i++) sum += chroma[i];
    if (sum <= 1e-6f) return nil;

    int bestPitch = 0;
    BOOL bestMajor = YES;
    float bestCorr = -1e9f;

    for (int root = 0; root < 12; root++) {
        float majDot = 0.0f, minDot = 0.0f;
        for (int i = 0; i < 12; i++) {
            float c = chroma[(root + i) % 12];
            majDot += c * kMajorProfile[i];
            minDot += c * kMinorProfile[i];
        }
        if (majDot > bestCorr) { bestCorr = majDot; bestPitch = root; bestMajor = YES; }
        if (minDot > bestCorr) { bestCorr = minDot; bestPitch = root; bestMajor = NO; }
    }
    return [SGMixPlanner camelotFromPitchClass:bestPitch isMajor:bestMajor];
}

static double SGDetectBPMFromOnsetFlux(const float *flux, NSUInteger count, double hopDuration) {
    if (count < 40 || hopDuration <= 0) return 120.0;
    NSUInteger minLag = (NSUInteger)MAX(4, floor(60.0 / (185.0 * hopDuration)));
    NSUInteger maxLag = (NSUInteger)MIN(count / 2, ceil(60.0 / (68.0 * hopDuration)));
    if (maxLag <= minLag) return 120.0;

    double bestScore = -1.0;
    NSUInteger bestLag = minLag;
    for (NSUInteger lag = minLag; lag <= maxLag; lag++) {
        double corr = 0.0;
        NSUInteger n = count - lag;
        for (NSUInteger i = 0; i < n; i++) {
            corr += (double)flux[i] * (double)flux[i + lag];
        }
        corr /= (double)n;
        double bpm = 60.0 / ((double)lag * hopDuration);
        // Gentle perceptual prior favoring 92-142 BPM dance/pop range
        double weight = 1.0 - 0.18 * fabs((bpm - 118.0) / 60.0);
        double score = corr * MAX(0.6, weight);
        if (score > bestScore) {
            bestScore = score;
            bestLag = lag;
        }
    }
    double bpm = 60.0 / ((double)bestLag * hopDuration);
    while (bpm < 78.0) bpm *= 2.0;
    while (bpm > 176.0) bpm *= 0.5;
    return round(bpm * 10.0) / 10.0;
}

static BOOL SGAnalyzeAudioFileWithAccelerate(NSURL *fileURL,
                                            NSUInteger targetBins,
                                            NSData * __autoreleasing *outBins,
                                            double *outBPM,
                                            NSString * __autoreleasing *outCamelot,
                                            float *outEnergy,
                                            NSTimeInterval *outDuration) {
    if (!fileURL) return NO;
    ExtAudioFileRef audioFile = NULL;
    OSStatus err = ExtAudioFileOpenURL((__bridge CFURLRef)fileURL, &audioFile);
    if (err != noErr || !audioFile) return NO;

    AudioStreamBasicDescription srcFmt = {0};
    UInt32 propSize = sizeof(srcFmt);
    ExtAudioFileGetProperty(audioFile, kExtAudioFileProperty_FileDataFormat, &propSize, &srcFmt);
    SInt64 totalFileFrames = 0;
    propSize = sizeof(totalFileFrames);
    ExtAudioFileGetProperty(audioFile, kExtAudioFileProperty_FileLengthFrames, &propSize, &totalFileFrames);
    double fileDuration = (srcFmt.mSampleRate > 0 && totalFileFrames > 0)
        ? ((double)totalFileFrames / srcFmt.mSampleRate)
        : 0.0;
    if (outDuration && fileDuration > 0) *outDuration = fileDuration;

    // Output mono Float32 @ 44.1 kHz
    AudioStreamBasicDescription clientFmt = {0};
    clientFmt.mSampleRate = kAnalysisRate;
    clientFmt.mFormatID = kAudioFormatLinearPCM;
    clientFmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    clientFmt.mBitsPerChannel = 32;
    clientFmt.mChannelsPerFrame = 1;
    clientFmt.mFramesPerPacket = 1;
    clientFmt.mBytesPerFrame = sizeof(float);
    clientFmt.mBytesPerPacket = sizeof(float);
    if (ExtAudioFileSetProperty(audioFile, kExtAudioFileProperty_ClientDataFormat, sizeof(clientFmt), &clientFmt) != noErr) {
        ExtAudioFileDispose(audioFile);
        return NO;
    }

    FFTSetup fftSetup = vDSP_create_fftsetup(kLog2N, kFFTRadix2);
    if (!fftSetup) {
        ExtAudioFileDispose(audioFile);
        return NO;
    }

    float *window = (float *)calloc(kFFTSize, sizeof(float));
    float *frameBuf = (float *)calloc(kFFTSize, sizeof(float));
    float *splitReal = (float *)calloc(kFFTSize / 2, sizeof(float));
    float *splitImag = (float *)calloc(kFFTSize / 2, sizeof(float));
    float *mags = (float *)calloc(kFFTSize / 2, sizeof(float));
    float *prevMags = (float *)calloc(kFFTSize / 2, sizeof(float));

    const UInt32 chunkFrames = 16384;
    float *readBuf = (float *)calloc(chunkFrames + kFFTSize, sizeof(float));
    if (!window || !frameBuf || !splitReal || !splitImag || !mags || !prevMags || !readBuf) {
        free(window); free(frameBuf); free(splitReal); free(splitImag); free(mags); free(prevMags); free(readBuf);
        vDSP_destroy_fftsetup(fftSetup);
        ExtAudioFileDispose(audioFile);
        return NO;
    }

    vDSP_hann_window(window, kFFTSize, vDSP_HANN_NORM);
    DSPSplitComplex split = { splitReal, splitImag };

    // Estimate max frames (~6 min cap for waveform aggregation)
    NSUInteger maxAnalysisFrames = (NSUInteger)(kAnalysisRate * 360.0);
    NSUInteger estTotalFrames = fileDuration > 0 ? MIN(maxAnalysisFrames, (NSUInteger)(fileDuration * kAnalysisRate)) : (NSUInteger)(kAnalysisRate * 180.0);
    NSUInteger estHops = MAX(targetBins, estTotalFrames / kFFTHop);

    // Accumulate raw hops first (low, mid, high, flux)
    NSMutableData *hopData = [NSMutableData dataWithCapacity:estHops * sizeof(SGMixWaveBin)];
    float *fluxBuf = (float *)calloc(MAX(1024, estHops + 64), sizeof(float));
    NSUInteger fluxCap = MAX(1024, estHops + 64);
    NSUInteger hopCount = 0;

    float chroma[12] = {0};
    double binHz = kAnalysisRate / (double)kFFTSize;
    UInt32 halfBins = kFFTSize / 2;
    UInt32 lowMaxBin = MAX(2u, MIN(halfBins - 2u, (UInt32)(200.0 / binHz)));
    UInt32 midMaxBin = MAX(lowMaxBin + 1u, MIN(halfBins - 1u, (UInt32)(2200.0 / binHz)));

    UInt32 buffered = 0;
    double totalEnergy = 0.0;
    NSUInteger totalReadFrames = 0;

    while (totalReadFrames < maxAnalysisFrames) {
        UInt32 toRead = chunkFrames;
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = 1;
        abl.mBuffers[0].mDataByteSize = toRead * sizeof(float);
        abl.mBuffers[0].mData = readBuf + buffered;

        if (ExtAudioFileRead(audioFile, &toRead, &abl) != noErr || toRead == 0) break;
        totalReadFrames += toRead;
        buffered += toRead;

        UInt32 pos = 0;
        while (pos + kFFTSize <= buffered) {
            vDSP_vmul(readBuf + pos, 1, window, 1, frameBuf, 1, kFFTSize);
            vDSP_ctoz((DSPComplex *)frameBuf, 2, &split, 1, kFFTSize / 2);
            vDSP_fft_zrip(fftSetup, &split, 1, kLog2N, FFT_FORWARD);
            vDSP_zvabs(&split, 1, mags, 1, halfBins);

            float lowSum = 0, midSum = 0, highSum = 0;
            vDSP_sve(mags + 1, 1, &lowSum, MAX(1u, lowMaxBin - 1));
            vDSP_sve(mags + lowMaxBin, 1, &midSum, MAX(1u, midMaxBin - lowMaxBin));
            vDSP_sve(mags + midMaxBin, 1, &highSum, MAX(1u, halfBins - midMaxBin));

            float scale = 1.0f / (float)kFFTSize;
            float lowVal = sqrtf(lowSum * scale);
            float midVal = sqrtf(midSum * scale);
            float highVal = sqrtf(highSum * scale);

            SGMixWaveBin bin;
            bin.low = lowVal;
            bin.mid = midVal;
            bin.high = highVal;
            bin.peak = fmaxf(lowVal, fmaxf(midVal, highVal));
            [hopData appendBytes:&bin length:sizeof(SGMixWaveBin)];
            totalEnergy += bin.peak;

            // Spectral flux for beat onset detection
            float flux = 0.0f;
            for (UInt32 k = 1; k < midMaxBin; k++) {
                float diff = mags[k] - prevMags[k];
                if (diff > 0) flux += diff;
                prevMags[k] = mags[k];
            }
            if (hopCount < fluxCap) fluxBuf[hopCount] = flux;

            // Chromagram accumulation (bins ~80Hz to ~1800Hz)
            if ((hopCount & 3) == 0) {
                for (UInt32 k = 2; k < 44; k++) {
                    double freq = (double)k * binHz;
                    if (freq < 65.0) continue;
                    double midi = 69.0 + 12.0 * log2(freq / 440.0);
                    int pc = ((int)llround(midi) % 12 + 12) % 12;
                    chroma[pc] += mags[k];
                }
            }

            hopCount++;
            pos += kFFTHop;
        }
        buffered -= pos;
        if (buffered > 0) memmove(readBuf, readBuf + pos, buffered * sizeof(float));
    }

    BOOL success = (hopCount >= 16);
    if (success) {
        if (targetBins == 0) targetBins = 360;
        NSMutableData *outData = [NSMutableData dataWithLength:targetBins * sizeof(SGMixWaveBin)];
        SGMixWaveBin *dst = (SGMixWaveBin *)outData.mutableBytes;
        const SGMixWaveBin *src = (const SGMixWaveBin *)hopData.bytes;

        float maxL = 1e-4f, maxM = 1e-4f, maxH = 1e-4f;
        for (NSUInteger b = 0; b < targetBins; b++) {
            NSUInteger i0 = (b * hopCount) / targetBins;
            NSUInteger i1 = MAX(i0 + 1, ((b + 1) * hopCount) / targetBins);
            i1 = MIN(i1, hopCount);
            float l = 0, m = 0, h = 0;
            for (NSUInteger i = i0; i < i1; i++) {
                l = fmaxf(l, src[i].low);
                m = fmaxf(m, src[i].mid);
                h = fmaxf(h, src[i].high);
            }
            dst[b].low = l;
            dst[b].mid = m;
            dst[b].high = h;
            maxL = fmaxf(maxL, l);
            maxM = fmaxf(maxM, m);
            maxH = fmaxf(maxH, h);
        }
        for (NSUInteger b = 0; b < targetBins; b++) {
            dst[b].low = powf(fminf(1.0f, dst[b].low / maxL), 0.72f);
            dst[b].mid = powf(fminf(1.0f, dst[b].mid / maxM), 0.72f);
            dst[b].high = powf(fminf(1.0f, dst[b].high / maxH), 0.72f);
            dst[b].peak = fmaxf(dst[b].low, fmaxf(dst[b].mid, dst[b].high));
        }
        if (outBins) *outBins = outData;
        if (outBPM) *outBPM = SGDetectBPMFromOnsetFlux(fluxBuf, MIN(hopCount, fluxCap), (double)kFFTHop / kAnalysisRate);
        if (outCamelot) {
            NSString *cam = SGDetectCamelotFromChroma(chroma);
            if (cam) *outCamelot = cam;
        }
        if (outEnergy) {
            double avg = totalEnergy / (double)hopCount;
            *outEnergy = (float)fmin(1.0, fmax(0.25, avg * 0.45));
        }
    }

    free(fluxBuf);
    free(window); free(frameBuf); free(splitReal); free(splitImag); free(mags); free(prevMags); free(readBuf);
    vDSP_destroy_fftsetup(fftSetup);
    ExtAudioFileDispose(audioFile);
    return success;
}

static SGMixPCMBuffer * _Nullable SGDecodePCMWindow(NSURL *fileURL, NSTimeInterval startTime, NSTimeInterval duration) {
    if (!fileURL || duration <= 0.1) return nil;
    ExtAudioFileRef audioFile = NULL;
    if (ExtAudioFileOpenURL((__bridge CFURLRef)fileURL, &audioFile) != noErr || !audioFile) return nil;

    AudioStreamBasicDescription fileFmt = {0};
    UInt32 propSize = sizeof(fileFmt);
    ExtAudioFileGetProperty(audioFile, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFmt);

    SInt64 totalFileFrames = 0;
    propSize = sizeof(totalFileFrames);
    ExtAudioFileGetProperty(audioFile, kExtAudioFileProperty_FileLengthFrames, &propSize, &totalFileFrames);

    // Planar stereo Float32 @ 44.1 kHz
    AudioStreamBasicDescription clientFmt = {0};
    clientFmt.mSampleRate = kAnalysisRate;
    clientFmt.mFormatID = kAudioFormatLinearPCM;
    clientFmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved;
    clientFmt.mBitsPerChannel = 32;
    clientFmt.mChannelsPerFrame = 2;
    clientFmt.mFramesPerPacket = 1;
    clientFmt.mBytesPerFrame = sizeof(float);
    clientFmt.mBytesPerPacket = sizeof(float);
    if (ExtAudioFileSetProperty(audioFile, kExtAudioFileProperty_ClientDataFormat, sizeof(clientFmt), &clientFmt) != noErr) {
        ExtAudioFileDispose(audioFile);
        return nil;
    }

    double fileDur = (fileFmt.mSampleRate > 0 && totalFileFrames > 0) ? ((double)totalFileFrames / fileFmt.mSampleRate) : 0.0;
    double seekSec = MAX(0.0, startTime);
    if (fileDur > 1.0 && seekSec >= fileDur - 1.0) {
        // E.g. 30s preview clip when transition starts near end of full song: map proportionally into the preview!
        seekSec = fmax(0.0, fileDur - fmin(fileDur * 0.6, duration));
    }
    if (fileFmt.mSampleRate > 0 && seekSec > 0) {
        SInt64 seekFileFrame = (SInt64)(seekSec * fileFmt.mSampleRate);
        ExtAudioFileSeek(audioFile, seekFileFrame);
    }

    UInt32 maxFrames = (UInt32)ceil(duration * kAnalysisRate);
    NSMutableData *left = [NSMutableData dataWithLength:maxFrames * sizeof(float)];
    NSMutableData *right = [NSMutableData dataWithLength:maxFrames * sizeof(float)];
    float *lPtr = (float *)left.mutableBytes;
    float *rPtr = (float *)right.mutableBytes;

    UInt32 filled = 0;
    while (filled < maxFrames) {
        UInt32 want = MIN(8192u, maxFrames - filled);
        AudioBufferList *abl = (AudioBufferList *)malloc(sizeof(AudioBufferList) + sizeof(AudioBuffer));
        if (!abl) break;
        abl->mNumberBuffers = 2;
        abl->mBuffers[0].mNumberChannels = 1;
        abl->mBuffers[0].mDataByteSize = want * sizeof(float);
        abl->mBuffers[0].mData = lPtr + filled;
        abl->mBuffers[1].mNumberChannels = 1;
        abl->mBuffers[1].mDataByteSize = want * sizeof(float);
        abl->mBuffers[1].mData = rPtr + filled;

        OSStatus st = ExtAudioFileRead(audioFile, &want, abl);
        free(abl);
        if (st != noErr || want == 0) break;
        filled += want;
    }
    ExtAudioFileDispose(audioFile);

    if (filled < (UInt32)(kAnalysisRate * 0.5)) return nil;
    [left setLength:filled * sizeof(float)];
    [right setLength:filled * sizeof(float)];

    SGMixPCMBuffer *pcm = [SGMixPCMBuffer new];
    pcm.sampleRate = kAnalysisRate;
    pcm.frameCount = filled;
    pcm.leftSamples = left;
    pcm.rightSamples = right;
    return pcm;
}

#pragma mark - SGAutoMixAnalyzer

@interface SGAutoMixAnalyzer ()
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSOperationQueue *analysisQueue;
@property (nonatomic, copy) NSString *previewCacheDir;
@end

@implementation SGAutoMixAnalyzer

+ (instancetype)sharedAnalyzer {
    static SGAutoMixAnalyzer *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ a = [SGAutoMixAnalyzer new]; });
    return a;
}

- (instancetype)init {
    if (self = [super init]) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 10.0;
        cfg.timeoutIntervalForResource = 25.0;
        _session = [NSURLSession sessionWithConfiguration:cfg];

        _analysisQueue = [[NSOperationQueue alloc] init];
        _analysisQueue.maxConcurrentOperationCount = 3;

        NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        _previewCacheDir = [[caches stringByAppendingPathComponent:@"Vitrine"] stringByAppendingPathComponent:@"Previews"];
        [NSFileManager.defaultManager createDirectoryAtPath:_previewCacheDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return self;
}

static uint64_t SGFNV1a64(NSString *s) {
    uint64_t h = 14695981039346656037ULL;
    const char *utf8 = s.UTF8String ?: "";
    while (*utf8) {
        h ^= (uint8_t)(*utf8++);
        h *= 1099511628211ULL;
    }
    return h;
}

- (nullable NSURL *)cachedAudioFileForTrack:(SGMixTrack *)track {
    if (track.localFilePath.length && [NSFileManager.defaultManager fileExistsAtPath:track.localFilePath]) {
        return [NSURL fileURLWithPath:track.localFilePath];
    }
    NSString *lossless = SGLosslessStoreFile(track.trackID ?: @"", track.title ?: @"", track.duration);
    if (lossless.length && [NSFileManager.defaultManager fileExistsAtPath:lossless]) {
        return [NSURL fileURLWithPath:lossless];
    }
    NSString *key = track.trackID.length ? track.trackID : [NSString stringWithFormat:@"%@-%@", track.artist, track.title];
    NSString *safeName = [NSString stringWithFormat:@"v2_%016llx.m4a", SGFNV1a64(key)];
    NSString *previewPath = [self.previewCacheDir stringByAppendingPathComponent:safeName];
    if ([NSFileManager.defaultManager fileExistsAtPath:previewPath]) {
        return [NSURL fileURLWithPath:previewPath];
    }
    return nil;
}

- (NSString *)previewStoragePathForTrack:(SGMixTrack *)track {
    NSString *key = track.trackID.length ? track.trackID : [NSString stringWithFormat:@"%@-%@", track.artist, track.title];
    NSString *safeName = [NSString stringWithFormat:@"v2_%016llx.m4a", SGFNV1a64(key)];
    return [self.previewCacheDir stringByAppendingPathComponent:safeName];
}

- (void)analyzeTrack:(SGMixTrack *)track completion:(void (^)(SGMixTrack *analyzedTrack))completion {
    if (!track) return;
    SGMixTrack *cached = [[SGMixStore sharedStore] cachedTrackForID:track.trackID];
    if (cached && cached.analyzed && cached.waveformBins.length > 0) {
        if (track.artworkImage && !cached.artworkImage) cached.artworkImage = track.artworkImage;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(cached);
        });
        return;
    }

    SGMixTrack *work = [track copy];
    [self.analysisQueue addOperationWithBlock:^{
        // 1. Check local lossless / local file first!
        NSString *lossless = SGLosslessStoreFile(work.trackID ?: @"", work.title ?: @"", work.duration);
        if (!lossless.length && work.localFilePath.length && [NSFileManager.defaultManager fileExistsAtPath:work.localFilePath]) {
            lossless = work.localFilePath;
        }
        if (lossless.length) {
            work.localFilePath = lossless;
            NSData *bins = nil;
            double bpm = 0;
            NSString *cam = nil;
            float energy = 0.7f;
            NSTimeInterval dur = work.duration;
            if (SGAnalyzeAudioFileWithAccelerate([NSURL fileURLWithPath:lossless], 360, &bins, &bpm, &cam, &energy, &dur)) {
                work.waveformBins = bins;
                if (bpm > 40) work.bpm = bpm;
                if (cam.length) work.camelotKey = cam;
                work.energy = energy;
                if (dur > 10) work.duration = dur;
                work.sourceKind = SGMixTrackSourceLosslessLocal;
                work.analyzed = YES;
                [[SGMixStore sharedStore] saveTrack:work];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(work);
                });
                return;
            }
        }

        // 2. Streaming path: ReccoBeats features + iTunes Preview / YT Audio stream
        [self analyzeStreamingTrack:work completion:^(SGMixTrack *done) {
            [[SGMixStore sharedStore] saveTrack:done];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(done);
            });
        }];
    }];
}

static NSString *SGNormalizeMatchTokens(NSString *raw) {
    if (!raw.length) return @"";
    NSString *folded = [raw stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:NSLocale.currentLocale];
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"[^\\p{L}\\p{N}\\s]+" options:0 error:nil];
    });
    NSString *clean = [re stringByReplacingMatchesInString:folded options:0 range:NSMakeRange(0, folded.length) withTemplate:@" "];
    NSArray<NSString *> *parts = [clean componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *p in parts) if (p.length) [out addObject:p];
    return [out componentsJoinedByString:@" "];
}

static NSString *SGStripFeatOrParen(NSString *raw) {
    if (!raw.length) return @"";
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"\\s*[\\(\\[].*?[\\)\\]]|\\s+[-–]\\s+.*$" options:0 error:nil];
    });
    return [[re stringByReplacingMatchesInString:raw options:0 range:NSMakeRange(0, raw.length) withTemplate:@""]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *SGPrimaryArtistToken(NSString *artist) {
    if (!artist.length) return @"";
    static NSRegularExpression *sep;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sep = [NSRegularExpression regularExpressionWithPattern:@"\\s*(?:,|&|/|\\bfeat\\.?\\b|\\bft\\.?\\b|\\band\\b|\\bx\\b)\\s*"
                                                       options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSRange r = [sep rangeOfFirstMatchInString:artist options:0 range:NSMakeRange(0, artist.length)];
    NSString *first = (r.location != NSNotFound && r.location > 0) ? [artist substringToIndex:r.location] : artist;
    return SGNormalizeMatchTokens(first);
}

static BOOL SGITunesResultMatchesTrack(NSDictionary *item, NSString *wantedTitle, NSString *wantedArtist) {
    NSString *candTitle = [item[@"trackName"] isKindOfClass:NSString.class] ? item[@"trackName"] : @"";
    NSString *candArtist = [item[@"artistName"] isKindOfClass:NSString.class] ? item[@"artistName"] : @"";
    if (!candTitle.length) return NO;

    NSString *wTitleNorm = SGNormalizeMatchTokens(SGStripFeatOrParen(wantedTitle));
    NSString *cTitleNorm = SGNormalizeMatchTokens(SGStripFeatOrParen(candTitle));
    if (!wTitleNorm.length || !cTitleNorm.length) return NO;

    BOOL titleOK = [cTitleNorm isEqualToString:wTitleNorm]
        || [cTitleNorm containsString:wTitleNorm]
        || [wTitleNorm containsString:cTitleNorm];
    if (!titleOK) return NO;

    NSString *wArtistPrimary = SGPrimaryArtistToken(wantedArtist);
    NSString *cArtistNorm = SGNormalizeMatchTokens(candArtist);
    if (wArtistPrimary.length >= 2) {
        if (![cArtistNorm containsString:wArtistPrimary] && ![wArtistPrimary containsString:SGPrimaryArtistToken(candArtist)]) {
            return NO;
        }
    }
    NSString *lowC = candTitle.lowercaseString;
    NSString *lowW = wantedTitle.lowercaseString;
    if (([lowC containsString:@"karaoke"] || [lowC containsString:@"tribute"]) && ![lowW containsString:@"karaoke"] && ![lowW containsString:@"tribute"]) {
        return NO;
    }
    return YES;
}

- (void)analyzeStreamingTrack:(SGMixTrack *)work completion:(void (^)(SGMixTrack *done))completion {
    dispatch_group_t group = dispatch_group_create();

    __block double reccoBPM = 0;
    __block NSString *reccoCamelot = nil;
    __block float reccoEnergy = -1.0f;
    __block NSURL *previewRemoteURL = nil;

    // A) ReccoBeats Audio Features (if Spotify track ID exists)
    NSString *spotifyID = nil;
    if ([work.trackID hasPrefix:@"spotify:track:"]) {
        spotifyID = [work.trackID substringFromIndex:@"spotify:track:".length];
    } else if (work.trackID.length == 22 && ![work.trackID containsString:@":"]) {
        spotifyID = work.trackID;
    }

    if (spotifyID.length == 22) {
        dispatch_group_enter(group);
        NSString *uStr = [NSString stringWithFormat:@"https://api.reccobeats.com/v1/audio-features?ids=%@", spotifyID];
        NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:uStr]];
        [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (data && !err) {
                id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                NSArray *content = [root isKindOfClass:NSDictionary.class] && [root[@"content"] isKindOfClass:NSArray.class]
                    ? root[@"content"] : ([root isKindOfClass:NSArray.class] ? root : nil);
                NSDictionary *feat = [content.firstObject isKindOfClass:NSDictionary.class] ? content.firstObject : nil;
                if (feat) {
                    if ([feat[@"tempo"] isKindOfClass:NSNumber.class]) reccoBPM = round([feat[@"tempo"] doubleValue] * 10.0) / 10.0;
                    if ([feat[@"energy"] isKindOfClass:NSNumber.class]) reccoEnergy = [feat[@"energy"] floatValue];
                    if ([feat[@"key"] isKindOfClass:NSNumber.class] && [feat[@"mode"] isKindOfClass:NSNumber.class]) {
                        NSInteger k = [feat[@"key"] integerValue];
                        BOOL maj = [feat[@"mode"] integerValue] == 1;
                        if (k >= 0 && k < 12) reccoCamelot = [SGMixPlanner camelotFromPitchClass:k isMajor:maj];
                    }
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }

    // B) iTunes Search 30s M4A Preview (strictly verified title + artist match — never grab unrelated songs!)
    if (work.title.length) {
        dispatch_group_enter(group);
        NSString *primaryArtist = SGPrimaryArtistToken(work.artist);
        NSString *cleanTitle = SGStripFeatOrParen(work.title);
        NSString *q = [NSString stringWithFormat:@"%@ %@", primaryArtist.length ? primaryArtist : (work.artist ?: @""), cleanTitle.length ? cleanTitle : work.title];
        NSString *enc = [q stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://itunes.apple.com/search?term=%@&entity=song&limit=8", enc]];
        if (u) {
            [[self.session dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
                if (data && !err) {
                    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    NSArray *results = [root isKindOfClass:NSDictionary.class] && [root[@"results"] isKindOfClass:NSArray.class] ? root[@"results"] : nil;
                    for (NSDictionary *item in results) {
                        if (![item isKindOfClass:NSDictionary.class]) continue;
                        if (!SGITunesResultMatchesTrack(item, work.title, work.artist)) continue;
                        NSString *pStr = [item[@"previewUrl"] isKindOfClass:NSString.class] ? item[@"previewUrl"] : nil;
                        if (pStr.length) {
                            previewRemoteURL = [NSURL URLWithString:pStr];
                            if (work.duration <= 1 && [item[@"trackTimeMillis"] isKindOfClass:NSNumber.class]) {
                                work.duration = [item[@"trackTimeMillis"] doubleValue] / 1000.0;
                            }
                            break;
                        }
                    }
                }
                dispatch_group_leave(group);
            }] resume];
        } else {
            dispatch_group_leave(group);
        }
    }

    dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (reccoBPM > 40) work.bpm = reccoBPM;
        if (reccoCamelot.length) work.camelotKey = reccoCamelot;
        if (reccoEnergy >= 0) work.energy = reccoEnergy;

        if (previewRemoteURL) {
            NSString *destPath = [self previewStoragePathForTrack:work];
            [[self.session downloadTaskWithURL:previewRemoteURL completionHandler:^(NSURL *loc, NSURLResponse *r, NSError *e) {
                if (loc && !e) {
                    [NSFileManager.defaultManager removeItemAtPath:destPath error:nil];
                    [NSFileManager.defaultManager copyItemAtURL:loc toURL:[NSURL fileURLWithPath:destPath] error:nil];
                    NSData *bins = nil;
                    double detBPM = 0;
                    NSString *detCam = nil;
                    float detEnergy = work.energy;
                    if (SGAnalyzeAudioFileWithAccelerate([NSURL fileURLWithPath:destPath], 360, &bins, &detBPM, &detCam, &detEnergy, NULL)) {
                        work.waveformBins = bins;
                        if (reccoBPM <= 40 && detBPM > 40) work.bpm = detBPM;
                        if (!reccoCamelot.length && detCam.length) work.camelotKey = detCam;
                        if (reccoEnergy < 0) work.energy = detEnergy;
                        work.sourceKind = reccoBPM > 40 ? SGMixTrackSourceReccoBeats : SGMixTrackSourcePreviewAudio;
                        work.analyzed = YES;
                        if (completion) completion(work);
                        return;
                    }
                }
                [self finalizeFallbackForTrack:work hasRecco:(reccoBPM > 40) completion:completion];
            }] resume];
        } else {
            [self finalizeFallbackForTrack:work hasRecco:(reccoBPM > 40) completion:completion];
        }
    });
}

- (void)finalizeFallbackForTrack:(SGMixTrack *)work
                        hasRecco:(BOOL)hasRecco
                      completion:(void (^)(SGMixTrack *done))completion {
    if (!hasRecco && work.bpm == 120.0) {
        uint64_t h = SGFNV1a64(work.trackID.length ? work.trackID : (work.title ?: @"track"));
        static const int commonBPMs[8] = { 96, 104, 114, 120, 124, 128, 132, 138 };
        work.bpm = commonBPMs[h % 8];
        work.camelotKey = [NSString stringWithFormat:@"%lu%c", (unsigned long)((h % 12) + 1), ((h >> 4) & 1) ? 'B' : 'A'];
        work.energy = 0.55f + (float)((h >> 8) % 35) / 100.0f;
    }
    if (!work.waveformBins.length) {
        NSString *seed = [NSString stringWithFormat:@"%@-%@-%@", work.trackID, work.title, work.artist];
        work.waveformBins = [SGMixPlanner syntheticWaveformForSeed:seed energy:work.energy bins:360];
    }
    work.sourceKind = hasRecco ? SGMixTrackSourceReccoBeats : SGMixTrackSourceEstimated;
    work.analyzed = YES;
    if (completion) completion(work);
}

- (void)analyzeTracks:(NSArray<SGMixTrack *> *)tracks
             progress:(nullable void (^)(NSUInteger completed, NSUInteger total, SGMixTrack *updated))progress
           completion:(nullable void (^)(void))completion {
    NSUInteger total = tracks.count;
    if (total == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(); });
        return;
    }
    __block NSUInteger done = 0;
    for (SGMixTrack *t in tracks) {
        [self analyzeTrack:t completion:^(SGMixTrack *updated) {
            done++;
            if (progress) progress(done, total, updated);
            if (done >= total && completion) completion();
        }];
    }
}

#pragma mark - Dual-Deck Preview PCM Loader

- (void)loadPreviewPCMForTrack:(SGMixTrack *)track
                     startTime:(NSTimeInterval)startTime
                      duration:(NSTimeInterval)duration
                    completion:(void (^)(SGMixPCMBuffer * _Nullable buffer))completion {
    if (!track) {
        if (completion) completion(nil);
        return;
    }
    NSURL *local = [self cachedAudioFileForTrack:track];
    if (local) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            SGMixPCMBuffer *buf = SGDecodePCMWindow(local, startTime, duration);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(buf);
            });
        });
        return;
    }

    // Only use verified lossless or strictly-matched preview audio — never grab unverified YouTube audio!
    [self analyzeTrack:track completion:^(SGMixTrack *updated) {
        NSURL *after = [self cachedAudioFileForTrack:updated];
        if (!after) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil); });
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            SGMixPCMBuffer *buf = SGDecodePCMWindow(after, startTime, duration);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(buf);
            });
        });
    }];
}

@end
