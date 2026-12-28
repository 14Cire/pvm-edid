// Test patterns over a whole display, the same ones as in pattern.html.
// Esc closes the window, the arrow keys go through the list.
#import <Cocoa/Cocoa.h>

@interface PatternWindow : NSObject
+ (NSArray<NSArray<NSString *> *> *)patterns;      // {title, key}
- (void)show:(NSString *)key on:(CGDirectDisplayID)d;
- (void)close;
@end
