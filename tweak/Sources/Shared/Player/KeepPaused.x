// Next and previous keep a paused song paused, as the Music app does, while SGKeyKeepPausedOnSkip is on. Spotify's
// core starts the song it skips to, so a pause follows the skip. The mod's gain drops to silence at once before the
// skip, so the moment the new song may play before the pause lands is not heard, and comes back once the player
// reports the new place paused (or after 3 s, if it never does). A skip to a chosen song (a queue or History pick,
// track set) still plays it.
#import "Core/SGCore.h"
#import "Headers/SPTPlayer.h"
#import "PlayerSettings.h"
#import "PlayerState.h"
#import "SpeedPitch.h"

static NSUInteger sg_muted;     // main thread: the skip that holds the gain at 0, 0 when none
static NSString *sg_fromTrack;
static double sg_fromPosition;

static void unmute(NSUInteger skip) {
    if (!sg_muted || sg_muted != skip) return;
    sg_muted = 0;
    SGPlayerSetGain(1);
}

@interface SGKeepPausedObserver : NSObject <SGPlayerStateObserver>
@end
@implementation SGKeepPausedObserver
- (void)playerStateDidChange:(SPTPlayerState *)state {}
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (!sg_muted || !state.isPaused) return;
    // The new song, or Previous's jump back to the start of this one.
    BOOL moved = ![SGURIString(state.track.URI) ?: @"" isEqualToString:sg_fromTrack ?: @""]
        || (sg_fromPosition > 1 && state.position < 1);
    if (!moved) return;
    // A report can pass through paused while the new song loads; unmute only if it is still paused a moment later.
    NSUInteger skip = sg_muted;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (SGPlayerState().isPaused) unmute(skip);
    });
}
@end

static id keepPaused(id<SPTPlayer> player, id track, id (^skip)(void)) {
    SPTPlayerState *state = player.state;
    if (track || !state.isPaused || !SGFlag(SGKeyKeepPausedOnSkip, NO)) return skip();
    NSString *from = SGURIString(state.track.URI);
    double position = state.position;
    SGPlayerSetGainNow(0);
    id result = skip();
    [player pause:nil];
    SGLog(@"keep paused: skip from %@ held paused", from);
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSUInteger count;
        NSUInteger mine = ++count;
        sg_muted = mine;
        sg_fromTrack = from;
        sg_fromPosition = position;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ unmute(mine); });
    });
    return result;
}

%hook SPTEsperantoPlayer
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    return keepPaused((id<SPTPlayer>)self, track, ^id { return %orig; });
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    return keepPaused((id<SPTPlayer>)self, track, ^id { return %orig; });
}
%end

%ctor {
    %init;
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGKeepPausedObserver *observer;
        observer = [SGKeepPausedObserver new];
        SGAddPlayerStateObserver(observer);
    });
}
