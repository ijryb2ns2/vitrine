#import "SGDualWaveformView.h"
#import <math.h>

#pragma mark - 3-Band RGB Waveform Drawing Helper

static void SGDrawThreeBandWaveformInRect(CGContextRef ctx,
                                          CGRect rect,
                                          SGMixTrack *track,
                                          NSTimeInterval startSec,
                                          NSTimeInterval windowSec,
                                          BOOL compactOverview) {
    if (!track || rect.size.width < 2 || rect.size.height < 4) return;
    const SGMixWaveBin *bins = track.binsPointer;
    NSUInteger count = track.binCount;
    if (!bins || count == 0) return;

    double dur = MAX(10.0, track.duration);
    double w = rect.size.width;
    double midY = CGRectGetMidY(rect);
    double halfH = rect.size.height * (compactOverview ? 0.44 : 0.45);
    double step = compactOverview ? 2.5 : 3.0;

    UIColor *highColor = [UIColor colorWithRed:0.17 green:0.38 blue:1.00 alpha:0.92]; // Royal blue
    UIColor *midColor  = [UIColor colorWithRed:0.76 green:0.42 blue:0.18 alpha:0.88]; // Warm amber
    UIColor *lowColor  = [UIColor colorWithRed:0.95 green:0.92 blue:0.86 alpha:0.95]; // Cream white

    CGContextSaveGState(ctx);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    for (double x = 0; x < w; x += step) {
        double frac = x / w;
        double sec = startSec + frac * windowSec;
        if (sec < 0 || sec > dur) continue;
        NSUInteger idx = MIN(count - 1, (NSUInteger)((sec / dur) * (double)count));
        SGMixWaveBin bin = bins[idx];

        double px = rect.origin.x + x + step * 0.4;
        double barW = compactOverview ? 1.5 : 2.0;

        double hHigh = MAX(1.0, bin.high * halfH);
        double hMid  = MAX(1.0, bin.mid  * halfH * 0.86);
        double hLow  = MAX(1.0, bin.low  * halfH * 0.68);

        CGContextSetLineWidth(ctx, barW);

        // Pass 1: Highs (outer blue)
        CGContextSetStrokeColorWithColor(ctx, highColor.CGColor);
        CGContextMoveToPoint(ctx, px, midY - hHigh);
        CGContextAddLineToPoint(ctx, px, midY + hHigh);
        CGContextStrokePath(ctx);

        // Pass 2: Mids (amber)
        CGContextSetStrokeColorWithColor(ctx, midColor.CGColor);
        CGContextMoveToPoint(ctx, px, midY - hMid);
        CGContextAddLineToPoint(ctx, px, midY + hMid);
        CGContextStrokePath(ctx);

        // Pass 3: Lows (inner bright cream)
        CGContextSetStrokeColorWithColor(ctx, lowColor.CGColor);
        CGContextMoveToPoint(ctx, px, midY - hLow);
        CGContextAddLineToPoint(ctx, px, midY + hLow);
        CGContextStrokePath(ctx);
    }
    CGContextRestoreGState(ctx);
}

#pragma mark - SGMixOverviewBar

@implementation SGMixOverviewBar {
    NSTimeInterval _panStartWindow;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1.0];
        self.layer.cornerRadius = 10;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.contentMode = UIViewContentModeRedraw;
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];
    }
    return self;
}

- (void)setTrack:(SGMixTrack *)track { _track = track; [self setNeedsDisplay]; }
- (void)setWindowStart:(NSTimeInterval)windowStart { _windowStart = windowStart; [self setNeedsDisplay]; }
- (void)setWindowDuration:(NSTimeInterval)windowDuration { _windowDuration = windowDuration; [self setNeedsDisplay]; }

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (!self.track || self.bounds.size.width < 10) return;
    double dur = MAX(10.0, self.track.duration);
    CGFloat x = [tap locationInView:self].x;
    double centerSec = (x / self.bounds.size.width) * dur;
    double win = MAX(2.0, MIN(dur, self.windowDuration));
    double nextStart = MAX(0.0, MIN(dur - win, centerSec - win * 0.5));
    self.windowStart = nextStart;
    if (self.onWindowMoved) self.onWindowMoved(nextStart);
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (!self.track || self.bounds.size.width < 10) return;
    double dur = MAX(10.0, self.track.duration);
    if (pan.state == UIGestureRecognizerStateBegan) {
        _panStartWindow = self.windowStart;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGFloat dx = [pan translationInView:self].x;
        double deltaSec = (dx / self.bounds.size.width) * dur;
        double win = MAX(2.0, MIN(dur, self.windowDuration));
        double nextStart = MAX(0.0, MIN(dur - win, _panStartWindow + deltaSec));
        self.windowStart = nextStart;
        if (self.onWindowMoved) self.onWindowMoved(nextStart);
    }
}

