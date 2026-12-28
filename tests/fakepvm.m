// A virtual screen with the PVM's ids and its 480-line modes, so that the app can be tried
// without the monitor.
//   fakepvm <seconds> [<file> [stubborn]]
// With a file it plays the adapter, too (see NON_PRETEND_OUTPUT in src/pvm.m): the screen is
// there while the file holds an EDID of the PVM, and reconnects when that EDID changes. A
// stubborn one takes a new EDID only after another one in between.
#import <Cocoa/Cocoa.h>

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned)w height:(unsigned)h refreshRate:(double)hz;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (strong) NSArray *modes;
@property unsigned hiDPI;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property unsigned vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property (strong) NSString *name;
@property CGSize sizeInMillimeters;
@property CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property (strong) id queue;
@end
@interface CGVirtualDisplay : NSObject
@property (readonly) unsigned displayID;
- (instancetype)initWithDescriptor:(id)d;
- (BOOL)applySettings:(id)s;
@end

static CGVirtualDisplay *Plug(void) {
    CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
    d.queue = dispatch_get_main_queue();
    d.name = @"PVM-D14L5J";
    d.vendorID = 0x4DD9;
    d.productID = 0xD145;
    d.serialNum = 7;
    // The 1920×1080 mode only keeps macOS happy: without one of the full size it once took
    // the whole session down (macOS 26 and 27).
    d.maxPixelsWide = 1920;
    d.maxPixelsHigh = 1080;
    d.sizeInMillimeters = CGSizeMake(268, 201);
    d.redPrimary = CGPointMake(.64, .33);
    d.greenPrimary = CGPointMake(.30, .60);
    d.bluePrimary = CGPointMake(.15, .06);
    d.whitePoint = CGPointMake(.3127, .329);
    CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
    CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
    int sizes[][2] = {{1920, 1080}, {1280, 720}, {960, 720}, {1920, 480}, {1440, 480}, {1360, 480}};
    NSMutableArray *modes = [NSMutableArray array];
    for (int i = 0; i < 6; i++) [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:sizes[i][0] height:sizes[i][1] refreshRate:60]];
    s.modes = modes;
    printf("fake PVM: %s, display %u\n", [v applySettings:s] ? "ok" : "failed", v.displayID);
    // To the right of the main screen, like most second monitors.
    for (int i = 0; i < 20 && !CGDisplayIsOnline(v.displayID); i++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    CGDisplayConfigRef cfg;
    if (CGBeginDisplayConfiguration(&cfg) == kCGErrorSuccess) {
        CGConfigureDisplayOrigin(cfg, v.displayID, (int32_t)CGDisplayBounds(CGMainDisplayID()).size.width, 0);
        CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    }
    return v;
}

int main(int argc, const char *argv[]) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    NSString *file = argc > 2 ? @(argv[2]) : nil;
    BOOL stubborn = argc > 3;
    CGVirtualDisplay *screen = file ? nil : Plug();
    NSData *last = nil;
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:argc > 1 ? atof(argv[1]) : 600], *back = [NSDate date];
    while (end.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            if (!file) continue;
            NSData *now = [NSData dataWithContentsOfFile:file];
            const uint8_t *b = now.bytes;
            BOOL ours = now.length >= 128 && b[8] == 0x4D && b[9] == 0xD9;
            if (screen && (!ours || (!stubborn && ![now isEqual:last]))) {
                screen = nil;
                back = [NSDate dateWithTimeIntervalSinceNow:1.5];
                printf("fake PVM: gone, the EDID %s\n", ours ? "changed" : "is another one");
            }
            if (!screen && ours && back.timeIntervalSinceNow <= 0) screen = Plug();
            last = now;
        }
    }
    return 0;
}
