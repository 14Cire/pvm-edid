// The window with the sliders.
#import <Cocoa/Cocoa.h>
#import "picture.h"

@interface AdjustPanel : NSObject
@property (copy) void (^changed)(Adjust a);
@property (copy) void (^pattern)(NSString *key);   // asks for a test pattern, see pattern.h
- (void)show;
// `desk`: a virtual desktop is in use, so geometry and convergence work. `lines`: of the signal.
- (void)setAdjust:(Adjust)a desk:(BOOL)desk lines:(int)lines;
@end