- (void)drawRect:(CGRect)rect {
    [super drawRect:rect];
    if (!self.track) return;
    CGRect waveRect = CGRectInset(rect, 4, 4);
    SGDrawThreeBandWaveformInRect(UIGraphicsGetCurrentContext(), waveRect, self.track, 0, self.track.duration, YES);

    double dur = MAX(10.0, self.track.duration);
    double win = MAX(2.0, MIN(dur, self.windowDuration));
    double start = MAX(0.0, MIN(dur - win, self.windowStart));

    CGFloat x0 = waveRect.origin.x + (start / dur) * waveRect.size.width;
    CGFloat ww = MAX(24.0, (win / dur) * waveRect.size.width);
    if (x0 + ww > CGRectGetMaxX(waveRect)) x0 = CGRectGetMaxX(waveRect) - ww;
    CGRect box = CGRectMake(x0, 2, ww, rect.size.height - 4);

    // Dim non-selected regions slightly
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0 alpha:0.45].CGColor);
    if (box.origin.x > 0) CGContextFillRect(ctx, CGRectMake(0, 0, box.origin.x, rect.size.height));
    CGFloat rightStart = CGRectGetMaxX(box);
    if (rightStart < rect.size.width) CGContextFillRect(ctx, CGRectMake(rightStart, 0, rect.size.width - rightStart, rect.size.height));

    // White selection bracket frame
    UIBezierPath *border = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:6];
    border.lineWidth = 2.0;
    [UIColor.whiteColor setStroke];
    [border stroke];
}

@end

#pragma mark - SGDualWaveformView

