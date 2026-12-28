// A virtual screen with the PVM's ids and its 480-line modes, so that the app can be tried
// without the monitor. Usage: fakepvm [seconds]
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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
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
        BOOL ok = [v applySettings:s];
        printf("fake PVM: %s, display %u\n", ok ? "ok" : "failed", v.displayID);
        fflush(stdout);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:argc > 1 ? atof(argv[1]) : 600]];
    }
    return 0;
}
