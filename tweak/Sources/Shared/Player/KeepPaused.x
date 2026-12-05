// Next and previous keep a paused song paused, as the Music app does, while SGKeyKeepPausedOnSkip is on. Spotify's
// core starts the song it skips to, so a pause follows the skip; the core runs commands in order, so the new song
// is paused before it sounds. A skip to a chosen song (a queue or History pick, track set) still plays it.
#import "Core/SGCore.h"
#import "Headers/SPTPlayer.h"
#import "PlayerSettings.h"

static id keepPaused(id<SPTPlayer> player, id track, BOOL wasPaused, id result) {
    if (!track && wasPaused && SGFlag(SGKeyKeepPausedOnSkip, NO)) [player pause:nil];
    return result;
}

%hook SPTEsperantoPlayer
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    BOOL paused = ((id<SPTPlayer>)self).state.isPaused;
    return keepPaused((id<SPTPlayer>)self, track, paused, %orig);
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    BOOL paused = ((id<SPTPlayer>)self).state.isPaused;
    return keepPaused((id<SPTPlayer>)self, track, paused, %orig);
}
%end

%ctor {
    %init;
}
