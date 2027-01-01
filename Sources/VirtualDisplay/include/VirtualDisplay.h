#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A display that exists only in software. It is there for as long as this object is.
/// macOS has no public way to make one, so this uses private CoreGraphics classes and checks each of them first.
@interface MMVirtualDisplay : NSObject
@property(nonatomic, readonly) CGDirectDisplayID displayID;
/// nil when this macOS version cannot do it.
- (nullable instancetype)initWithName:(NSString *)name width:(unsigned)width height:(unsigned)height serial:(unsigned)serial;
/// `width` and `height` in points. `retina`: two pixels per point.
- (BOOL)applyWidth:(unsigned)width height:(unsigned)height retina:(BOOL)retina;
@end

NS_ASSUME_NONNULL_END
