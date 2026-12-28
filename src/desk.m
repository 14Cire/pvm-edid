#import "desk.h"
#import "layout.h"

// ---------------------------------------------------------------- private CoreGraphics classes

@protocol VirtualMode <NSObject>
- (id)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)hz;
@end
@protocol VirtualSettings <NSObject>
@property (strong, nonatomic) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end
@protocol VirtualDescriptor <NSObject>
@property (nonatomic) unsigned int vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property (strong, nonatomic) NSString *name;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property (strong, nonatomic) id queue;
@end
@protocol VirtualDisplay <NSObject>
@property (readonly, nonatomic) unsigned int displayID;
- (id)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

static Class ModeClass(void)       { return NSClassFromString(@"CGVirtualDisplayMode"); }
static Class SettingsClass(void)   { return NSClassFromString(@"CGVirtualDisplaySettings"); }
static Class DescriptorClass(void) { return NSClassFromString(@"CGVirtualDisplayDescriptor"); }
static Class DisplayClass(void)    { return NSClassFromString(@"CGVirtualDisplay"); }

enum { kMaxWide = 1280, kMaxHigh = 960 };   // the largest size below, in both directions

@implementation Desk { id<VirtualDisplay> _display; }

+ (BOOL)available { return ModeClass() && SettingsClass() && DescriptorClass() && DisplayClass(); }

static NSArray<NSValue *> *Sizes(const int (*list)[2], int n) {
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < n; i++) [a addObject:[NSValue valueWithSize:NSMakeSize(list[i][0], list[i][1])]];
    return a;
}

+ (NSArray<NSValue *> *)sizes43 {
    static const int list[][2] = {{640, 480}, {720, 540}, {800, 600}, {960, 720}, {1024, 768}, {1152, 864}, {1280, 960}};
    return Sizes(list, sizeof list / sizeof *list);
}

+ (NSArray<NSValue *> *)sizes169 {
    static const int list[][2] = {{854, 480}, {960, 540}, {1280, 720}};
    return Sizes(list, sizeof list / sizeof *list);
}

+ (BOOL)offers:(CGSize)size {
    NSValue *v = [NSValue valueWithSize:size];
    return [self.sizes43 containsObject:v] || [self.sizes169 containsObject:v];
}

- (instancetype)initWithSize:(CGSize)size {
    if (!(self = [super init]) || !Desk.available || ![Desk offers:size]) return nil;
    id<VirtualDescriptor> d = [DescriptorClass() new];
    d.queue = dispatch_get_main_queue();
    d.name = @"侬 LoDPI";
    // Fixed ids: macOS then remembers this screen's place in the arrangement.
    d.vendorID = 0x4E6F;
    d.productID = 0x0480;
    d.serialNum = 1;
    d.maxPixelsWide = kMaxWide;
    d.maxPixelsHigh = kMaxHigh;
    d.sizeInMillimeters = CGSizeMake(268, 201);
    d.redPrimary = CGPointMake(0.64, 0.33);
    d.greenPrimary = CGPointMake(0.30, 0.60);
    d.bluePrimary = CGPointMake(0.15, 0.06);
    d.whitePoint = CGPointMake(0.3127, 0.3290);
    _display = [(id<VirtualDisplay>)[DisplayClass() alloc] initWithDescriptor:d];
    if (!_display || ![self resize:size]) return nil;
    return self;
}

// Always a list of one. In a longer list macOS marks 640×480 and 720×540 as unusable and
// refuses to switch to them; as the only mode of the screen they work.
- (BOOL)resize:(CGSize)size {
    if (![Desk offers:size]) return NO;
    id mode = [(id<VirtualMode>)[ModeClass() alloc] initWithWidth:(unsigned)size.width height:(unsigned)size.height refreshRate:60];
    id<VirtualSettings> s = [SettingsClass() new];
    s.hiDPI = 0;
    s.modes = mode ? @[mode] : @[];
    if (!mode || ![_display applySettings:s]) return NO;
    _size = size;
    return YES;
}

- (CGDirectDisplayID)displayID { return _display.displayID; }
@end

// ---------------------------------------------------------------- pointer

@implementation PointerGuard {
    id _global, _local;
    CGDirectDisplayID _pvm, _desk;
}

- (void)keepOut:(CGDirectDisplayID)pvm toward:(CGDirectDisplayID)desk {
    _pvm = pvm;
    _desk = desk;
    [self check];
    if (_global) return;
    NSEventMask moves = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged | NSEventMaskOtherMouseDragged;
    __weak PointerGuard *me = self;
    _global = [NSEvent addGlobalMonitorForEventsMatchingMask:moves handler:^(NSEvent *e) { [me check]; }];
    _local = [NSEvent addLocalMonitorForEventsMatchingMask:moves handler:^NSEvent *(NSEvent *e) { [me check]; return e; }];
}

