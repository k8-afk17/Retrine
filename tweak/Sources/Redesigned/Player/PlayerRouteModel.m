// The model of the Bluetooth headphones playing, read over Bluetooth LE (PlayerRouteModel.h).
#import "PlayerRouteModel.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import "Core/SGCore.h"
#import "Player.h"

NSNotificationName const SGRAppleProductChangedNotification = @"SGRAppleProductChangedNotification";

static const uint16_t kAppleVendor = 0x004C;
// A read that has not answered by then (the accessory out of range, back in its case) is given up.
static const NSTimeInterval kReadTimeout = 10;
// The least time between two looks for the same output, so a read that failed is tried again, but not on every frame.
static const CFTimeInterval kLookAgain = 3;

@interface SGRRouteModel : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

@implementation SGRRouteModel {
    CBCentralManager *_manager;
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *_products;   // output UID -> product IDs, read
    NSMutableSet<NSString *> *_checked;                         // output UIDs read since launch
    NSString *_wantedName, *_wantedUID;                         // the output to read: only the one playing
    CFAbsoluteTime _lookedAt;
    CBPeripheral *_reading;                                     // on main: the accessory being read,
    NSMutableArray<CBPeripheral *> *_queued;                    // the others with the output's name, after it,
    NSMutableSet<NSNumber *> *_answers;                         // what those read so far answered,
    NSString *_readingUID;                                      // and the output they are read for
    BOOL _answered, _failed;                                    // the one being read answered; one did not
    NSUInteger _readID;
    dispatch_queue_t _writes;
}

+ (instancetype)shared {
    static SGRRouteModel *model;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ model = [SGRRouteModel new]; });
    return model;
}

// What was read, by the output's UID, kept across launches so AirPods back from their case or a relaunch draw at
// once, before a read. A cache file rather than a setting: it stays out of settings backups and reports.
static NSURL *cacheURL(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"Retrine-output-products.plist"];
}

- (instancetype)init {
    if ((self = [super init])) {
        NSDictionary *kept = [NSDictionary dictionaryWithContentsOfURL:cacheURL() error:nil];
        _products = [NSMutableDictionary dictionary];
        for (NSString *uid in kept) {
            NSArray *products = kept[uid];
            if (![uid isKindOfClass:NSString.class] || ![products isKindOfClass:NSArray.class]) continue;
            BOOL numbers = YES;
            for (id product in products) numbers = numbers && [product isKindOfClass:NSNumber.class];
            if (numbers) _products[uid] = products;
        }
        _checked = [NSMutableSet set];
        // In the order the snapshots were taken, so an older one never lands over a newer one.
        _writes = dispatch_queue_create("Retrine.output-products", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (NSArray<NSNumber *> *)productsNamed:(NSString *)name uid:(NSString *)uid {
    if (!name.length || !uid.length) return @[];
    NSArray<NSNumber *> *known;
    @synchronized (self) {
        known = _products[uid];
        // Kept from an earlier launch, it is answered at once and read again once: the accessory may have changed.
        if ([_checked containsObject:uid]) return known ?: @[];
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if ([_wantedUID isEqual:uid] && now - _lookedAt < kLookAgain) return known ?: @[];
        _wantedName = [name copy];
        _wantedUID = [uid copy];
        _lookedAt = now;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self look]; });
    return known ?: @[];
}

// On main. Peripherals already connected to this iPhone and offering Device Information: the headphones playing are
// among them while they play. Only the output playing is read, and each accessory with its name in turn: AirPods are
// more than one.
- (void)look {
    if (!SGEnabled(SGRKeyPlayerMusicIcons)) return;
    if (CBManager.authorization == CBManagerAuthorizationDenied || CBManager.authorization == CBManagerAuthorizationRestricted) return;
    if (!_manager) {
        _manager = [[CBCentralManager alloc] initWithDelegate:self queue:nil
                                                      options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
        return;   // centralManagerDidUpdateState: looks again once it is powered on
    }
    if (_manager.state != CBManagerStatePoweredOn || _readingUID) return;
    NSString *name, *uid;
    @synchronized (self) {
        if (!_wantedUID || [_checked containsObject:_wantedUID]) return;
        name = _wantedName;
        uid = _wantedUID;
    }
    NSMutableArray<CBPeripheral *> *named = [NSMutableArray array];
    for (CBPeripheral *peripheral in [_manager retrieveConnectedPeripheralsWithServices:@[[CBUUID UUIDWithString:@"180A"]]])
        if ([peripheral.name isEqual:name]) [named addObject:peripheral];
    if (!named.count) return;
    _readingUID = uid;
    _queued = named;
    _answers = [NSMutableSet set];
    _failed = NO;
    [self readNext];
}

- (void)readNext {
    // Switched off, or another output playing now: the rest of this output's accessories are not read.
    BOOL current;
    @synchronized (self) { current = [_wantedUID isEqual:_readingUID]; }
    if (!current || !SGEnabled(SGRKeyPlayerMusicIcons)) {
        _queued = nil;
        _answers = nil;
        _readingUID = nil;
        [self look];
        return;
    }
    CBPeripheral *peripheral = _queued.firstObject;
    if (!peripheral) { [self finish]; return; }
    [_queued removeObjectAtIndex:0];
    _reading = peripheral;
    _answered = NO;
    NSUInteger readID = ++_readID;
    peripheral.delegate = self;
    [_manager connectPeripheral:peripheral options:nil];
    // A connection attempt never times out by itself.
    __weak SGRRouteModel *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kReadTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRRouteModel *model = weakSelf;
        if (model && model->_readID == readID && model->_reading == peripheral) [model done:peripheral];
    });
}

