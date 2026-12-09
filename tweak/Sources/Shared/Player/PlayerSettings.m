// The player's settings that hold for either look: the lock screen widget's flags and YouTube MV settings.
#import "Core/SGCore.h"
#import "Core/SGMVManager.h"
#import "Settings/SGModPage.h"
#import "PlayerSettings.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/Lyrics/Lyrics.h"

SGModSection *SGMVSettingsSection(void) {
    SGModRow *enabled = SGSwitchRow(@"YouTube Music Videos",
                                    @"Adds Switch to video pill on Now Playing and Video feed on playlists without a custom server",
                                    SGKeyMVEnabled);
    SGModRow *officialOnly = SGSwitchRow(@"Prefer Official MVs only",
                                         @"Prioritizes VEVO, artist channels & Official Music Video releases and filters out lyrics/covers",
                                         SGKeyMVOfficialOnly);
    officialOnly.waitsOn = SGKeyMVEnabled;

    NSArray<NSString *> *qualities = @[@"480p", @"720p", @"1080p"];
    SGModRow *quality = SGMenuRow(@"Preferred quality", qualities,
                                  ^NSString *{ return qualities[(NSUInteger)MAX(0, MIN(2, SGInt(SGKeyMVQuality, 1)))]; },
                                  ^(NSInteger idx) { SGSetInt(SGKeyMVQuality, idx); });
    quality.waitsOn = SGKeyMVEnabled;

    SGModRow *mirrors = SGSwitchRow(@"Mirror fallback pool",
                                    @"Falls back to Piped/Invidious mirrors if direct YouTube InnerTube clients are blocked",
                                    SGKeyMVMirrors);
    mirrors.waitsOn = SGKeyMVEnabled;

    SGModRow *offset = SGSliderRow(@"Default sync offset", @"Fine-tune video vs audio alignment (long-press pill for per-track offset)",
                                   -5.0, 5.0, 0.2,
                                   ^double { return [NSUserDefaults.standardUserDefaults doubleForKey:SGKeyMVTimeOffset]; },
                                   ^(double val) { [NSUserDefaults.standardUserDefaults setDouble:val forKey:SGKeyMVTimeOffset]; },
                                   ^NSString *(double val) { return [NSString stringWithFormat:@"%+.1f s", val]; });
    offset.waitsOn = SGKeyMVEnabled;

    return SGNotedSection(@"Music Videos (Serverless YouTube)", @[enabled, officialOnly, quality, mirrors, offset],
                          @"Tap Switch to video on Now Playing to play muted MV synced to Spotify. Long-press the pill to switch alternate versions, adjust per-track sync, or expand fullscreen.");
}

// Widget first: the line in place of the artist (on the Lyrics page too, the same switch) and Like and dislike,
// the one lock screen control a song gets, which the Artwork section's star takes the place of
// (Shared/AnimatedArtwork/LockScreenStar.x locks the flag off). Spotify's flags for podcasts, audiobooks and its
// own lock screen artwork stay on the All flags page: the Artwork section is the mod's.
UIViewController *SGLockScreenWidgetPage(void) {
    SGModRow *likes = SGFlagRow(@"Like and dislike buttons", @"ios-feature-lockscreen.like_dislike_enabled");
    likes.subtitle = @"Off and locked while Switch with the star is on: the star takes their place";
    return [[SGModPage alloc] initWithTitle:@"Lock screen" intro:SGRestartNote sections:@[
        SGSection(@"Widget", @[SGLockScreenLyricsRow(), likes]),
        SGSection(@"Artwork", SGLockScreenMotionRows()),
    ] footer:nil];
}
