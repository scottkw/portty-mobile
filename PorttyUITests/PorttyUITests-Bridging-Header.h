// XCTest's private event synthesis, used only for the two-finger pan (XCUITest has no public multi-finger drag).
// The selectors are present in XCUIAutomation.framework (Xcode 27.2); a missing one fails the gesture test, not the build.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface XCPointerEventPath : NSObject
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
@end

@interface XCSynthesizedEventRecord : NSObject
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(UIInterfaceOrientation)orientation;
- (void)addPointerEventPath:(XCPointerEventPath *)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
