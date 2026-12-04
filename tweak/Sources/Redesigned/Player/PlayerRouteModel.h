#import <Foundation/Foundation.h>

// Apple's Bluetooth product ID (0x201B for AirPods 4 with ANC) of the connected accessory named `name`, read from the
// Device Information it offers over Bluetooth LE; 0 while it is not known. iOS hands this app no model for a Bluetooth
// route, but AirPods and Beats answer their PnP ID to any app allowed Bluetooth, whatever they are called.
// The first ask for a name starts the read (Spotify's own Bluetooth permission, asked once if it never was), and
// SGRAppleProductFoundNotification is posted on main once it is in. Safe on any thread.
NSUInteger SGRAppleProductNamed(NSString *name);
extern NSNotificationName const SGRAppleProductFoundNotification;
