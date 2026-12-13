#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// One element of the simulator's accessibility tree. The frame is in screen points.
@interface SimNode : NSObject
@property(readonly) NSString *role, *subrole, *label, *value, *identifier;
@property(readonly) CGRect frame;
@property(readonly) BOOL focused;
@end

/// A booted iOS simulator, read and driven from the Mac with no XCTest: the accessibility tree through
/// CoreSimulator's accessibility channel and AccessibilityPlatformTranslation, input through SimulatorKit's HID client.
@interface SimBridge : NSObject
- (nullable instancetype)initWithUDID:(NSString *)udid developerDir:(NSString *)developerDir error:(NSError **)error;
/// Screen size in points, and pixels per point.
@property(readonly) CGSize screenSize;
@property(readonly) double scale;
/// The front app's elements (the home screen when no app is open), depth first.
- (NSArray<SimNode *> *)nodes;
- (BOOL)press:(SimNode *)node;
- (BOOL)setValue:(NSString *)value of:(SimNode *)node;
/// A finger down at the first point, through the rest, and up at the last; points in screen points.
- (void)touchAlong:(NSArray<NSValue *> *)points holdSeconds:(double)hold;
- (void)pressHome;
/// A HID keyboard usage (0x04 = a, 0x28 = Return), with a modifier usage held (0xE1 Shift, 0xE3 Command) or 0.
- (void)key:(int)usage modifier:(int)modifier;
@end

NS_ASSUME_NONNULL_END
