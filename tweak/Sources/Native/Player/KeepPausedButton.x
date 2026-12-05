// Spotify dims the player's play button to half while a song loads. A skip that keeps the song paused
// (Shared/Player/KeepPaused.x) loads one, and the dip read as a blink, so the button stays lit while it holds. Only
// the player's button (id SPTNowPlayingPlayButton): the sticky header and other pages use the same class.
#import "Core/SGCore.h"
#import "Shared/Player/PlayerSettings.h"

%hook _TtC28EncoreConsumerMobile_BaseKit14PlayButtonView
- (void)setAlpha:(CGFloat)alpha {
    BOOL held = SGKeepPausedHolding() && [((UIView *)self).accessibilityIdentifier isEqualToString:@"SPTNowPlayingPlayButton"];
    %orig(held ? 1 : alpha);
}
%end

%ctor {
    if (!SGNativeUI()) return;
    %init;
}
