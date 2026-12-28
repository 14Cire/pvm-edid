// Saves what every display shows: <prefix>-pvm.png, -desk.png, -other.png. Prints the arrangement.
//   shot <prefix> [<seconds>]    with a time: only the PVM, again and again, <prefix>-00.png, -01.png …
#import <Cocoa/Cocoa.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

static void Save(CGImageRef i, NSString *path) {
    [[[[NSBitmapImageRep alloc] initWithCGImage:i] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

static int Burst(const char *prefix, double seconds) {
    CGDirectDisplayID ids[8], pvm = 0;
    uint32_t n = 0;
    CGGetOnlineDisplayList(8, ids, &n);
    for (uint32_t i = 0; i < n; i++) if (CGDisplayVendorNumber(ids[i]) == 0x4DD9) pvm = ids[i];
    NSDate *start = [NSDate date];
    for (int k = 0; -start.timeIntervalSinceNow < seconds; k++) {
        double at = -start.timeIntervalSinceNow;
        __block BOOL done = NO;
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *c, NSError *e) {
            SCDisplay *d = nil;
            for (SCDisplay *x in c.displays) if (x.displayID == pvm) d = x;
            if (!d) { done = YES; return; }
            SCStreamConfiguration *cfg = [SCStreamConfiguration new];
            cfg.width = (size_t)d.width;
            cfg.height = (size_t)d.height;
            [SCScreenshotManager captureImageWithFilter:[[SCContentFilter alloc] initWithDisplay:d excludingWindows:@[]] configuration:cfg completionHandler:^(CGImageRef i, NSError *err) {
                if (i) Save(i, [NSString stringWithFormat:@"%s-%02d.png", prefix, k]);
                done = YES;
            }];
        }];
        for (int i = 0; i < 100 && !done; i++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        printf("%s-%02d: %.2f s\n", prefix, k, at);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return 0;
}

// Width of the menu bar on a display. Less than the display's: macOS lays it out for another size.
static double MenuBar(CGRect screen) {
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    for (NSDictionary *w in list) {
        CGRect r;
        if (![w[(id)kCGWindowName] isEqual:@"Menubar"] || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r)) continue;
        if (CGPointEqualToPoint(r.origin, screen.origin)) return r.size.width;
    }
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (argc > 2) return Burst(argv[1], atof(argv[2]));
        __block int left = 1;
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *c, NSError *e) {
            if (!c) printf("no content: %s\n", e.description.UTF8String);
            left = (int)c.displays.count;
            for (SCDisplay *d in c.displays) {
                uint32_t v = CGDisplayVendorNumber(d.displayID);
                NSString *who = v == 0x4DD9 ? @"pvm" : v == 0x4E6F ? @"desk" : @"other";
                CGRect r = CGDisplayBounds(d.displayID);
                printf("%s: %gx%g at %g,%g, menu bar %g wide\n", who.UTF8String, r.size.width, r.size.height, r.origin.x, r.origin.y, MenuBar(r));
                SCStreamConfiguration *cfg = [SCStreamConfiguration new];
                cfg.width = (size_t)r.size.width;
                cfg.height = (size_t)r.size.height;
                cfg.showsCursor = YES;
                [SCScreenshotManager captureImageWithFilter:[[SCContentFilter alloc] initWithDisplay:d excludingWindows:@[]] configuration:cfg completionHandler:^(CGImageRef i, NSError *err) {
                    if (i) Save(i, [NSString stringWithFormat:@"%s-%@.png", argv[1], who]);
                    else printf("%s: %s\n", who.UTF8String, err.description.UTF8String);
                    left--;
                }];
            }
        }];
        for (int i = 0; i < 100 && left > 0; i++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        return left > 0;
    }
}
