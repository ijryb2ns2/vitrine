#import "SGAutoMixModel.h"

NSNotificationName const SGAutoMixTransitionNotification = @"SGAutoMixTransitionNotification";
NSNotificationName const SGMixPlaylistStateDidChangeNotification = @"SGMixPlaylistStateDidChangeNotification";

@implementation SGMixPoint
+ (instancetype)pointWithX:(double)x y:(double)y {
    SGMixPoint *p = [SGMixPoint new];
    p.x = MAX(0.0, MIN(1.0, x));
    p.y = MAX(0.0, MIN(1.0, y));
    return p;
}
- (id)copyWithZone:(NSZone *)zone {
    return [SGMixPoint pointWithX:self.x y:self.y];
}
@end

@implementation SGMixEnvelope
- (instancetype)init {
    if (self = [super init]) {
        _outgoingPoints = [NSMutableArray array];
        _incomingPoints = [NSMutableArray array];
        _modeName = @"Smooth";
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    SGMixEnvelope *e = [SGMixEnvelope new];
    e.kind = self.kind;
    e.modeName = self.modeName;
    for (SGMixPoint *p in self.outgoingPoints) [e.outgoingPoints addObject:[p copy]];
    for (SGMixPoint *p in self.incomingPoints) [e.incomingPoints addObject:[p copy]];
    return e;
}
- (double)evaluateOutgoing:(BOOL)outgoing atProgress:(double)t {
    NSArray<SGMixPoint *> *pts = outgoing ? self.outgoingPoints : self.incomingPoints;
    if (pts.count == 0) return outgoing ? (1.0 - t) : t;
    if (pts.count == 1 || t <= pts.firstObject.x) return pts.firstObject.y;
    if (t >= pts.lastObject.x) return pts.lastObject.y;
    for (NSUInteger i = 0; i + 1 < pts.count; i++) {
        SGMixPoint *a = pts[i], *b = pts[i + 1];
        if (t >= a.x && t <= b.x) {
            double span = MAX(1e-6, b.x - a.x);
            double u = (t - a.x) / span;
            if (span < 0.08) return a.y + (b.y - a.y) * u;
            // Smoothstep easing for DJ curves
            double smooth = u * u * (3.0 - 2.0 * u);
            return a.y + (b.y - a.y) * smooth;
        }
    }
    return pts.lastObject.y;
}
@end

@implementation SGMixTrack

- (instancetype)init {
    if (self = [super init]) {
        _trackID = @"";
        _title = @"";
        _artist = @"";
        _duration = 180.0;
        _bpm = 120.0;
        _camelotKey = @"5A";
        _energy = 0.7f;
        _firstBeatTime = 0.0;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    SGMixTrack *t = [SGMixTrack new];
    t.trackID = self.trackID;
    t.title = self.title;
    t.artist = self.artist;
    t.artworkURL = self.artworkURL;
    t.artworkImage = self.artworkImage;
    t.localFilePath = self.localFilePath;
    t.duration = self.duration;
    t.bpm = self.bpm;
    t.camelotKey = self.camelotKey;
    t.energy = self.energy;
    t.firstBeatTime = self.firstBeatTime;
    t.waveformBins = self.waveformBins;
    t.sourceKind = self.sourceKind;
    t.analyzed = self.analyzed;
    return t;
}

- (NSInteger)camelotNumber {
    if (self.camelotKey.length < 2) return 5;
    NSInteger val = [[self.camelotKey substringToIndex:self.camelotKey.length - 1] integerValue];
    return (val >= 1 && val <= 12) ? val : 5;
}

- (unichar)camelotLetter {
    if (self.camelotKey.length < 2) return 'A';
    unichar c = toupper([self.camelotKey characterAtIndex:self.camelotKey.length - 1]);
    return (c == 'B') ? 'B' : 'A';
}

- (UIColor *)camelotBadgeColor {
    return [SGMixTrack camelotColorForKey:self.camelotKey];
}

+ (UIColor *)camelotColorForKey:(NSString *)key {
    static NSArray<UIColor *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[
            [UIColor colorWithRed:0.34 green:0.86 blue:0.75 alpha:1], // 1
            [UIColor colorWithRed:0.46 green:0.89 blue:0.65 alpha:1], // 2
            [UIColor colorWithRed:0.62 green:0.90 blue:0.52 alpha:1], // 3
            [UIColor colorWithRed:0.82 green:0.88 blue:0.46 alpha:1], // 4
            [UIColor colorWithRed:0.96 green:0.73 blue:0.44 alpha:1], // 5
            [UIColor colorWithRed:0.96 green:0.54 blue:0.49 alpha:1], // 6
            [UIColor colorWithRed:0.93 green:0.46 blue:0.68 alpha:1], // 7
            [UIColor colorWithRed:0.81 green:0.50 blue:0.89 alpha:1], // 8
            [UIColor colorWithRed:0.63 green:0.56 blue:0.95 alpha:1], // 9
            [UIColor colorWithRed:0.44 green:0.68 blue:0.97 alpha:1], // 10
            [UIColor colorWithRed:0.35 green:0.79 blue:0.96 alpha:1], // 11
            [UIColor colorWithRed:0.32 green:0.84 blue:0.86 alpha:1], // 12
        ];
    });
    NSInteger num = 5;
    if (key.length >= 2) {
        NSInteger val = [[key substringToIndex:key.length - 1] integerValue];
        if (val >= 1 && val <= 12) num = val;
    }
    return palette[(NSUInteger)((num - 1) % 12)];
}

