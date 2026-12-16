#import "CVirtualDisplay.h"

// Declarations match the Objective-C runtime metadata on macOS 26.7 (see
// docs/macos-virtual-display.md). They are never linked against directly.
@interface CGVirtualDisplayDescriptor : NSObject
@property(strong) dispatch_queue_t queue;
@property(copy) NSString *name;
@property uint32_t vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(copy) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)w height:(uint32_t)h refreshRate:(double)hz;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(strong) NSArray *modes;
@property uint32_t hiDPI;
@end
@interface CGVirtualDisplay : NSObject
@property(readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@end

static NSError *VDError(NSString *message) {
    return [NSError errorWithDomain:@"VirtualDisplay" code:1
                           userInfo:@{NSLocalizedDescriptionKey : message}];
}

@implementation VDDisplay {
    CGVirtualDisplay *_display;
}

+ (BOOL)isSupported {
    for (NSString *n in @[ @"CGVirtualDisplay", @"CGVirtualDisplayDescriptor",
                           @"CGVirtualDisplayMode", @"CGVirtualDisplaySettings" ])
        if (!NSClassFromString(n)) return NO;
    return YES;
}

- (instancetype)initWithName:(NSString *)name serialNumber:(uint32_t)serial
                    maxWidth:(uint32_t)maxWidth maxHeight:(uint32_t)maxHeight
                onTerminated:(void (^)(void))onTerminated error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (![VDDisplay isSupported]) {
        if (error) *error = VDError(@"This macOS version no longer provides CGVirtualDisplay.");
        return nil;
    }
    @try {
        CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        d.queue = dispatch_get_main_queue();
        d.name = name;
        d.vendorID = 0x4D44;   // "MD"
        d.productID = 0x0001;
        d.serialNum = serial;  // Stable, so macOS remembers the arrangement.
        d.maxPixelsWide = maxWidth;
        d.maxPixelsHigh = maxHeight;
        d.sizeInMillimeters = CGSizeMake(597, 336);  // 27-inch 16:9
        d.redPrimary = CGPointMake(0.640, 0.330);    // sRGB
        d.greenPrimary = CGPointMake(0.300, 0.600);
        d.bluePrimary = CGPointMake(0.150, 0.060);
        d.whitePoint = CGPointMake(0.3127, 0.3290);
        d.terminationHandler = ^(id a, id b) { onTerminated(); };
        _display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    } @catch (NSException *e) {
        if (error) *error = VDError(e.reason ?: e.name);
        return nil;
    }
    if (!_display || _display.displayID == kCGNullDirectDisplay) {
        if (error) *error = VDError(@"macOS refused to create the virtual display. Another copy of the host may already be running.");
        return nil;
    }
    return self;
}

- (CGDirectDisplayID)displayID { return _display.displayID; }

- (BOOL)applyWidth:(uint32_t)width height:(uint32_t)height
       refreshRate:(double)refreshRate error:(NSError **)error {
    @try {
        CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        s.hiDPI = 0;  // 1 point = 1 pixel: the receiver shows exactly these pixels.
        s.modes = @[ [[NSClassFromString(@"CGVirtualDisplayMode") alloc]
            initWithWidth:width height:height refreshRate:refreshRate] ];
        if ([_display applySettings:s]) return YES;
        if (error) *error = VDError(@"WindowServer rejected the display mode.");
    } @catch (NSException *e) {
        if (error) *error = VDError(e.reason ?: e.name);
    }
    return NO;
}
@end