// Switched off: the read under way ends now, its connection cancelled, rather than at its next answer or its time out.
- (void)stop {
    if (SGEnabled(SGRKeyPlayerMusicIcons) || !_reading) return;
    _queued = nil;
    [self done:_reading];
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) [self look];
}

// Each step goes on only for the accessory being read, with Music app icons still on: switched off, the read ends at
// the next answer (done:, then readNext stops) instead of running to its end.
- (BOOL)goesOn:(CBPeripheral *)peripheral {
    if (peripheral == _reading && SGEnabled(SGRKeyPlayerMusicIcons)) return YES;
    [self done:peripheral];
    return NO;
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if ([self goesOn:peripheral]) [peripheral discoverServices:@[[CBUUID UUIDWithString:@"180A"]]];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    [self done:peripheral];
}

// The accessory went (into its case) before it answered.
- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral == _reading) [self done:peripheral];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (![self goesOn:peripheral]) return;
    CBService *info = peripheral.services.firstObject;
    if (!info) { [self done:peripheral]; return; }
    [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A50"]] forService:info];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (![self goesOn:peripheral]) return;
    CBCharacteristic *pnp = service.characteristics.firstObject;
    if (pnp) [peripheral readValueForCharacteristic:pnp];
    else [self done:peripheral];
}

// PnP ID: the source of the vendor ID (1 = Bluetooth SIG, 2 = USB-IF), then vendor, product and version, little endian.
- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)pnp error:(NSError *)error {
    const uint8_t *bytes = pnp.value.bytes;
    if (peripheral == _reading && pnp.value.length >= 5) {
        uint16_t vendor = bytes[1] | bytes[2] << 8, product = bytes[3] | bytes[4] << 8;
        // 0x004C is Apple's only as a Bluetooth SIG company ID. Another maker's accessory is remembered as 0, so it is
        // not read again on every route change.
        BOOL apple = bytes[0] == 0x01 && vendor == kAppleVendor;
        [_answers addObject:@(apple ? product : 0)];
        _answered = YES;
        SGLog(@"redesign player: Bluetooth LE source %u vendor 0x%04x product 0x%04x", bytes[0], vendor, product);
    }
    [self done:peripheral];
}

// The link was the system's before this read and stays its own: only this app's use of it ends. The next accessory
// with the output's name is read after it.
- (void)done:(CBPeripheral *)peripheral {
    [_manager cancelPeripheralConnection:peripheral];
    if (peripheral != _reading) return;
    if (!_answered) _failed = YES;
    _reading = nil;
    [self readNext];
}

// Every accessory with the output's name read. Any of them not answering (failed, gone, timed out) leaves the output
// unchecked and what was kept for it as it was, to be read again whole on a later ask: the one that did not answer may
// be the one playing.
- (void)finish {
    NSString *uid = _readingUID;
    NSSet<NSNumber *> *answers = _answers;
    _readingUID = nil;
    _answers = nil;
    if (!uid || !answers.count || _failed) return;
    NSArray<NSNumber *> *value = [answers.allObjects sortedArrayUsingSelector:@selector(compare:)];
    NSDictionary *kept;
    BOOL changed;
    @synchronized (self) {
        changed = ![_products[uid] isEqual:value];
        _products[uid] = value;
        [_checked addObject:uid];
        kept = [_products copy];
    }
    dispatch_async(_writes, ^{ [kept writeToURL:cacheURL() error:nil]; });
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:SGRAppleProductChangedNotification object:nil];
}

@end

void SGRAppleProductsStop(void) {
    [SGRRouteModel.shared stop];
}

NSArray<NSNumber *> *SGRAppleProductsOf(NSString *name, NSString *uid) {
    return [SGRRouteModel.shared productsNamed:name uid:uid];
}
