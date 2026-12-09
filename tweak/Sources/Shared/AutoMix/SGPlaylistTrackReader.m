#import "SGPlaylistTrackReader.h"
#import "Core/SGCore.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SGVideoSwitchPill.h"
#import "Headers/SPTPlayer.h"

@implementation SGPlaylistSnapshot
@end

static NSString *SGReaderURIString(id uri) {
    if ([uri isKindOfClass:NSURL.class]) return ((NSURL *)uri).absoluteString;
    if ([uri isKindOfClass:NSString.class]) return (NSString *)uri;
    return nil;
}

static UIView *SGFindFirstByIdentifierPrefix(UIView *root, NSString *prefix) {
    if (!root) return nil;
    __block UIView *found = nil;
    SGForEachView(root, ^(UIView *v) {
        if (!found && [v.accessibilityIdentifier hasPrefix:prefix]) found = v;
    });
    return found;
}

static NSString *SGFirstLabelTextIn(UIView *root) {
    if (!root) return nil;
    __block NSString *text = nil;
    SGForEachView(root, ^(UIView *v) {
        if (text || ![v isKindOfClass:UILabel.class]) return;
        NSString *t = [((UILabel *)v).text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (t.length > 0) text = t;
    });
    return text;
}

static UIImage *SGFirstImageIn(UIView *root) {
    if (!root) return nil;
    __block UIImage *img = nil;
    SGForEachView(root, ^(UIView *v) {
        if (img || ![v isKindOfClass:UIImageView.class]) return;
        UIImage *candidate = ((UIImageView *)v).image;
        if (candidate && candidate.size.width >= 20) img = candidate;
    });
    return img;
}

static SGMixTrack * _Nullable SGTrackFromCell(UIView *cell) {
    UIView *row = SGFindFirstByIdentifierPrefix(cell, @"Encore.ListRow")
        ?: SGFindFirstByIdentifierPrefix(cell, @"Track.Row");
    if (!row) return nil;

    NSString *title = SGFirstLabelTextIn(SGFindFirstByIdentifierPrefix(row, @"Track.Row.Content.Title"));
    if (!title.length) return nil;
    NSString *subtitle = SGFirstLabelTextIn(SGFindFirstByIdentifierPrefix(row, @"Track.Row.Content.Subtitle")) ?: @"";
    // Strip explicit/video prefixes like "E • Artist"
    NSArray<NSString *> *parts = [subtitle componentsSeparatedByString:@" • "];
    NSString *artist = parts.lastObject ?: subtitle;
    if ([artist isEqualToString:@"E"] && parts.count > 1) artist = parts[1];

    UIImage *art = SGFirstImageIn(SGFindFirstByIdentifierPrefix(row, @"Encore.ImageView")) ?: SGFirstImageIn(row);

    SGMixTrack *track = [SGMixTrack new];
    track.title = title;
    track.artist = artist;
    track.trackID = [NSString stringWithFormat:@"%@-%@", artist.lowercaseString, title.lowercaseString];
    track.artworkImage = art;
    track.duration = 200.0;

    // Hydrate from cached analysis if already analyzed
    SGMixTrack *cached = [[SGMixStore sharedStore] cachedTrackForID:track.trackID]
        ?: [[SGMixStore sharedStore] cachedTrackForTitle:title artist:artist];
    if (cached) {
        cached.artworkImage = art ?: cached.artworkImage;
        return cached;
    }
    return track;
}

static SGMixTrack *SGTrackFromPlayerTrack(SPTPlayerTrack *pt, double durationHint) {
    SGMixTrack *t = [SGMixTrack new];
    t.trackID = SGReaderURIString(pt.URI) ?: [NSString stringWithFormat:@"%@-%@", pt.artistName.lowercaseString ?: @"", pt.trackTitle.lowercaseString ?: @""];
    t.title = pt.trackTitle ?: @"Unknown Track";
    t.artist = pt.artistName ?: @"";
    t.artworkURL = SGPlayerArtworkURLFromMetadata(pt.metadata).absoluteString;
    t.duration = durationHint > 5 ? durationHint : 200.0;

    SGMixTrack *cached = [[SGMixStore sharedStore] cachedTrackForID:t.trackID]
        ?: [[SGMixStore sharedStore] cachedTrackForTitle:t.title artist:t.artist];
    if (cached) {
        if (!cached.artworkURL.length && t.artworkURL.length) cached.artworkURL = t.artworkURL;
        return cached;
    }
    return t;
}

@implementation SGPlaylistTrackReader

+ (NSString *)playlistKeyForTitle:(nullable NSString *)hintTitle {
    NSString *t = [hintTitle stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length) t = @"Playlist Mix";
    return [NSString stringWithFormat:@"playlist:%@", t.lowercaseString];
}

+ (nullable SGMixTrack *)trackFromCellView:(nullable UIView *)cell {
    return cell ? SGTrackFromCell(cell) : nil;
}

+ (SGPlaylistSnapshot *)snapshotFromPageView:(nullable UIView *)pageView
                             playlistTitle:(nullable NSString *)hintTitle {
    SGPlaylistSnapshot *snap = [SGPlaylistSnapshot new];
    snap.playlistTitle = hintTitle.length ? hintTitle : @"Playlist Mix";
    snap.playlistKey = [self playlistKeyForTitle:snap.playlistTitle];

    NSMutableArray<SGMixTrack *> *tracks = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    if (pageView) {
        __block UICollectionView *list = nil;
        SGForEachView(pageView, ^(UIView *v) {
            if (!list && [v isKindOfClass:UICollectionView.class] && v.bounds.size.height > 150) {
                if ([v.accessibilityIdentifier containsString:@"Playlist"] || ((UICollectionView *)v).visibleCells.count > 0) {
                    list = (UICollectionView *)v;
                }
            }
        });
        if (list) {
            NSArray<UICollectionViewCell *> *cells = [list.visibleCells sortedArrayUsingComparator:^NSComparisonResult(UICollectionViewCell *a, UICollectionViewCell *b) {
                NSIndexPath *ia = [list indexPathForCell:a];
                NSIndexPath *ib = [list indexPathForCell:b];
                if (!ia || !ib) return (a.frame.origin.y < b.frame.origin.y) ? NSOrderedAscending : NSOrderedDescending;
                return [ia compare:ib];
            }];
            for (UICollectionViewCell *cell in cells) {
                SGMixTrack *t = SGTrackFromCell(cell);
                if (!t || !t.title.length) continue;
                NSString *dedupe = [NSString stringWithFormat:@"%@|%@", t.title.lowercaseString, t.artist.lowercaseString];
                if ([seen containsObject:dedupe]) continue;
                [seen addObject:dedupe];
                [tracks addObject:t];
            }
        }
    }

    // Supplement with live player queue tracks if visible cells yielded < 3 tracks
    Class trackCls = NSClassFromString(@"SPTPlayerTrack");
    SPTPlayerState *state = SGPlayerState();
    if (tracks.count < 3 && state.track) {
        SGMixTrack *cur = SGTrackFromPlayerTrack(state.track, state.duration);
        NSString *dedupe = [NSString stringWithFormat:@"%@|%@", cur.title.lowercaseString, cur.artist.lowercaseString];
        if (![seen containsObject:dedupe]) {
            [seen addObject:dedupe];
            [tracks addObject:cur];
        }
        for (id obj in state.future) {
            if (!trackCls || ![obj isKindOfClass:trackCls]) continue;
            SGMixTrack *ft = SGTrackFromPlayerTrack((SPTPlayerTrack *)obj, 200.0);
            NSString *fd = [NSString stringWithFormat:@"%@|%@", ft.title.lowercaseString, ft.artist.lowercaseString];
            if ([seen containsObject:fd]) continue;
            [seen addObject:fd];
            [tracks addObject:ft];
            if (tracks.count >= 25) break;
        }
    }

    // Enrich UI tracks with matching URIs from player state if currently playing the same track
    if (state.track) {
        NSString *curTitle = state.track.trackTitle.lowercaseString;
        NSString *curURI = SGReaderURIString(state.track.URI);
        for (SGMixTrack *t in tracks) {
            if (curURI.length && [t.title.lowercaseString isEqualToString:curTitle]) {
                t.trackID = curURI;
                if (state.duration > 10) t.duration = state.duration;
            }
        }
        for (id obj in state.future) {
            if (!trackCls || ![obj isKindOfClass:trackCls]) continue;
            SPTPlayerTrack *pt = (SPTPlayerTrack *)obj;
            NSString *ptURI = SGReaderURIString(pt.URI);
            NSString *ptTitle = pt.trackTitle.lowercaseString;
            for (SGMixTrack *t in tracks) {
                if (ptURI.length && [t.title.lowercaseString isEqualToString:ptTitle]) t.trackID = ptURI;
            }
        }
    }

    if (tracks.count == 0) {
        // Sample set when launched directly from Settings with nothing queued yet
        NSArray<NSArray<NSString *> *> *demos = @[
            @[@"Midnight City", @"M83", @"105", @"4B"],
            @[@"The Less I Know The Better", @"Tame Impala", @"117", @"5A"],
            @[@"Blinding Lights", @"The Weeknd", @"171", @"1A"],
            @[@"Instant Crush", @"Daft Punk", @"110", @"5A"],
        ];
        for (NSArray<NSString *> *d in demos) {
            SGMixTrack *t = [SGMixTrack new];
            t.title = d[0]; t.artist = d[1];
            t.bpm = d[2].doubleValue; t.camelotKey = d[3];
            t.trackID = [NSString stringWithFormat:@"demo:%@", d[0].lowercaseString];
            t.duration = 215.0;
            t.energy = 0.78f;
            [tracks addObject:t];
        }
    }

    NSArray<NSString *> *savedOrder = [[SGMixStore sharedStore] orderedTrackIDsForPlaylist:snap.playlistKey];
    if (savedOrder.count > 0 && tracks.count > 1) {
        NSMutableDictionary<NSString *, SGMixTrack *> *byKey = [NSMutableDictionary dictionaryWithCapacity:tracks.count * 2];
        for (SGMixTrack *t in tracks) {
            if (t.trackID.length) byKey[t.trackID] = t;
            NSString *slug = [NSString stringWithFormat:@"%@-%@", t.artist.lowercaseString ?: @"", t.title.lowercaseString ?: @""];
            byKey[slug] = t;
        }
        NSMutableArray<SGMixTrack *> *ordered = [NSMutableArray arrayWithCapacity:tracks.count];
        NSMutableSet<SGMixTrack *> *used = [NSMutableSet set];
        for (NSString *k in savedOrder) {
            SGMixTrack *match = byKey[k];
            if (match && ![used containsObject:match]) {
                [used addObject:match];
                [ordered addObject:match];
            }
        }
        for (SGMixTrack *t in tracks) {
            if (![used containsObject:t]) [ordered addObject:t];
        }
        tracks = ordered;
    }

    snap.tracks = tracks;
    return snap;
}

+ (SGPlaylistSnapshot *)snapshotFromCurrentPlayerQueue {
    return [self snapshotFromPageView:nil playlistTitle:@"Now Playing Queue"];
}

@end
