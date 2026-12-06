#import <Foundation/Foundation.h>

// Main thread: only the selected local Bluetooth output may own a read.
// Invalidate on the notification's posting thread, before handing route selection to main.
void SGRAppleProductsInvalidate(void);
NSUInteger SGRAppleProductsEpoch(void);
BOOL SGRAppleProductsTerminal(NSUInteger epoch);
void SGRAppleProductsSelect(NSString *name, NSString *uid, NSUInteger epoch, BOOL visible);
void SGRAppleProductsStop(void);
// Cache only; safe on lookup workers. This route epoch's read.
NSString *SGRAppleProductSymbolForUID(NSString *uid);
// The product last read from this output in any epoch or launch (a port UID names one accessory); safe on lookup
// workers. Each visible read checks it again: an Apple answer replaces it, a non-Apple one removes it.
NSString *SGRAppleKnownProductSymbol(NSString *uid);
// Main thread. Seconds left, at most 1.5, while this epoch's first read of an output with no stored product runs: the
// footer holds the neutral glyph that long instead of the generic speaker. 0 when there is nothing to wait for.
NSTimeInterval SGRAppleProductHold(NSString *uid);
// On main: the resolved symbol, or nil when Bluetooth can no longer identify a product.
extern NSNotificationName const SGRAppleProductChangedNotification;
// A previously powered-on central lost its state. Visible consumers must select the current route again.
extern NSNotificationName const SGRAppleProductResetNotification;