@implementation SGDualWaveformView {
    NSInteger _dragPointIndex; // -1 none
    BOOL _dragPointOutgoing;
    NSTimeInterval _panStartOffset;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.contentMode = UIViewContentModeRedraw;
        _playheadProgress = -1.0;
        _dragPointIndex = -1;

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (void)setOutTrack:(SGMixTrack *)outTrack { _outTrack = outTrack; [self setNeedsDisplay]; }
- (void)setInTrack:(SGMixTrack *)inTrack { _inTrack = inTrack; [self setNeedsDisplay]; }
- (void)setRecipe:(SGMixRecipe *)recipe { _recipe = recipe; [self setNeedsDisplay]; }
- (void)setSelectedParam:(SGMixParamKind)selectedParam { _selectedParam = selectedParam; [self setNeedsDisplay]; }
- (void)setShowNodesForSelectedParam:(BOOL)show { _showNodesForSelectedParam = show; [self setNeedsDisplay]; }
- (void)setPlayheadProgress:(double)p { _playheadProgress = p; [self setNeedsDisplay]; }

- (CGRect)stageContentRect {
    return CGRectInset(self.bounds, 0, 6);
}

- (CGRect)transitionBoxRect {
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat boxX = floor(w * 0.22);
    CGFloat boxW = floor(w * 0.56);
    return CGRectMake(boxX, 6, MAX(80.0, boxW), MAX(80.0, h - 12));
}

- (CGRect)topLaneRect {
    CGRect box = [self transitionBoxRect];
    CGFloat midStrip = 24.0;
    CGFloat laneH = MAX(32.0, (box.size.height - midStrip - 8.0) * 0.5);
    return CGRectMake(box.origin.x, box.origin.y + 4.0, box.size.width, laneH);
}

- (CGRect)beatStripRect {
    CGRect top = [self topLaneRect];
    return CGRectMake(top.origin.x, CGRectGetMaxY(top), top.size.width, 24.0);
}

- (CGRect)bottomLaneRect {
    CGRect box = [self transitionBoxRect];
    CGRect strip = [self beatStripRect];
    CGFloat h = CGRectGetMaxY(box) - CGRectGetMaxY(strip) - 4.0;
    return CGRectMake(box.origin.x, CGRectGetMaxY(strip), box.size.width, MAX(32.0, h));
}

- (CGPoint)screenPointForNormX:(double)x normY:(double)y inLane:(CGRect)lane {
    CGFloat px = lane.origin.x + (CGFloat)x * lane.size.width;
    CGFloat py = lane.origin.y + (1.0 - (CGFloat)y) * (lane.size.height - 12.0) + 6.0;
    return CGPointMake(px, py);
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (!self.recipe) return;
    CGPoint loc = [pan locationInView:self];
    CGRect top = [self topLaneRect];
    CGRect bot = [self bottomLaneRect];

    if (pan.state == UIGestureRecognizerStateBegan) {
        _dragPointIndex = -1;
        if (self.showNodesForSelectedParam) {
            SGMixEnvelope *env = [self.recipe envelopeForParam:self.selectedParam];
            CGFloat bestDist = 28.0;
            for (NSUInteger i = 0; i < env.outgoingPoints.count; i++) {
                CGPoint p = [self screenPointForNormX:env.outgoingPoints[i].x normY:env.outgoingPoints[i].y inLane:top];
                CGFloat d = hypot(loc.x - p.x, loc.y - p.y);
                if (d < bestDist) { bestDist = d; _dragPointIndex = (NSInteger)i; _dragPointOutgoing = YES; }
            }
            for (NSUInteger i = 0; i < env.incomingPoints.count; i++) {
                CGPoint p = [self screenPointForNormX:env.incomingPoints[i].x normY:env.incomingPoints[i].y inLane:bot];
                CGFloat d = hypot(loc.x - p.x, loc.y - p.y);
                if (d < bestDist) { bestDist = d; _dragPointIndex = (NSInteger)i; _dragPointOutgoing = NO; }
            }
        }
        _panStartOffset = self.recipe.beatOffsetSeconds;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        if (_dragPointIndex >= 0) {
            CGRect lane = _dragPointOutgoing ? top : bot;
            SGMixEnvelope *env = [self.recipe envelopeForParam:self.selectedParam];
            NSMutableArray<SGMixPoint *> *pts = _dragPointOutgoing ? env.outgoingPoints : env.incomingPoints;
            if ((NSUInteger)_dragPointIndex < pts.count) {
                double nx = (loc.x - lane.origin.x) / MAX(1.0, lane.size.width);
                double ny = 1.0 - ((loc.y - (lane.origin.y + 6.0)) / MAX(1.0, lane.size.height - 12.0));
                if (_dragPointIndex == 0) nx = 0.0;
                else if ((NSUInteger)_dragPointIndex == pts.count - 1) nx = 1.0;
                else {
                    double minX = pts[_dragPointIndex - 1].x + 0.04;
                    double maxX = pts[_dragPointIndex + 1].x - 0.04;
                    nx = MAX(minX, MIN(maxX, nx));
                }
                pts[_dragPointIndex].x = MAX(0.0, MIN(1.0, nx));
                pts[_dragPointIndex].y = MAX(0.0, MIN(1.0, ny));
                env.modeName = @"Custom";
                self.recipe.preset = SGMixPresetCustom;
                [self setNeedsDisplay];
                if (self.onRecipeChanged) self.onRecipeChanged(self.recipe);
            }
        } else {
            // Slide incoming beat alignment horizontally
            NSTimeInterval dur = [self.recipe transitionDurationForOutBPM:self.outTrack.bpm inBPM:self.inTrack.bpm];
            CGFloat dx = [pan translationInView:self].x;
            CGFloat boxW = MAX(80.0, [self transitionBoxRect].size.width);
            double deltaSec = -(dx / boxW) * dur;
            self.recipe.beatOffsetSeconds = MAX(-8.0, MIN(8.0, _panStartOffset + deltaSec));
            [self setNeedsDisplay];
            if (self.onRecipeChanged) self.onRecipeChanged(self.recipe);
        }
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        _dragPointIndex = -1;
    }
}

- (void)drawBeatGridInStrip:(CGRect)strip top:(CGRect)top bottom:(CGRect)bot duration:(NSTimeInterval)dur {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    double bpmA = MAX(50.0, self.outTrack ? self.outTrack.bpm : 120.0);
    double beatSecA = 60.0 / bpmA;
    int totalBeats = (int)ceil(dur / beatSecA) + 2;

    // Subtle vertical bar grid across whole stage
    for (int b = 0; b <= totalBeats; b++) {
        double tSec = (double)b * beatSecA;
        if (tSec > dur) break;
        CGFloat x = strip.origin.x + (CGFloat)(tSec / dur) * strip.size.width;
        BOOL isDownbeat = (b % 4 == 0);

        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:isDownbeat ? 0.14 : 0.05].CGColor);
        CGContextSetLineWidth(ctx, isDownbeat ? 1.0 : 0.5);
        CGContextMoveToPoint(ctx, x, top.origin.y);
        CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(bot));
        CGContextStrokePath(ctx);

        // Top deck beat ticks
        if (isDownbeat) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0].CGColor);
            CGContextSetLineWidth(ctx, 2.5);
            CGContextMoveToPoint(ctx, x, strip.origin.y + 1);
            CGContextAddLineToPoint(ctx, x, strip.origin.y + 11);
            CGContextStrokePath(ctx);
        } else {
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:0.45 alpha:0.9].CGColor);
            CGContextSetLineWidth(ctx, 1.0);
            CGContextMoveToPoint(ctx, x, strip.origin.y + 3);
            CGContextAddLineToPoint(ctx, x, strip.origin.y + 9);
            CGContextStrokePath(ctx);
        }
    }

    // Bottom deck beat ticks (shifted by beatOffsetSeconds!)
    double bpmB = MAX(50.0, self.inTrack ? self.inTrack.bpm : bpmA);
    double beatSecB = 60.0 / bpmB;
    double shift = self.recipe ? self.recipe.beatOffsetSeconds : 0.0;
    for (int b = -8; b <= totalBeats + 8; b++) {
        double tSec = (double)b * beatSecB - shift;
        if (tSec < 0 || tSec > dur) continue;
        CGFloat x = strip.origin.x + (CGFloat)(tSec / dur) * strip.size.width;
        BOOL isDownbeat = ((b % 4 + 4) % 4 == 0);

        if (isDownbeat) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1.0].CGColor);
            CGContextSetLineWidth(ctx, 2.5);
            CGContextMoveToPoint(ctx, x, CGRectGetMaxY(strip) - 11);
            CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(strip) - 1);
            CGContextStrokePath(ctx);
        } else {
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:0.45 alpha:0.9].CGColor);
            CGContextSetLineWidth(ctx, 1.0);
            CGContextMoveToPoint(ctx, x, CGRectGetMaxY(strip) - 9);
            CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(strip) - 3);
            CGContextStrokePath(ctx);
        }
    }
}

