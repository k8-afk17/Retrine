// Next and previous keep a paused song paused, as the Music app does, while SGKeyKeepPausedOnSkip is on. Spotify's
// core starts the song it skips to, and a pause sent while that song still loads leaves the core playing and loading
// at once, with the play button dead. So the mod's gain drops to silence at once before the skip, the pause waits
// for the player to report the new place playing and loaded, a seek takes it back to 0, and the gain comes back
// once the player reports it paused (or after 5 s, if it never does). A skip to a chosen song (a queue or History
// pick, track set) still plays it. While it holds, every reader of the state but this file sees it paused and not
// loading, so the play button and its spinner do not flicker.
#import "Core/SGCore.h"
#import "Headers/SPTPlayer.h"
#import "PlayerSettings.h"
#import "PlayerState.h"
#import "SpeedPitch.h"
#import <stdatomic.h>

// Main thread. 0 none, 1 waiting for the new place to play, 2 paused, waiting for the report.
static int sg_phase;
static NSUInteger sg_skip;
static NSString *sg_fromTrack;
static double sg_fromPosition;
static __weak id<SPTPlayer> sg_player;
static atomic_bool sg_holding;      // any thread
static _Thread_local BOOL sg_raw;   // this file reads the state as it is

NSString *const SGKeepPausedHoldNotification = @"SGKeepPausedHoldNotification";

BOOL SGKeepPausedHolding(void) {
    return sg_phase != 0;
}

static void finish(NSUInteger skip, BOOL reported) {
    if (!sg_phase || sg_skip != skip) return;
    if (!reported) SGLog(@"keep paused: no paused report in 5 s (phase %d), the sound is back", sg_phase);
    sg_phase = 0;
    atomic_store(&sg_holding, false);
    SGPlayerSetGain(1);
    [NSNotificationCenter.defaultCenter postNotificationName:SGKeepPausedHoldNotification object:nil];
}

@interface SGKeepPausedObserver : NSObject <SGPlayerStateObserver>
@end
@implementation SGKeepPausedObserver
- (void)playerStateDidChange:(SPTPlayerState *)state {}
- (void)playerStateDidReport:(SPTPlayerState *)state {
    sg_raw = YES;
    BOOL paused = state.isPaused, loading = state.isLoading;
    sg_raw = NO;
    if (sg_phase == 2 && paused) {
        finish(sg_skip, YES);
    } else if (sg_phase == 1 && !paused && !loading) {
        // The new song, or Previous's jump back to the start of this one.
        BOOL moved = ![SGURIString(state.track.URI) ?: @"" isEqualToString:sg_fromTrack ?: @""]
            || (sg_fromPosition > 1 && state.position < 1);
        if (!moved) return;
        sg_phase = 2;
        id<SPTPlayer> player = sg_player;
        [player pause:nil];
        [player seekTo:0];
    }
}
@end

static id keepPaused(id<SPTPlayer> player, id track, id (^skip)(void)) {
    SPTPlayerState *state = player.state;
    if (track || !state.isPaused || !SGFlag(SGKeyKeepPausedOnSkip, NO)) return skip();
    NSString *from = SGURIString(state.track.URI);
    double position = state.position;
    SGPlayerSetGainNow(0);
    atomic_store(&sg_holding, true);
    SGLog(@"keep paused: skip from %@ held paused", from);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSUInteger mine = ++sg_skip;
        sg_phase = 1;
        sg_fromTrack = from;
        sg_fromPosition = position;
        sg_player = player;
        [NSNotificationCenter.defaultCenter postNotificationName:SGKeepPausedHoldNotification object:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finish(mine, NO); });
    });
    return skip();
}

%hook SPTPlayerState
- (BOOL)isPaused {
    return %orig || (atomic_load(&sg_holding) && !sg_raw);
}
- (BOOL)isLoading {
    return %orig && !(atomic_load(&sg_holding) && !sg_raw);
}
%end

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
