// Shim around CoreGraphics' undocumented CGVirtualDisplay API.
// Classes are looked up at runtime, so if Apple removes them we return an
// error instead of failing to launch.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VDDisplay : NSObject
@property(readonly) CGDirectDisplayID displayID;

+ (BOOL)isSupported;

/// Returns nil and sets `error` when the display cannot be created.
- (nullable instancetype)initWithName:(NSString *)name
                         serialNumber:(uint32_t)serial
                             maxWidth:(uint32_t)maxWidth
                            maxHeight:(uint32_t)maxHeight
                         onTerminated:(void (^)(void))onTerminated
                                error:(NSError **)error;

/// Can be called again on a live display to change resolution or refresh rate.
- (BOOL)applyWidth:(uint32_t)width
            height:(uint32_t)height
       refreshRate:(double)refreshRate
             error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