- (void)drawCurveForKind:(SGMixParamKind)kind inTop:(CGRect)top bottom:(CGRect)bot {
    SGMixEnvelope *env = [self.recipe envelopeForParam:kind];
    if (!env) return;
    UIColor *color = [SGMixRecipe colorForParam:kind];
    BOOL selected = (self.showNodesForSelectedParam && kind == self.selectedParam);
    CGFloat alpha = selected ? 1.0 : (self.showNodesForSelectedParam ? 0.42 : 0.86);
    CGFloat lineW = selected ? 2.8 : 2.0;

    for (int deck = 0; deck < 2; deck++) {
        BOOL outgoing = (deck == 0);
        CGRect lane = outgoing ? top : bot;
        NSArray<SGMixPoint *> *pts = outgoing ? env.outgoingPoints : env.incomingPoints;
        if (pts.count < 2) continue;

        UIBezierPath *path = [UIBezierPath bezierPath];
        const int samples = 48;
        for (int i = 0; i <= samples; i++) {
            double t = (double)i / (double)samples;
            double y = [env evaluateOutgoing:outgoing atProgress:t];
            CGPoint sp = [self screenPointForNormX:t normY:y inLane:lane];
            if (i == 0) [path moveToPoint:sp];
            else [path addLineToPoint:sp];
        }
        path.lineWidth = lineW;
        path.lineJoinStyle = kCGLineJoinRound;
        path.lineCapStyle = kCGLineCapRound;
        [[color colorWithAlphaComponent:alpha] setStroke];
        [path stroke];

        if (selected) {
            for (SGMixPoint *pt in pts) {
                CGPoint sp = [self screenPointForNormX:pt.x normY:pt.y inLane:lane];
                CGRect dot = CGRectMake(sp.x - 6, sp.y - 6, 12, 12);
                UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:dot];
                [color setFill];
                [circle fill];
                [UIColor.whiteColor setStroke];
                circle.lineWidth = 2.0;
                [circle stroke];
            }
        }
    }
}

