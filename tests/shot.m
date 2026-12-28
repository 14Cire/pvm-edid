// Saves what every display shows: <prefix>-pvm.png, -desk.png, -other.png. Prints the arrangement.
#import <Cocoa/Cocoa.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        __block int left = 1;
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *c, NSError *e) {
            if (!c) printf("no content: %s\n", e.description.UTF8String);
            left = (int)c.displays.count;
            for (SCDisplay *d in c.displays) {
                uint32_t v = CGDisplayVendorNumber(d.displayID);
                NSString *who = v == 0x4DD9 ? @"pvm" : v == 0x4E6F ? @"desk" : @"other";
                CGRect r = CGDisplayBounds(d.displayID);
                printf("%s: %gx%g at %g,%g\n", who.UTF8String, r.size.width, r.size.height, r.origin.x, r.origin.y);
                SCStreamConfiguration *cfg = [SCStreamConfiguration new];
                cfg.width = (size_t)r.size.width;
                cfg.height = (size_t)r.size.height;
                cfg.showsCursor = YES;
                [SCScreenshotManager captureImageWithFilter:[[SCContentFilter alloc] initWithDisplay:d excludingWindows:@[]] configuration:cfg completionHandler:^(CGImageRef i, NSError *err) {
                    if (i) [[[[NSBitmapImageRep alloc] initWithCGImage:i] representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                            writeToFile:[NSString stringWithFormat:@"%s-%@.png", argv[1], who] atomically:YES];
                    else printf("%s: %s\n", who.UTF8String, err.description.UTF8String);
                    left--;
                }];
            }
        }];
        for (int i = 0; i < 100 && left > 0; i++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        return left > 0;
    }
}
