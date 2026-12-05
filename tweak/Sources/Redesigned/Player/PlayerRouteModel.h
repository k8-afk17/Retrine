#import <Foundation/Foundation.h>

// Apple's Bluetooth product ID (0x201B for AirPods 4 with ANC) of the output playing, the one AVAudioSession names
// `name` with the port UID `uid`, read from the Device Information its accessory offers over Bluetooth LE. iOS hands
// this app no model for a Bluetooth route, but AirPods and Beats answer their PnP ID to any app allowed Bluetooth,
// whatever they are called. Bluetooth LE knows the accessory by its name only, so an output whose name two connected
// accessories share is not read.
// 0 while it is not known, and also once it is: an accessory of another maker, or one that cannot be told apart.
// The first ask for an output starts the read (Spotify's own Bluetooth permission, asked once if it never was); a
// failed read is tried again on a later ask. SGRAppleProductChangedNotification is posted on main when an output's
// product changes, to an Apple product or away from one. Nothing is read with Music app icons off. Safe on any thread.
NSUInteger SGRAppleProductOf(NSString *name, NSString *uid);
extern NSNotificationName const SGRAppleProductChangedNotification;