- (NSUInteger)binCount {
    return self.waveformBins.length / sizeof(SGMixWaveBin);
}

- (const SGMixWaveBin *)binsPointer {
    if (!self.waveformBins.length) return NULL;
    return (const SGMixWaveBin *)self.waveformBins.bytes;
}

- (NSDictionary *)toDictionary {
    NSMutableDictionary *d = [@{
        @"trackID": self.trackID ?: @"",
        @"title": self.title ?: @"",
        @"artist": self.artist ?: @"",
        @"duration": @(self.duration),
        @"bpm": @(self.bpm),
        @"camelotKey": self.camelotKey ?: @"5A",
        @"energy": @(self.energy),
        @"firstBeatTime": @(self.firstBeatTime),
        @"sourceKind": @(self.sourceKind),
        @"analyzed": @(self.analyzed),
    } mutableCopy];
    if (self.artworkURL) d[@"artworkURL"] = self.artworkURL;
    if (self.localFilePath) d[@"localFilePath"] = self.localFilePath;
    if (self.waveformBins.length) d[@"waveformB64"] = [self.waveformBins base64EncodedStringWithOptions:0];
    return d;
}

+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    SGMixTrack *t = [SGMixTrack new];
    t.trackID = [dict[@"trackID"] isKindOfClass:NSString.class] ? dict[@"trackID"] : @"";
    t.title = [dict[@"title"] isKindOfClass:NSString.class] ? dict[@"title"] : @"";
    t.artist = [dict[@"artist"] isKindOfClass:NSString.class] ? dict[@"artist"] : @"";
    t.artworkURL = [dict[@"artworkURL"] isKindOfClass:NSString.class] ? dict[@"artworkURL"] : nil;
    t.localFilePath = [dict[@"localFilePath"] isKindOfClass:NSString.class] ? dict[@"localFilePath"] : nil;
    t.duration = [dict[@"duration"] isKindOfClass:NSNumber.class] ? [dict[@"duration"] doubleValue] : 180.0;
    t.bpm = [dict[@"bpm"] isKindOfClass:NSNumber.class] ? [dict[@"bpm"] doubleValue] : 120.0;
    t.camelotKey = [dict[@"camelotKey"] isKindOfClass:NSString.class] ? dict[@"camelotKey"] : @"5A";
    t.energy = [dict[@"energy"] isKindOfClass:NSNumber.class] ? [dict[@"energy"] floatValue] : 0.7f;
    t.firstBeatTime = [dict[@"firstBeatTime"] isKindOfClass:NSNumber.class] ? [dict[@"firstBeatTime"] doubleValue] : 0.0;
    t.sourceKind = [dict[@"sourceKind"] isKindOfClass:NSNumber.class] ? [dict[@"sourceKind"] integerValue] : 0;
    t.analyzed = [dict[@"analyzed"] isKindOfClass:NSNumber.class] ? [dict[@"analyzed"] boolValue] : NO;
    NSString *b64 = [dict[@"waveformB64"] isKindOfClass:NSString.class] ? dict[@"waveformB64"] : nil;
    if (b64.length) t.waveformBins = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    return t;
}

@end

@implementation SGMixRecipe

+ (NSString *)pairKeyFrom:(NSString *)outID to:(NSString *)inID {
    return [NSString stringWithFormat:@"%@->%@", outID ?: @"", inID ?: @""];
}

+ (NSString *)nameForPreset:(SGMixPreset)preset {
    switch (preset) {
        case SGMixPresetAuto: return @"Auto";
        case SGMixPresetFade: return @"Fade";
        case SGMixPresetRise: return @"Rise";
        case SGMixPresetBlend: return @"Blend";
        case SGMixPresetCustom: default: return @"Custom";
    }
}

+ (NSArray<NSString *> *)modeNamesForParam:(SGMixParamKind)kind {
    switch (kind) {
        case SGMixParamVolume: return @[@"Crossfade", @"Smooth", @"Steep cut", @"Custom"];
        case SGMixParamEQ:     return @[@"End bass swap", @"Start bass swap", @"Smooth swap", @"None", @"Custom"];
        case SGMixParamFilter: return @[@"High pass", @"Low pass", @"Sweep", @"None", @"Custom"];
        case SGMixParamEffects:return @[@"None", @"Echo out", @"Reverb wash", @"Delay tail", @"Custom"];
    }
}

+ (UIColor *)colorForParam:(SGMixParamKind)kind {
    switch (kind) {
        case SGMixParamVolume:  return [UIColor colorWithRed:0.20 green:0.78 blue:0.98 alpha:1]; // Cyan
        case SGMixParamEQ:      return [UIColor colorWithRed:0.96 green:0.79 blue:0.24 alpha:1]; // Yellow
        case SGMixParamFilter:  return [UIColor colorWithRed:0.93 green:0.46 blue:0.78 alpha:1]; // Pink
        case SGMixParamEffects: return [UIColor colorWithRed:0.52 green:0.58 blue:0.98 alpha:1]; // Lavender
    }
}

