// The model of the Bluetooth headphones playing, read over Bluetooth LE (PlayerRouteModel.h).
#import "PlayerRouteModel.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import "Core/SGCore.h"

NSNotificationName const SGRAppleProductFoundNotification = @"SGRAppleProductFoundNotification";

static const uint16_t kAppleVendor = 0x004C;

@interface SGRRouteModel : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

@implementation SGRRouteModel {
    CBCentralManager *_manager;
    NSMutableDictionary<NSString *, NSNumber *> *_products;   // device name -> product ID, read
    NSMutableSet<NSString *> *_wanted;                          // names asked for and not read yet
    NSMutableSet<NSString *> *_checked;                         // names read again since launch, or being read
    NSMutableSet<CBPeripheral *> *_reading;
}

+ (instancetype)shared {
    static SGRRouteModel *model;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ model = [SGRRouteModel new]; });
    return model;
}

// What was read, kept across launches so AirPods back from their case or a relaunch draw at once, before a read.
// A cache file rather than a setting: device names stay out of settings backups and reports.
static NSURL *cacheURL(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"Retrine-route-products.plist"];
}

- (instancetype)init {
    if ((self = [super init])) {
        NSDictionary *kept = [NSDictionary dictionaryWithContentsOfURL:cacheURL() error:nil];
        _products = [NSMutableDictionary dictionary];
        for (NSString *name in kept)
            if ([name isKindOfClass:NSString.class] && [kept[name] isKindOfClass:NSNumber.class]) _products[name] = kept[name];
        _wanted = [NSMutableSet set];
        _checked = [NSMutableSet set];
        _reading = [NSMutableSet set];
    }
    return self;
}

- (NSUInteger)productNamed:(NSString *)name {
    if (!name.length) return 0;
    NSNumber *known;
    @synchronized (self) {
        known = _products[name];
        // Kept from an earlier launch, it is answered at once and read again once: new AirPods may keep the old name.
        if (known && [_checked containsObject:name]) return known.unsignedIntegerValue;
        [_checked addObject:name];
        [_wanted addObject:name];
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self look]; });
    return known.unsignedIntegerValue;
}

// On main. Peripherals already connected to this iPhone and offering Device Information: the headphones playing are
// among them while they play.
- (void)look {
    if (CBManager.authorization == CBManagerAuthorizationDenied || CBManager.authorization == CBManagerAuthorizationRestricted) return;
    if (!_manager) {
        _manager = [[CBCentralManager alloc] initWithDelegate:self queue:nil
                                                      options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
        return;   // centralManagerDidUpdateState: looks again once it is powered on
    }
    if (_manager.state != CBManagerStatePoweredOn) return;
    NSSet *wanted;
    @synchronized (self) { wanted = [_wanted copy]; }
    for (CBPeripheral *peripheral in [_manager retrieveConnectedPeripheralsWithServices:@[[CBUUID UUIDWithString:@"180A"]]]) {
        if (![wanted containsObject:peripheral.name ?: @""] || [_reading containsObject:peripheral]) continue;
        [_reading addObject:peripheral];
        peripheral.delegate = self;
        [_manager connectPeripheral:peripheral options:nil];
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) [self look];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    [peripheral discoverServices:@[[CBUUID UUIDWithString:@"180A"]]];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    [self done:peripheral];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    CBService *info = peripheral.services.firstObject;
    if (!info) { [self done:peripheral]; return; }
    [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A50"]] forService:info];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    CBCharacteristic *pnp = service.characteristics.firstObject;
    if (pnp) [peripheral readValueForCharacteristic:pnp];
    else [self done:peripheral];
}

// PnP ID: the source of the vendor ID (1 = Bluetooth SIG), then vendor, product and version, little endian.
- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)pnp error:(NSError *)error {
    const uint8_t *bytes = pnp.value.bytes;
    if (pnp.value.length >= 5) {
        uint16_t vendor = bytes[1] | bytes[2] << 8, product = bytes[3] | bytes[4] << 8;
        NSString *name = peripheral.name;
        // Another maker's accessory is remembered as 0, so it is not read again on every route change.
        BOOL apple = vendor == kAppleVendor;
        NSDictionary *kept;
        if (name.length) @synchronized (self) {
            _products[name] = @(apple ? product : 0);
            [_wanted removeObject:name];
            kept = [_products copy];
        }
        if (kept) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [kept writeToURL:cacheURL() error:nil]; });
        SGLog(@"redesign player: Bluetooth LE vendor 0x%04x product 0x%04x", vendor, product);
        if (apple) [NSNotificationCenter.defaultCenter postNotificationName:SGRAppleProductFoundNotification object:nil];
    }
    [self done:peripheral];
}

// The link was the system's before this read and stays its own: only this app's use of it ends.
- (void)done:(CBPeripheral *)peripheral {
    [_reading removeObject:peripheral];
    [_manager cancelPeripheralConnection:peripheral];
}

@end

NSUInteger SGRAppleProductNamed(NSString *name) {
    return [SGRRouteModel.shared productNamed:name];
}