- (void)drawRect:(CGRect)rect {
    [super drawRect:rect];
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGRect box = [self transitionBoxRect];
    CGRect top = [self topLaneRect];
    CGRect strip = [self beatStripRect];
    CGRect bot = [self bottomLaneRect];

    NSTimeInterval dur = self.recipe
        ? [self.recipe transitionDurationForOutBPM:self.outTrack.bpm inBPM:self.inTrack.bpm]
        : 12.0;

    // 1. Flanking lead-in (top-left) and lead-out (bottom-right) dimmed waveforms
    CGFloat leftW = box.origin.x;
    CGFloat rightX = CGRectGetMaxX(box);
    CGFloat rightW = MAX(0.0, rect.size.width - rightX);

    if (leftW > 8.0 && dur > 0.5) {
        double leadSec = dur * (leftW / MAX(1.0, box.size.width));
        CGRect topLeftRect = CGRectMake(4, top.origin.y, leftW - 6, top.size.height);
        CGContextSaveGState(ctx);
        CGContextSetAlpha(ctx, 0.42);
        SGDrawThreeBandWaveformInRect(ctx, topLeftRect, self.outTrack, MAX(0.0, self.recipe.outStartTime - leadSec), leadSec, NO);
        CGContextRestoreGState(ctx);
    }
    if (rightW > 8.0 && dur > 0.5) {
        double tailSec = dur * (rightW / MAX(1.0, box.size.width));
        double inStart = MAX(0.0, self.recipe.inStartTime + self.recipe.beatOffsetSeconds);
        CGRect botRightRect = CGRectMake(rightX + 2, bot.origin.y, rightW - 6, bot.size.height);
        CGContextSaveGState(ctx);
        CGContextSetAlpha(ctx, 0.42);
        SGDrawThreeBandWaveformInRect(ctx, botRightRect, self.inTrack, inStart + dur, tailSec, NO);
        CGContextRestoreGState(ctx);
    }

    // Subtle dark gradient backdrop inside central transition box
    UIBezierPath *boxPath = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:12];
    [[UIColor colorWithRed:0.10 green:0.11 blue:0.14 alpha:0.95] setFill];
    [boxPath fill];

    CGContextSaveGState(ctx);
    [boxPath addClip];

    // 2. Beatgrid & green downbeat align markers inside central box
    [self drawBeatGridInStrip:strip top:top bottom:bot duration:dur];

    // 3. Outgoing & Incoming 3-band RGB waveforms inside central box
    SGDrawThreeBandWaveformInRect(ctx, top, self.outTrack, self.recipe.outStartTime, dur, NO);
    double inStart = MAX(0.0, self.recipe.inStartTime + self.recipe.beatOffsetSeconds);
    SGDrawThreeBandWaveformInRect(ctx, bot, self.inTrack, inStart, dur, NO);

    // 4. Center divider hairline inside beatgrid strip
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.14].CGColor);
    CGContextSetLineWidth(ctx, 0.6);
    CGContextMoveToPoint(ctx, strip.origin.x, CGRectGetMidY(strip));
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(strip), CGRectGetMidY(strip));
    CGContextStrokePath(ctx);

    // 5. Four automation curves (non-selected first, selected on top)
    if (self.recipe) {
        for (NSInteger k = 0; k < 4; k++) {
            if (self.showNodesForSelectedParam && k == self.selectedParam) continue;
            [self drawCurveForKind:(SGMixParamKind)k inTop:top bottom:bot];
        }
        if (self.showNodesForSelectedParam) {
            [self drawCurveForKind:self.selectedParam inTop:top bottom:bot];
        }
    }

    // 6. Moving playhead during preview
    if (self.playheadProgress >= 0.0 && self.playheadProgress <= 1.0) {
        CGFloat x = top.origin.x + (CGFloat)self.playheadProgress * top.size.width;
        CGContextSetStrokeColorWithColor(ctx, UIColor.whiteColor.CGColor);
        CGContextSetLineWidth(ctx, 2.0);
        CGContextMoveToPoint(ctx, x, top.origin.y);
        CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(bot));
        CGContextStrokePath(ctx);
    }

    CGContextRestoreGState(ctx);

    // Crisp outer frame around active transition box (matches IMG_0090.PNG)
    boxPath.lineWidth = 1.4;
    [[UIColor colorWithWhite:0.95 alpha:0.88] setStroke];
    [boxPath stroke];
}

@end