+ (instancetype)defaultRecipeFrom:(SGMixTrack *)outTrack to:(SGMixTrack *)inTrack {
    SGMixRecipe *r = [SGMixRecipe new];
    r.pairKey = [self pairKeyFrom:outTrack.trackID to:inTrack.trackID];
    r.bars = 4;
    r.preset = SGMixPresetAuto;
    r.beatOffsetSeconds = 0;

    r.volume = [SGMixEnvelope new]; r.volume.kind = SGMixParamVolume;
    r.eq = [SGMixEnvelope new]; r.eq.kind = SGMixParamEQ;
    r.filter = [SGMixEnvelope new]; r.filter.kind = SGMixParamFilter;
    r.effects = [SGMixEnvelope new]; r.effects.kind = SGMixParamEffects;

    [r applyPreset:SGMixPresetAuto outTrack:outTrack inTrack:inTrack];
    NSTimeInterval dur = [r transitionDurationForOutBPM:outTrack.bpm inBPM:inTrack.bpm];
    r.outStartTime = MAX(0.0, outTrack.duration - dur - 10.0);
    r.inStartTime = MIN(MAX(0.0, inTrack.duration * 0.05), MAX(0.0, inTrack.duration - dur - 2.0));
    return r;
}

- (id)copyWithZone:(NSZone *)zone {
    SGMixRecipe *r = [SGMixRecipe new];
    r.pairKey = self.pairKey;
    r.preset = self.preset;
    r.bars = self.bars;
    r.outStartTime = self.outStartTime;
    r.inStartTime = self.inStartTime;
    r.beatOffsetSeconds = self.beatOffsetSeconds;
    r.volume = [self.volume copy];
    r.eq = [self.eq copy];
    r.filter = [self.filter copy];
    r.effects = [self.effects copy];
    return r;
}

- (SGMixEnvelope *)envelopeForParam:(SGMixParamKind)kind {
    switch (kind) {
        case SGMixParamVolume: return self.volume;
        case SGMixParamEQ: return self.eq;
        case SGMixParamFilter: return self.filter;
        case SGMixParamEffects: return self.effects;
    }
}

- (NSTimeInterval)transitionDurationForOutBPM:(double)outBPM inBPM:(double)inBPM {
    double b1 = (outBPM > 40 && outBPM < 220) ? outBPM : 120.0;
    double b2 = (inBPM > 40 && inBPM < 220) ? inBPM : b1;
    double avg = (b1 + b2) * 0.5;
    double beats = MAX(4.0, (double)self.bars * 4.0);
    double sec = beats * 60.0 / avg;
    return MAX(2.5, MIN(32.0, sec));
}

- (void)applyPreset:(SGMixPreset)preset outTrack:(nullable SGMixTrack *)outTrack inTrack:(nullable SGMixTrack *)inTrack {
    self.preset = preset;
    SGMixPreset effective = preset;
    if (preset == SGMixPresetAuto) {
        double bpmA = outTrack ? outTrack.bpm : 120.0;
        double bpmB = inTrack ? inTrack.bpm : 120.0;
        if (fabs(bpmA - bpmB) <= 6.0) effective = SGMixPresetBlend;
        else if (inTrack && outTrack && inTrack.energy > outTrack.energy + 0.12f) effective = SGMixPresetRise;
        else effective = SGMixPresetFade;
    }

    if (effective == SGMixPresetFade) {
        [self applyModeName:@"Smooth" forParam:SGMixParamVolume];
        [self applyModeName:@"None" forParam:SGMixParamEQ];
        [self applyModeName:@"None" forParam:SGMixParamFilter];
        [self applyModeName:@"Reverb wash" forParam:SGMixParamEffects];
    } else if (effective == SGMixPresetRise) {
        [self applyModeName:@"Steep cut" forParam:SGMixParamVolume];
        [self applyModeName:@"End bass swap" forParam:SGMixParamEQ];
        [self applyModeName:@"High pass" forParam:SGMixParamFilter];
        [self applyModeName:@"Echo out" forParam:SGMixParamEffects];
    } else {
        // Blend / Custom baseline
        [self applyModeName:@"Crossfade" forParam:SGMixParamVolume];
        [self applyModeName:@"End bass swap" forParam:SGMixParamEQ];
        [self applyModeName:@"Sweep" forParam:SGMixParamFilter];
        [self applyModeName:@"None" forParam:SGMixParamEffects];
    }
    self.preset = preset;
}

