// A virtual desktop: a screen that exists only in software. macOS lays windows out on it at a
// low resolution without HiDPI, and the overlay draws it, stretched, onto the PVM.
#import <Cocoa/Cocoa.h>

@interface Desk : NSObject
@property (readonly) CGDirectDisplayID displayID;
@property (readonly) CGSize size;
+ (BOOL)available;                    // NO once macOS drops the private classes
+ (NSArray<NSValue *> *)sizes43;      // sizes on offer
+ (NSArray<NSValue *> *)sizes169;
+ (BOOL)allows:(CGSize)size;          // any size up to the largest one on offer
- (instancetype)initWithSize:(CGSize)size;
- (BOOL)resize:(CGSize)size;          // in place: windows stay where they are
@end

// Keeps the pointer out of the PVM's own desktop, which the overlay hides.
@interface PointerGuard : NSObject
- (void)keepOut:(CGDirectDisplayID)pvm toward:(CGDirectDisplayID)desk;
- (void)stop;
@end

// Windows left on the PVM's own desktop, under the overlay.
int CountWindowsOn(CGDirectDisplayID d);
// Moves them to `to`. Needs the Accessibility permission; returns how many moved, -1 without it.
int MoveWindows(CGDirectDisplayID from, CGDirectDisplayID to);