- (void)check {
    CGEventRef e = CGEventCreate(NULL);
    if (!e) return;
    CGPoint p = CGEventGetLocation(e);
    CFRelease(e);
    CGRect pvm = CGDisplayBounds(_pvm), desk = CGDisplayBounds(_desk);
    if (!CGRectContainsPoint(pvm, p) || CGRectContainsPoint(desk, p) || CGRectIsEmpty(desk)) return;
    CGPoint q = {MIN(MAX(p.x, CGRectGetMinX(desk) + 2), CGRectGetMaxX(desk) - 3),
                 MIN(MAX(p.y, CGRectGetMinY(desk) + 2), CGRectGetMaxY(desk) - 3)};
    CGWarpMouseCursorPosition(q);
    CGAssociateMouseAndMouseCursorPosition(true);   // or the pointer freezes for a quarter second
}

- (void)stop {
    if (_global) [NSEvent removeMonitor:_global];
    if (_local) [NSEvent removeMonitor:_local];
    _global = _local = nil;
}

- (void)dealloc { [self stop]; }
@end

// ---------------------------------------------------------------- stray windows

typedef void (^StrayBlock)(pid_t pid, CGRect frame);

static void ForEachStray(CGDirectDisplayID d, StrayBlock block) {
    CGRect screen = CGDisplayBounds(d);
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in list) {
        CGRect r;
        if (![w[(id)kCGWindowLayer] isEqual:@0] || [w[(id)kCGWindowOwnerPID] intValue] == getpid()) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r)) continue;
        if (r.size.width < 60 || r.size.height < 40) continue;
        if (CGRectContainsPoint(screen, CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)))) block([w[(id)kCGWindowOwnerPID] intValue], r);
    }
}

int CountWindowsOn(CGDirectDisplayID d) {
    __block int n = 0;
    ForEachStray(d, ^(pid_t pid, CGRect frame) { n++; });
    return n;
}

int MoveWindows(CGDirectDisplayID from, CGDirectDisplayID to) {
    if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt: @YES})) return -1;
    CGRect a = CGDisplayBounds(from), b = CGDisplayBounds(to);
    NSMutableSet<NSNumber *> *pids = [NSMutableSet set];
    ForEachStray(from, ^(pid_t pid, CGRect frame) { [pids addObject:@(pid)]; });
    int moved = 0;
    for (NSNumber *pid in pids) {
        AXUIElementRef app = AXUIElementCreateApplication(pid.intValue);
        CFTypeRef list = NULL;
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &list);
        for (id item in (__bridge NSArray *)list) {
            AXUIElementRef w = (__bridge AXUIElementRef)item;
            CFTypeRef pv = NULL, sv = NULL;
            CGPoint p;
            CGSize s;
            BOOL known = AXUIElementCopyAttributeValue(w, kAXPositionAttribute, &pv) == kAXErrorSuccess && AXValueGetValue(pv, kAXValueCGPointType, &p) &&
                         AXUIElementCopyAttributeValue(w, kAXSizeAttribute, &sv) == kAXErrorSuccess && AXValueGetValue(sv, kAXValueCGSizeType, &s);
            if (pv) CFRelease(pv);
            if (sv) CFRelease(sv);
            if (!known || !CGRectContainsPoint(a, CGPointMake(p.x + s.width / 2, p.y + s.height / 2))) continue;
            CGSize fit = {MIN(s.width, b.size.width), MIN(s.height, b.size.height - 30)};
            CGPoint q = {b.origin.x + MIN(MAX(p.x - a.origin.x, 0), b.size.width - fit.width),
                         b.origin.y + 30 + MIN(MAX(p.y - a.origin.y - 30, 0), b.size.height - 30 - fit.height)};
            AXValueRef qv = AXValueCreate(kAXValueCGPointType, &q), fv = AXValueCreate(kAXValueCGSizeType, &fit);
            if (AXUIElementSetAttributeValue(w, kAXPositionAttribute, qv) == kAXErrorSuccess) moved++;
            if (!CGSizeEqualToSize(fit, s)) AXUIElementSetAttributeValue(w, kAXSizeAttribute, fv);
            CFRelease(qv);
            CFRelease(fv);
        }
        if (list) CFRelease(list);
        CFRelease(app);
    }
    return moved;
}