- (void)applyModeName:(NSString *)modeName forParam:(SGMixParamKind)kind {
    SGMixEnvelope *env = [self envelopeForParam:kind];
    env.modeName = modeName;
    if ([modeName isEqualToString:@"Custom"]) return;

    [env.outgoingPoints removeAllObjects];
    [env.incomingPoints removeAllObjects];

    if (kind == SGMixParamVolume) {
        if ([modeName isEqualToString:@"Steep cut"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.98], [SGMixPoint pointWithX:0.84 y:0.98],
                [SGMixPoint pointWithX:0.93 y:0.04], [SGMixPoint pointWithX:1.0 y:0.04]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.04], [SGMixPoint pointWithX:0.07 y:0.96],
                [SGMixPoint pointWithX:1.0 y:0.98]
            ]];
        } else if ([modeName isEqualToString:@"Smooth"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.98], [SGMixPoint pointWithX:0.35 y:0.86],
                [SGMixPoint pointWithX:0.75 y:0.32], [SGMixPoint pointWithX:1.0 y:0.04]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.04], [SGMixPoint pointWithX:0.25 y:0.40],
                [SGMixPoint pointWithX:0.65 y:0.90], [SGMixPoint pointWithX:1.0 y:0.98]
            ]];
        } else {
            // Crossfade (hugs upper boundary across blend, then cuts cleanly)
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.98], [SGMixPoint pointWithX:0.72 y:0.95],
                [SGMixPoint pointWithX:0.94 y:0.18], [SGMixPoint pointWithX:1.0 y:0.04]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.04], [SGMixPoint pointWithX:0.08 y:0.92],
                [SGMixPoint pointWithX:0.35 y:0.97], [SGMixPoint pointWithX:1.0 y:0.98]
            ]];
        }
    } else if (kind == SGMixParamEQ) {
        if ([modeName isEqualToString:@"Start bass swap"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:0.16 y:0.50],
                [SGMixPoint pointWithX:0.20 y:0.05], [SGMixPoint pointWithX:1.0 y:0.05]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.05], [SGMixPoint pointWithX:0.16 y:0.05],
                [SGMixPoint pointWithX:0.20 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]
            ]];
        } else if ([modeName isEqualToString:@"End bass swap"]) {
            // Classic DJ centerline -> crisp mid-transition bass swap -> bottom (matches IMG_0090.PNG)
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:0.47 y:0.50],
                [SGMixPoint pointWithX:0.50 y:0.05], [SGMixPoint pointWithX:1.0 y:0.05]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.05], [SGMixPoint pointWithX:0.47 y:0.05],
                [SGMixPoint pointWithX:0.50 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]
            ]];
        } else if ([modeName isEqualToString:@"Smooth swap"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:0.28 y:0.46],
                [SGMixPoint pointWithX:0.72 y:0.09], [SGMixPoint pointWithX:1.0 y:0.05]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.05], [SGMixPoint pointWithX:0.28 y:0.09],
                [SGMixPoint pointWithX:0.72 y:0.46], [SGMixPoint pointWithX:1.0 y:0.50]
            ]];
        } else {
            // None (neutral centerline)
            [env.outgoingPoints addObjectsFromArray:@[[SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]]];
            [env.incomingPoints addObjectsFromArray:@[[SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]]];
        }
    } else if (kind == SGMixParamFilter) {
        if ([modeName isEqualToString:@"High pass"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:0.45 y:0.50], [SGMixPoint pointWithX:1.0 y:0.98]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.98], [SGMixPoint pointWithX:0.55 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]
            ]];
        } else if ([modeName isEqualToString:@"Low pass"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:0.45 y:0.50], [SGMixPoint pointWithX:1.0 y:0.06]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.06], [SGMixPoint pointWithX:0.55 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]
            ]];
        } else if ([modeName isEqualToString:@"Sweep"]) {
            // Diagonal centerline X-sweep matching IMG_0090.PNG
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:0.48 y:0.50], [SGMixPoint pointWithX:1.0 y:0.98]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.98], [SGMixPoint pointWithX:0.52 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]
            ]];
        } else {
            [env.outgoingPoints addObjectsFromArray:@[[SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]]];
            [env.incomingPoints addObjectsFromArray:@[[SGMixPoint pointWithX:0.0 y:0.50], [SGMixPoint pointWithX:1.0 y:0.50]]];
        }
    } else if (kind == SGMixParamEffects) {
        if ([modeName isEqualToString:@"Echo out"] || [modeName isEqualToString:@"Delay tail"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.04], [SGMixPoint pointWithX:0.52 y:0.14],
                [SGMixPoint pointWithX:0.86 y:0.84], [SGMixPoint pointWithX:1.0 y:0.55]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.22], [SGMixPoint pointWithX:0.42 y:0.05], [SGMixPoint pointWithX:1.0 y:0.04]
            ]];
        } else if ([modeName isEqualToString:@"Reverb wash"]) {
            [env.outgoingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.05], [SGMixPoint pointWithX:0.65 y:0.62], [SGMixPoint pointWithX:1.0 y:0.85]
            ]];
            [env.incomingPoints addObjectsFromArray:@[
                [SGMixPoint pointWithX:0.0 y:0.45], [SGMixPoint pointWithX:0.58 y:0.12], [SGMixPoint pointWithX:1.0 y:0.04]
            ]];
        } else {
            [env.outgoingPoints addObjectsFromArray:@[[SGMixPoint pointWithX:0.0 y:0.04], [SGMixPoint pointWithX:1.0 y:0.04]]];
            [env.incomingPoints addObjectsFromArray:@[[SGMixPoint pointWithX:0.0 y:0.04], [SGMixPoint pointWithX:1.0 y:0.04]]];
        }
    }
}

