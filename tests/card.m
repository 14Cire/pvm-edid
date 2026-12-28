// Keeps a picture on the virtual desktop: a frame on its outermost pixels, a circle, and a
// different colour in every pixel of a patch, to compare with what arrives on the PVM.
//   card <seconds>
#import <Cocoa/Cocoa.h>

@interface Card : NSView
@end
@implementation Card
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    double w = self.bounds.size.width, h = self.bounds.size.height;
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    [NSColor.blackColor set];
    NSRectFill(self.bounds);
    [NSColor.whiteColor set];
    NSFrameRect(self.bounds);
    CGContextSetLineWidth(c, 2);
    CGContextStrokeEllipseInRect(c, CGRectMake(w / 2 - h * 0.4, h * 0.1, h * 0.8, h * 0.8));
    for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
        [[NSColor colorWithDeviceRed:x / 63.0 green:y / 63.0 blue:(x * 7 + y * 13) % 5 / 4.0 alpha:1] set];
        NSRectFill(NSMakeRect(20 + x, 20 + y, 1, 1));
    }
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        w.level = NSStatusWindowLevel + 1;
        w.releasedWhenClosed = NO;
        w.contentView = [Card new];
        [NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(NSTimer *t) {
            CGDirectDisplayID ids[8], desk = 0;
            uint32_t n = 0;
            CGGetOnlineDisplayList(8, ids, &n);
            for (uint32_t i = 0; i < n; i++) if (CGDisplayVendorNumber(ids[i]) == 0x4E6F) desk = ids[i];
            if (!desk) { [w orderOut:nil]; return; }
            CGRect r = CGDisplayBounds(desk);
            NSRect f = NSMakeRect(r.origin.x, CGDisplayBounds(CGMainDisplayID()).size.height - CGRectGetMaxY(r), r.size.width, r.size.height);
            if (w.visible && NSEqualRects(w.frame, f)) return;
            [w setFrame:f display:YES];
            [w orderFrontRegardless];
        }];
        [NSTimer scheduledTimerWithTimeInterval:argc > 1 ? atof(argv[1]) : 600 repeats:NO block:^(NSTimer *t) { exit(0); }];
        [NSApp run];
    }
    return 0;
}
