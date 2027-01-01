#import "VirtualDisplay.h"

// The parts of the private classes that are used. The names are ours; the classes are looked up when needed.
@interface MMDescriptor : NSObject
@property(nonatomic, strong) NSString *name;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) unsigned int vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint whitePoint, redPrimary, greenPrimary, bluePrimary;
@end
@interface MMSettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic, strong) NSArray *modes;
@end
@interface MMMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end
@interface MMDisplay : NSObject
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

static Class find(NSString *name, NSArray<NSString *> *selectors) {
    Class c = NSClassFromString(name);
    for (NSString *s in selectors) if (![c instancesRespondToSelector:NSSelectorFromString(s)]) return nil;
    return c;
}

@implementation MMVirtualDisplay {
    MMDisplay *_display;
}

- (instancetype)initWithName:(NSString *)name width:(unsigned)width height:(unsigned)height serial:(unsigned)serial {
    if (!(self = [super init])) return nil;
    Class descriptor = find(@"CGVirtualDisplayDescriptor", @[@"setName:", @"setQueue:", @"setVendorID:", @"setProductID:", @"setSerialNum:",
        @"setMaxPixelsWide:", @"setMaxPixelsHigh:", @"setSizeInMillimeters:", @"setWhitePoint:", @"setRedPrimary:", @"setGreenPrimary:", @"setBluePrimary:"]);
    Class display = find(@"CGVirtualDisplay", @[@"initWithDescriptor:", @"applySettings:", @"displayID"]);
    if (!descriptor || !display) return nil;
    @try {
        MMDescriptor *d = [[descriptor alloc] init];
        d.name = name;
        d.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        d.vendorID = 0x4d4d; d.productID = 0x5053; d.serialNum = serial;
        d.maxPixelsWide = width * 2; d.maxPixelsHigh = height * 2;
        d.sizeInMillimeters = CGSizeMake(width * 25.4 / 110, height * 25.4 / 110);
        d.whitePoint = CGPointMake(0.3127, 0.3290); // sRGB
        d.redPrimary = CGPointMake(0.64, 0.33); d.greenPrimary = CGPointMake(0.30, 0.60); d.bluePrimary = CGPointMake(0.15, 0.06);
        _display = [(MMDisplay *)[display alloc] initWithDescriptor:d];
    } @catch (NSException *e) { return nil; }
    return _display && _display.displayID ? self : nil;
}

- (CGDirectDisplayID)displayID { return _display.displayID; }

- (BOOL)applyWidth:(unsigned)width height:(unsigned)height retina:(BOOL)retina {
    Class settings = find(@"CGVirtualDisplaySettings", @[@"setHiDPI:", @"setModes:"]);
    Class mode = find(@"CGVirtualDisplayMode", @[@"initWithWidth:height:refreshRate:"]);
    if (!settings || !mode) return NO;
    @try {
        MMSettings *s = [[settings alloc] init];
        s.hiDPI = retina;
        s.modes = @[[(MMMode *)[mode alloc] initWithWidth:width height:height refreshRate:60]];
        return [_display applySettings:s];
    } @catch (NSException *e) { return NO; }
}
@end