- (NSDictionary *)toDictionary {
    NSMutableDictionary *d = [@{
        @"pairKey": self.pairKey ?: @"",
        @"preset": @(self.preset),
        @"bars": @(self.bars),
        @"outStartTime": @(self.outStartTime),
        @"inStartTime": @(self.inStartTime),
        @"beatOffsetSeconds": @(self.beatOffsetSeconds),
    } mutableCopy];
    NSArray<NSString *> *names = @[@"volume", @"eq", @"filter", @"effects"];
    for (NSUInteger k = 0; k < 4; k++) {
        SGMixEnvelope *env = [self envelopeForParam:(SGMixParamKind)k];
        NSMutableArray *oPts = [NSMutableArray array], *iPts = [NSMutableArray array];
        for (SGMixPoint *p in env.outgoingPoints) [oPts addObject:@[@(p.x), @(p.y)]];
        for (SGMixPoint *p in env.incomingPoints) [iPts addObject:@[@(p.x), @(p.y)]];
        d[names[k]] = @{@"mode": env.modeName ?: @"", @"out": oPts, @"in": iPts};
    }
    return d;
}

+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    SGMixRecipe *r = [SGMixRecipe new];
    r.pairKey = [dict[@"pairKey"] isKindOfClass:NSString.class] ? dict[@"pairKey"] : @"";
    r.preset = [dict[@"preset"] isKindOfClass:NSNumber.class] ? [dict[@"preset"] integerValue] : SGMixPresetAuto;
    r.bars = [dict[@"bars"] isKindOfClass:NSNumber.class] ? [dict[@"bars"] integerValue] : 4;
    r.outStartTime = [dict[@"outStartTime"] isKindOfClass:NSNumber.class] ? [dict[@"outStartTime"] doubleValue] : 0;
    r.inStartTime = [dict[@"inStartTime"] isKindOfClass:NSNumber.class] ? [dict[@"inStartTime"] doubleValue] : 0;
    r.beatOffsetSeconds = [dict[@"beatOffsetSeconds"] isKindOfClass:NSNumber.class] ? [dict[@"beatOffsetSeconds"] doubleValue] : 0;

    r.volume = [SGMixEnvelope new]; r.volume.kind = SGMixParamVolume;
    r.eq = [SGMixEnvelope new]; r.eq.kind = SGMixParamEQ;
    r.filter = [SGMixEnvelope new]; r.filter.kind = SGMixParamFilter;
    r.effects = [SGMixEnvelope new]; r.effects.kind = SGMixParamEffects;

    NSArray<NSString *> *names = @[@"volume", @"eq", @"filter", @"effects"];
    for (NSUInteger k = 0; k < 4; k++) {
        NSDictionary *ed = [dict[names[k]] isKindOfClass:NSDictionary.class] ? dict[names[k]] : nil;
        if (!ed) continue;
        SGMixEnvelope *env = [r envelopeForParam:(SGMixParamKind)k];
        if ([ed[@"mode"] isKindOfClass:NSString.class]) env.modeName = ed[@"mode"];
        for (NSArray *pair in ([ed[@"out"] isKindOfClass:NSArray.class] ? ed[@"out"] : @[])) {
            if ([pair isKindOfClass:NSArray.class] && pair.count == 2) {
                [env.outgoingPoints addObject:[SGMixPoint pointWithX:[pair[0] doubleValue] y:[pair[1] doubleValue]]];
            }
        }
        for (NSArray *pair in ([ed[@"in"] isKindOfClass:NSArray.class] ? ed[@"in"] : @[])) {
            if ([pair isKindOfClass:NSArray.class] && pair.count == 2) {
                [env.incomingPoints addObject:[SGMixPoint pointWithX:[pair[0] doubleValue] y:[pair[1] doubleValue]]];
            }
        }
    }
    return r;
}

@end

#pragma mark - Camelot, Compatibility & Smart Reorder

@implementation SGMixPlanner

+ (NSString *)camelotFromPitchClass:(NSInteger)pitchClass isMajor:(BOOL)isMajor {
    // Pitch class 0=C, 1=C#, 2=D, ..., 11=B
    static const int majorCamelot[12] = { 8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1 };
    static const int minorCamelot[12] = { 5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10 };
    NSInteger idx = ((pitchClass % 12) + 12) % 12;
    int num = isMajor ? majorCamelot[idx] : minorCamelot[idx];
    return [NSString stringWithFormat:@"%d%c", num, isMajor ? 'B' : 'A'];
}

