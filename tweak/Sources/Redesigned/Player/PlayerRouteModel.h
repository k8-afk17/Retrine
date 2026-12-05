#import <Foundation/Foundation.h>

// Apple's Bluetooth product IDs (0x201B for AirPods 4 with ANC) of the output playing, the one AVAudioSession names
// `name` with the port UID `uid`, read from the Device Information its accessory offers over Bluetooth LE. iOS hands
// this app no model for a Bluetooth route, but AirPods and Beats answer their PnP ID to any app allowed Bluetooth,
// whatever they are called. Bluetooth LE knows the accessory by its name only, so every connected accessory with the
// output's name is read (AirPods answer more than one, not always the same ID), and every product they answer is
// given, sorted, 0 for an accessory of another maker: the caller decides whether they agree. Empty while not known.
// The first ask for an output starts the read (Spotify's own Bluetooth permission, asked once if it never was); a
// failed read is tried again on a later ask. SGRAppleProductChangedNotification is posted on main when an output's
// product changes, to an Apple product or away from one. Nothing is read with Music app icons off. Safe on any thread.
NSArray<NSNumber *> *SGRAppleProductsOf(NSString *name, NSString *uid);
extern NSNotificationName const SGRAppleProductChangedNotification;
// On main, with Music app icons switched off: the read under way ends at once and its connection is cancelled.
void SGRAppleProductsStop(void);
