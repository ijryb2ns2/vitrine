// The AutoMix page (App/ModSettings.x links it from the root, under either look): Spotify's own crossfade/automix
// controls plus Vitrine's on-device Mix Studio, 3-band Dual Waveform Transition Editor, Smart Reorder, and DSP.
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "AutoMix.h"
#import "SGAutoMixModel.h"
#import "SGAutoMixPlaylistSheet.h"

static const double kShortest = 1, kLongest = 12;

UIViewController *SGAutoMixSettingsPage(void) {
    SGModRow *toggle = SGOptionRow(@"AutoMix (Spotify Native)", nil, SGKeyAutoMix);
    toggle.changed = ^(BOOL on) { SGAutoMixApply(on); };

    NSArray<NSString *> *styles = @[@"Beat-matched", @"Crossfade"];
    SGModRow *style = SGMenuRow(@"Style", styles, ^NSString *{ return styles[(NSUInteger)SGAutoMixCurrentStyle()]; },
                                ^(NSInteger index) { SGAutoMixSetStyle(index); });
    style.waitsOn = SGKeyAutoMix;

    SGModRow *blend = SGSliderRow(@"Blend length", nil, kShortest, kLongest, 1,
        ^double {
            SGTransitionSettings s;
            return SGTransitionSettingsRead(&s) ? MAX(kShortest, MIN(kLongest, s.milliseconds / 1000.0)) : 5;
        },
        ^(double value) { SGAutoMixSetSeconds(lround(value)); },
        ^NSString *(double value) { return [NSString stringWithFormat:@"%ld s", lround(value)]; });
    blend.waitsOn = SGKeyAutoMix;

    SGModRow *studioToggle = SGSwitchRow(@"Mix Studio DSP & Transitions",
                                         @"Applies custom Volume, EQ bass swap, Filter sweep & Echo curves during track transitions",
                                         SGKeyAutoMixStudio);
    SGModRow *dualCoverToggle = SGSwitchRow(@"Dual-cover transition animation",
                                            @"Shows overlapping outgoing and incoming artwork with glow while mixing",
                                            SGKeyAutoMixDualCover);
    SGModRow *openStudio = SGActionRow(@"Open Mix Studio & Editor",
                                       @"Analyze BPM & Camelot keys, Smart Reorder, and edit 3-band transition waveforms",
                                       ^{ [SGAutoMixPlaylistSheet presentFromPageView:nil playlistTitle:@"Now Playing Mix"]; });

    NSString *note = SGAutoMixAccountAllows() ? nil : @"Spotify native AutoMix needs Premium or Spoof Premium; Vitrine Mix Studio works on all accounts.";
    return [[SGModPage alloc] initWithTitle:@"AutoMix" intro:nil sections:@[
        SGNotedSection(@"Spotify AutoMix", @[toggle, style, blend], note),
        SGNotedSection(@"Vitrine Mix Studio", @[studioToggle, dualCoverToggle, openStudio],
                       @"Open any playlist and tap Mix to inspect tracks, run Smart Reorder, and customize 3-band RGB waveform transitions."),
    ] footer:nil];
}