+ (double)compatibilityScoreFrom:(SGMixTrack *)a to:(SGMixTrack *)b reason:(NSString **)reason isHighMatch:(BOOL *)isHighMatch {
    if (!a || !b) return 50.0;
    NSInteger nA = a.camelotNumber, nB = b.camelotNumber;
    unichar lA = a.camelotLetter, lB = b.camelotLetter;
    NSInteger wheelDiff = MIN(labs(nA - nB), 12 - labs(nA - nB));

    double keyScore = 35.0;
    NSString *keyNote = nil;
    if (nA == nB && lA == lB) {
        keyScore = 100.0; keyNote = @"Same key";
    } else if (nA == nB && lA != lB) {
        keyScore = 90.0; keyNote = @"Harmonic match";
    } else if (wheelDiff == 1 && lA == lB) {
        keyScore = 92.0; keyNote = @"Harmonic step";
    } else if (wheelDiff == 2 && lA == lB) {
        keyScore = 76.0; keyNote = @"Energy shift";
    }

    double bpmA = MAX(50.0, a.bpm), bpmB = MAX(50.0, b.bpm);
    double directRatio = fabs(bpmA - bpmB) / bpmA;
    double halfRatio = fabs(bpmA - bpmB * 2.0) / bpmA;
    double doubleRatio = fabs(bpmA * 2.0 - bpmB) / (bpmA * 2.0);
    double minRatio = MIN(directRatio, MIN(halfRatio, doubleRatio));

    double bpmScore = MAX(10.0, 100.0 - minRatio * 480.0);
    double energyScore = MAX(20.0, 100.0 - fabs(a.energy - b.energy) * 140.0);
    double total = keyScore * 0.45 + bpmScore * 0.38 + energyScore * 0.17;

    BOOL sameKeyAndBPM = (nA == nB && lA == lB && minRatio <= 0.045);
    if (isHighMatch) *isHighMatch = (total >= 84.0);
    if (reason) {
        if (sameKeyAndBPM) *reason = @"Same key & BPM";
        else if (keyNote && minRatio <= 0.06) *reason = [NSString stringWithFormat:@"%@ & BPM", keyNote];
        else if (keyNote) *reason = keyNote;
        else if (minRatio <= 0.04) *reason = @"Same BPM";
        else *reason = nil;
    }
    return total;
}

+ (NSArray<SGMixTrack *> *)smartReorderTracks:(NSArray<SGMixTrack *> *)tracks {
    if (tracks.count <= 2) return tracks;
    NSMutableArray<SGMixTrack *> *remaining = [tracks mutableCopy];
    NSMutableArray<SGMixTrack *> *ordered = [NSMutableArray arrayWithCapacity:tracks.count];

    // Keep the opening track (or pick lowest-energy intro track if first isn't fixed)
    [ordered addObject:remaining.firstObject];
    [remaining removeObjectAtIndex:0];

    while (remaining.count > 0) {
        SGMixTrack *tail = ordered.lastObject;
        NSUInteger bestIdx = 0;
        double bestScore = -1.0;
        for (NSUInteger i = 0; i < remaining.count; i++) {
            double s = [self compatibilityScoreFrom:tail to:remaining[i] reason:NULL isHighMatch:NULL];
            if (s > bestScore) {
                bestScore = s;
                bestIdx = i;
            }
        }
        [ordered addObject:remaining[bestIdx]];
        [remaining removeObjectAtIndex:bestIdx];
    }

    // 2-opt refinement pass for global harmonic smoothness
    NSUInteger n = ordered.count;
    if (n >= 4) {
        for (int pass = 0; pass < 3; pass++) {
            BOOL improved = NO;
            for (NSUInteger i = 0; i + 2 < n; i++) {
                for (NSUInteger j = i + 2; j + 1 < n; j++) {
                    double cur = [self compatibilityScoreFrom:ordered[i] to:ordered[i + 1] reason:NULL isHighMatch:NULL]
                               + [self compatibilityScoreFrom:ordered[j] to:ordered[j + 1] reason:NULL isHighMatch:NULL];
                    double alt = [self compatibilityScoreFrom:ordered[i] to:ordered[j] reason:NULL isHighMatch:NULL]
                               + [self compatibilityScoreFrom:ordered[i + 1] to:ordered[j + 1] reason:NULL isHighMatch:NULL];
                    if (alt > cur + 1.5) {
                        NSUInteger lo = i + 1, hi = j;
                        while (lo < hi) {
                            [ordered exchangeObjectAtIndex:lo withObjectAtIndex:hi];
                            lo++;
                            hi--;
                        }
                        improved = YES;
                    }
                }
            }
            if (!improved) break;
        }
    }
    return ordered;
}

+ (NSData *)syntheticWaveformForSeed:(NSString *)seed energy:(float)energy bins:(NSUInteger)binCount {
    if (binCount == 0) binCount = 360;
    NSMutableData *data = [NSMutableData dataWithLength:binCount * sizeof(SGMixWaveBin)];
    SGMixWaveBin *bins = (SGMixWaveBin *)data.mutableBytes;
    uint32_t h = 2166136261u;
    for (NSUInteger i = 0; i < seed.length; i++) {
        h ^= (uint32_t)[seed characterAtIndex:i];
        h *= 16777619u;
    }
    if (h == 0) h = 0x9E3779B9u;

    float e = MAX(0.35f, MIN(1.0f, energy));
    for (NSUInteger i = 0; i < binCount; i++) {
        h ^= h << 13; h ^= h >> 17; h ^= h << 5;
        double pos = (double)i / (double)binCount;
        // Intro/outro ramp + verse/drop contour
        double macro = 0.52 + 0.38 * sin(pos * M_PI * 5.0 - 0.6);
        if (pos < 0.08) macro *= (0.35 + pos * 8.0);
        if (pos > 0.90) macro *= MAX(0.25, (1.0 - pos) * 10.0);
        double beat = (i % 4 == 0) ? 1.0 : ((i % 2 == 0) ? 0.72 : 0.45);
        float rnd1 = (float)((h & 0xFF) / 255.0);
        float rnd2 = (float)(((h >> 8) & 0xFF) / 255.0);
        float rnd3 = (float)(((h >> 16) & 0xFF) / 255.0);

        float peak = (float)MIN(1.0, MAX(0.08, macro * beat * (0.65 + 0.35 * rnd1) * e));
        bins[i].low = peak * (0.55f + 0.45f * rnd2);
        bins[i].mid = peak * (0.45f + 0.45f * rnd3);
        bins[i].high = peak * (0.35f + 0.55f * rnd1);
        bins[i].peak = peak;
    }
    return data;
}

@end

#pragma mark - Disk Persistence Store

@interface SGMixStore ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, SGMixTrack *> *tracks;
@property (nonatomic, strong) NSMutableDictionary<NSString *, SGMixTrack *> *tracksBySlug;
@property (nonatomic, strong) NSMutableDictionary<NSString *, SGMixRecipe *> *recipes;
@property (nonatomic, strong) NSMutableSet<NSString *> *enabledPlaylists;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *playlistOrders;
@property (nonatomic, copy) NSString *storeDir;
@end

static NSString *SGTrackSlug(NSString *artist, NSString *title) {
    NSString *a = [artist ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    NSString *t = [title ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    return [NSString stringWithFormat:@"%@-%@", a, t];
}

@implementation SGMixStore

+ (instancetype)sharedStore {
    static SGMixStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [SGMixStore new]; });
    return s;
}

- (instancetype)init {
    if (self = [super init]) {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        _storeDir = [[docs stringByAppendingPathComponent:@"Vitrine"] stringByAppendingPathComponent:@"AutoMix"];
        [NSFileManager.defaultManager createDirectoryAtPath:_storeDir withIntermediateDirectories:YES attributes:nil error:nil];
        _tracks = [NSMutableDictionary dictionary];
        _tracksBySlug = [NSMutableDictionary dictionary];
        _recipes = [NSMutableDictionary dictionary];
        _enabledPlaylists = [NSMutableSet set];
        _playlistOrders = [NSMutableDictionary dictionary];
        [self loadFromDisk];
    }
    return self;
}

- (NSString *)recipesPath { return [self.storeDir stringByAppendingPathComponent:@"recipes.json"]; }
- (NSString *)tracksPath { return [self.storeDir stringByAppendingPathComponent:@"tracks.json"]; }
- (NSString *)playlistsPath { return [self.storeDir stringByAppendingPathComponent:@"playlists.json"]; }
- (NSString *)ordersPath { return [self.storeDir stringByAppendingPathComponent:@"orders.json"]; }

- (void)loadFromDisk {
    NSData *pData = [NSData dataWithContentsOfFile:[self playlistsPath]];
    if (pData) {
        id obj = [NSJSONSerialization JSONObjectWithData:pData options:0 error:nil];
        if ([obj isKindOfClass:NSArray.class]) [self.enabledPlaylists addObjectsFromArray:(NSArray *)obj];
    }
    NSData *oData = [NSData dataWithContentsOfFile:[self ordersPath]];
    if (oData) {
        id obj = [NSJSONSerialization JSONObjectWithData:oData options:0 error:nil];
        if ([obj isKindOfClass:NSDictionary.class]) {
            [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
                if ([key isKindOfClass:NSString.class] && [val isKindOfClass:NSArray.class]) {
                    self.playlistOrders[key] = val;
                }
            }];
        }
    }
    NSData *rData = [NSData dataWithContentsOfFile:[self recipesPath]];
    if (rData) {
        id obj = [NSJSONSerialization JSONObjectWithData:rData options:0 error:nil];
        if ([obj isKindOfClass:NSDictionary.class]) {
            [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
                SGMixRecipe *r = [SGMixRecipe fromDictionary:val];
                if (r && [key isKindOfClass:NSString.class]) self.recipes[key] = r;
            }];
        }
    }
    NSData *tData = [NSData dataWithContentsOfFile:[self tracksPath]];
    if (tData) {
        id obj = [NSJSONSerialization JSONObjectWithData:tData options:0 error:nil];
        if ([obj isKindOfClass:NSDictionary.class]) {
            [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
                SGMixTrack *t = [SGMixTrack fromDictionary:val];
                if (t && [key isKindOfClass:NSString.class]) {
                    self.tracks[key] = t;
                    NSString *slug = SGTrackSlug(t.artist, t.title);
                    if (slug.length > 1) self.tracksBySlug[slug] = t;
                }
            }];
        }
    }
}

- (void)notifyChangeForPlaylist:(nullable NSString *)playlistKey {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *info = playlistKey.length ? @{@"playlistKey": playlistKey} : nil;
        [[NSNotificationCenter defaultCenter] postNotificationName:SGMixPlaylistStateDidChangeNotification object:self userInfo:info];
    });
}

- (void)flushPlaylists {
    NSData *d = [NSJSONSerialization dataWithJSONObject:self.enabledPlaylists.allObjects options:0 error:nil];
    if (d) [d writeToFile:[self playlistsPath] atomically:YES];
}

- (void)flushOrders {
    NSData *d = [NSJSONSerialization dataWithJSONObject:self.playlistOrders options:0 error:nil];
    if (d) [d writeToFile:[self ordersPath] atomically:YES];
}

- (void)flushRecipes {
    NSMutableDictionary *raw = [NSMutableDictionary dictionaryWithCapacity:self.recipes.count];
    [self.recipes enumerateKeysAndObjectsUsingBlock:^(NSString *k, SGMixRecipe *r, BOOL *stop) {
        raw[k] = [r toDictionary];
    }];
    NSData *d = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
    if (d) [d writeToFile:[self recipesPath] atomically:YES];
}

- (void)flushTracks {
    NSMutableDictionary *raw = [NSMutableDictionary dictionaryWithCapacity:self.tracks.count];
    [self.tracks enumerateKeysAndObjectsUsingBlock:^(NSString *k, SGMixTrack *t, BOOL *stop) {
        raw[k] = [t toDictionary];
    }];
    NSData *d = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
    if (d) [d writeToFile:[self tracksPath] atomically:YES];
}

- (BOOL)isPlaylistMixEnabled:(NSString *)playlistKey {
    if (!playlistKey.length) return NO;
    @synchronized (self) { return [self.enabledPlaylists containsObject:playlistKey]; }
}

- (void)setPlaylistMixEnabled:(BOOL)enabled forPlaylist:(NSString *)playlistKey {
    if (!playlistKey.length) return;
    @synchronized (self) {
        if (enabled) [self.enabledPlaylists addObject:playlistKey];
        else [self.enabledPlaylists removeObject:playlistKey];
        [self flushPlaylists];
    }
    [self notifyChangeForPlaylist:playlistKey];
}

- (nullable NSArray<NSString *> *)orderedTrackIDsForPlaylist:(NSString *)playlistKey {
    if (!playlistKey.length) return nil;
    @synchronized (self) { return [self.playlistOrders[playlistKey] copy]; }
}

- (void)setOrderedTrackIDs:(nullable NSArray<NSString *> *)trackIDs forPlaylist:(NSString *)playlistKey {
    if (!playlistKey.length) return;
    @synchronized (self) {
        if (trackIDs.count) self.playlistOrders[playlistKey] = [trackIDs copy];
        else [self.playlistOrders removeObjectForKey:playlistKey];
        [self flushOrders];
    }
    [self notifyChangeForPlaylist:playlistKey];
}

- (nullable SGMixTrack *)cachedTrackForID:(NSString *)trackID {
    if (!trackID.length) return nil;
    @synchronized (self) { return [self.tracks[trackID] copy]; }
}

- (nullable SGMixTrack *)cachedTrackForTitle:(NSString *)title artist:(nullable NSString *)artist {
    if (!title.length) return nil;
    NSString *slug = SGTrackSlug(artist, title);
    @synchronized (self) {
        SGMixTrack *t = self.tracksBySlug[slug];
        if (t) return [t copy];
        // Also try title-only match if artist subtitle had formatting extras
        NSString *tLow = title.lowercaseString;
        for (SGMixTrack *cand in self.tracks.allValues) {
            if ([cand.title.lowercaseString isEqualToString:tLow]) return [cand copy];
        }
        return nil;
    }
}

- (void)saveTrack:(SGMixTrack *)track {
    if (!track.trackID.length) return;
    @synchronized (self) {
        SGMixTrack *cp = [track copy];
        self.tracks[cp.trackID] = cp;
        NSString *slug = SGTrackSlug(cp.artist, cp.title);
        if (slug.length > 1) self.tracksBySlug[slug] = cp;
        [self flushTracks];
    }
}

- (SGMixRecipe *)recipeFromTrack:(SGMixTrack *)outTrack toTrack:(SGMixTrack *)inTrack {
    NSString *key = [SGMixRecipe pairKeyFrom:outTrack.trackID to:inTrack.trackID];
    NSString *slugKey = [SGMixRecipe pairKeyFrom:SGTrackSlug(outTrack.artist, outTrack.title)
                                              to:SGTrackSlug(inTrack.artist, inTrack.title)];
    @synchronized (self) {
        SGMixRecipe *saved = self.recipes[key] ?: self.recipes[slugKey];
        if (saved) return [saved copy];
    }
    return [SGMixRecipe defaultRecipeFrom:outTrack to:inTrack];
}

- (void)saveRecipe:(SGMixRecipe *)recipe {
    if (!recipe.pairKey.length) return;
    @synchronized (self) {
        self.recipes[recipe.pairKey] = [recipe copy];
        [self flushRecipes];
    }
    [self notifyChangeForPlaylist:nil];
}

- (void)resetRecipeFromTrack:(SGMixTrack *)outTrack toTrack:(SGMixTrack *)inTrack {
    NSString *key = [SGMixRecipe pairKeyFrom:outTrack.trackID to:inTrack.trackID];
    @synchronized (self) {
        [self.recipes removeObjectForKey:key];
        [self flushRecipes];
    }
    [self notifyChangeForPlaylist:nil];
}

@end
