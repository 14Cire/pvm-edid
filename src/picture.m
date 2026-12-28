#import "picture.h"
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <CoreMedia/CoreMedia.h>
#include <mach/mach_time.h>

// ---------------------------------------------------------------- settings

const Adjust kNeutral = {.visW = 1, .visH = 1, .height = 1, .width = 1, .dark = 1, .gamma = 1, .gain = {1, 1, 1}};

NSDictionary *AdjustToDictionary(Adjust a) {
    NSMutableArray *conv = [NSMutableArray array];
    for (int c = 0; c < 2; c++) for (int i = 0; i < 9; i++) for (int k = 0; k < 2; k++) [conv addObject:@(a.conv[c][i][k])];
    return @{@"visW": @(a.visW), @"visH": @(a.visH), @"left": @(a.left), @"right": @(a.right), @"height": @(a.height), @"width": @(a.width), @"x": @(a.x), @"y": @(a.y),
             @"top": @(a.top), @"bottom": @(a.bottom), @"trapezoid": @(a.trapezoid), @"pin": @(a.pin),
             @"angle": @(a.angle), @"bow": @(a.bow), @"conv": conv, @"look": @(a.look), @"dark": @(a.dark),
             @"gamma": @(a.gamma), @"black": @(a.black), @"gain": @[@(a.gain[0]), @(a.gain[1]), @(a.gain[2])]};
}

Adjust AdjustFromDictionary(NSDictionary *d) {
    Adjust a = kNeutral;
    if (![d isKindOfClass:[NSDictionary class]]) return a;
#define READ(field) if ([d[@#field] isKindOfClass:[NSNumber class]]) a.field = [d[@#field] floatValue]
    READ(visW); READ(visH); READ(left); READ(right); READ(height); READ(width); READ(x); READ(y); READ(top); READ(bottom); READ(trapezoid); READ(pin);
    READ(angle); READ(bow); READ(dark); READ(gamma); READ(black);
#undef READ
    if ([d[@"look"] isKindOfClass:[NSNumber class]]) a.look = [d[@"look"] intValue];
    NSArray *conv = d[@"conv"], *gain = d[@"gain"];
    if ([conv isKindOfClass:[NSArray class]] && conv.count == 36)
        for (int i = 0; i < 36; i++) a.conv[i / 18][i % 18 / 2][i % 2] = [conv[i] floatValue];
    if ([gain isKindOfClass:[NSArray class]] && gain.count == 3)
        for (int i = 0; i < 3; i++) a.gain[i] = [gain[i] floatValue];
    // A bad value here could leave the PVM without a usable picture.
    a.visW = fminf(fmaxf(a.visW, 0.5f), 1);
    a.visH = fminf(fmaxf(a.visH, 0.5f), 1);
    a.left = fminf(fmaxf(a.left, 0), 0.2f);
    a.right = fminf(fmaxf(a.right, 0), 0.2f);
    a.height = fminf(fmaxf(a.height, 0.2f), 2);
    a.width = fminf(fmaxf(a.width, 0.2f), 2);
    a.gamma = fminf(fmaxf(a.gamma, 0.3f), 3);
    a.dark = fminf(fmaxf(a.dark, 0), 1);
    return a;
}

static BOOL HasConvergence(Adjust a) {
    for (int c = 0; c < 2; c++) for (int i = 0; i < 9; i++) if (a.conv[c][i][0] != 0 || a.conv[c][i][1] != 0) return YES;
    return NO;
}

Adjust WithPlacementOf(Adjust a, Adjust p) {
    a.visW = p.visW;
    a.visH = p.visH;
    a.x = p.x;
    a.y = p.y;
    a.left = p.left;
    a.right = p.right;
    return a;
}

int LinesPerRow(int signalLines, int look) {
    if (look <= 0 || signalLines % look != 0) return 0;
    int n = signalLines / look;
    return n >= 2 ? n : 0;
}

// Share of the raster the full desktop fills in each direction.
static void Fit(CGSize base, double aspect, double *w, double *h) {
    double shape = base.width / base.height;
    // 854×480 is 16:9 but for a third of a pixel; do not leave a sliver of black for that.
    if (fabs(shape / aspect - 1) < 0.002) shape = aspect;
    *w = fmin(1, shape / aspect);
    *h = fmin(1, aspect / shape);
}

static double Even(double v) { return 2 * floor(v / 2 + 0.001); }

CGSize VisibleSize(CGSize base, double aspect, Adjust a) {
    double fw, fh;
    Fit(base, aspect, &fw, &fh);
    return CGSizeMake(Even(base.width * fmin(1, a.visW / fw)), Even(base.height * fmin(1, a.visH / fh)));
}

Uniforms MakeUniforms(Adjust a, CGSize signal, CGSize base, double aspect) {
    double fw, fh;
    Fit(base, aspect, &fw, &fh);
    CGSize desk = VisibleSize(base, aspect, a);
    // Size in pixels of the signal, and a position on whole pixels: 1:1 has to stay 1:1.
    double w = fw * a.width * desk.width / base.width * signal.width;
    double h = fh * a.height * desk.height / base.height * signal.height;
    Uniforms u = {
        .signal = simd_make_float2(signal.width, signal.height), .desk = simd_make_float2(desk.width, desk.height),
        .black = simd_make_float2(round(a.left * signal.width), round(a.right * signal.width)),
        .top = a.top, .bottom = a.bottom, .trapezoid = a.trapezoid, .pin = a.pin, .angle = a.angle, .bow = a.bow,
        .lit = 1 - a.dark,
    };
    int per = LinesPerRow((int)signal.height, a.look);
    if (per > 0) {   // whole rows on whole lines, or the look would beat against the raster
        u.perRow = per;
        u.rows = fmax(1, round(h / per));
        h = u.rows * per;
    }
    double left = round((signal.width - w) / 2 + a.x * signal.width / 960);
    double top = round((signal.height - h) / 2 + a.y * signal.height / 720);
    u.firstLine = top;
    u.extent = simd_make_float2(w / signal.width, h / signal.height);
    u.centre = simd_make_float2((2 * left + w) / signal.width - 1, (2 * top + h) / signal.height - 1);
    if (HasConvergence(a)) {
        u.converge = 1;
        for (int c = 0; c < 2; c++) for (int i = 0; i < 9; i++)
            u.offset[c * 9 + i] = simd_make_float2(a.conv[c][i][0] * signal.width / 960, a.conv[c][i][1] * signal.height / 720);
    }
    return u;
}

CGRect PictureFrame(Uniforms u) {
    double w = u.extent.x * u.signal.x, h = u.extent.y * u.signal.y;
    return CGRectMake((1 + u.centre.x) / 2 * u.signal.x - w / 2, (1 + u.centre.y) / 2 * u.signal.y - h / 2, w, h);
}

void ApplyTransfer(CGDirectDisplayID d, Adjust a) {
    enum { N = 256, MAX_N = 4096 };
    static CGGammaValue kept[3][MAX_N];          // the display's table as it was before us
    static uint32_t keptCount;
    static CGDirectDisplayID keptFor;
    if (a.gamma == 1 && a.black == 0 && a.gain[0] == 1 && a.gain[1] == 1 && a.gain[2] == 1) {
        if (keptFor == d && keptCount) CGSetDisplayTransferByTable(d, keptCount, kept[0], kept[1], kept[2]);
        keptFor = 0;
        return;
    }
    if (keptFor != d) {
        if (CGGetDisplayTransferByTable(d, MAX_N, kept[0], kept[1], kept[2], &keptCount) != kCGErrorSuccess) keptCount = 0;
        keptFor = d;
    }
    CGGammaValue t[3][N];
    for (int c = 0; c < 3; c++) for (int i = 0; i < N; i++) {
        double v = a.black + (a.gain[c] - a.black) * pow(i / (double)(N - 1), 1 / a.gamma);
        t[c][i] = (CGGammaValue)fmin(1, fmax(0, v));
    }
    CGSetDisplayTransferByTable(d, N, t[0], t[1], t[2]);
}

// ---------------------------------------------------------------- shader

static NSString *ShaderSource(void) {
    const char *dir = getenv("NON_RESOURCES");   // for running the tests outside the app
    NSString *path = dir ? [@(dir) stringByAppendingPathComponent:@"picture.metal"]
                         : [[NSBundle mainBundle] pathForResource:@"picture" ofType:@"metal"];
    return path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] : nil;
}

@implementation Renderer {
    id<MTLRenderPipelineState> _pipeline;
}

- (instancetype)initWithError:(NSString **)why {
    if (!(self = [super init])) return nil;
    _device = MTLCreateSystemDefaultDevice();
    NSString *source = ShaderSource();
    NSError *err = nil;
    id<MTLLibrary> lib = source ? [_device newLibraryWithSource:source options:nil error:&err] : nil;
    if (lib) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib newFunctionWithName:@"cover"];
        d.fragmentFunction = [lib newFunctionWithName:@"picture"];
        // sRGB on both ends: the hardware averages light, not code values.
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
        _pipeline = [_device newRenderPipelineStateWithDescriptor:d error:&err];
    }
    if (_pipeline) return self;
    if (why) *why = !_device ? @"这台 Mac 上没有可用的 Metal 显卡" : !source ? @"程序里缺少 picture.metal" : err.localizedDescription;
    return nil;
}

- (void)encode:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)desk to:(id<MTLTexture>)out uniforms:(Uniforms)u {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = out;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:_pipeline];
    [e setFragmentTexture:desk atIndex:0];
    [e setFragmentBytes:&u length:sizeof u atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}
@end

// ---------------------------------------------------------------- windows over the PVM

NSRect WindowFrameForDisplay(CGDirectDisplayID d) {
    CGRect r = CGDisplayBounds(d);
    CGFloat h = CGDisplayBounds(CGMainDisplayID()).size.height;
    return NSMakeRect(r.origin.x, h - r.origin.y - r.size.height, r.size.width, r.size.height);
}

// Above everything macOS puts on that display, including full-screen spaces; clicks fall through.
static NSWindow *CoverWindow(BOOL opaque) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 16, 16) styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.canHide = NO;                            // hiding the app must not uncover the PVM
    w.level = NSScreenSaverWindowLevel;
    w.opaque = opaque;
    w.backgroundColor = opaque ? NSColor.blackColor : NSColor.clearColor;
    w.hasShadow = NO;
    w.ignoresMouseEvents = YES;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
                           NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    return w;
}

@interface Overlay () <SCStreamOutput, SCStreamDelegate>
@end

@implementation Overlay {
    Renderer *_renderer;
    id<MTLCommandQueue> _commands;
    NSWindow *_window;
    CAMetalLayer *_layer;
    SCStream *_stream;
    NSUInteger _generation;       // main queue: tells late callbacks of an old stream apart
    BOOL _starting;
    id _activity;

    dispatch_queue_t _capture, _draw;

    // @synchronized. Only the newest frame and settings are kept. The desktop runs at 60 Hz and
    // the PVM at 59.94: drawing every frame would build up a queue, and with it a delay.
    CVPixelBufferRef _frame, _still;
    double _frameTime;            // when it was shown on the desktop; 0 = drawn already
    Uniforms _uniforms, _stillUniforms;
    BOOL _ready, _drawing;
}

- (instancetype)initWithError:(NSString **)why {
    if (!(self = [super init])) return nil;
    if (!(_renderer = [[Renderer alloc] initWithError:why])) return nil;
    _commands = [_renderer.device newCommandQueue];
    dispatch_queue_attr_t fast = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    _capture = dispatch_queue_create("non.capture", fast);
    _draw = dispatch_queue_create("non.draw", fast);
    return self;
}

- (BOOL)running { return _starting || _stream != nil; }

- (void)cover:(CGDirectDisplayID)pvm {
    NSRect frame = WindowFrameForDisplay(pvm);
    if (!_window) {
        _window = CoverWindow(YES);
        _layer = [CAMetalLayer layer];
        _layer.device = _renderer.device;
        _layer.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
        _layer.colorspace = nil;               // the desktop's values go to the PVM unconverted
        _layer.maximumDrawableCount = 2;       // one frame less waiting
        _layer.opaque = YES;
        NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)];
        v.layer = _layer;
        v.wantsLayer = YES;
        _window.contentView = v;
    }
    [_window setFrame:frame display:YES];
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(pvm);
    double scale = mode && CGDisplayModeGetWidth(mode) ? (double)CGDisplayModeGetPixelWidth(mode) / CGDisplayModeGetWidth(mode) : 1;
    if (mode) CGDisplayModeRelease(mode);
    _layer.contentsScale = scale;
    _layer.drawableSize = CGSizeMake(frame.size.width * scale, frame.size.height * scale);
    [_window orderFrontRegardless];
    if (!_activity) _activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                                                                             reason:@"画面正在送往监视器"];
}

- (void)park { [_window orderOut:nil]; }
- (void)stop { if (self.running) [self stopStream]; }

- (void)stopStream {
    _generation++;
    SCStream *old = _stream;
    _stream = nil;
    _starting = NO;
    [old stopCaptureWithCompletionHandler:^(NSError *e) {}];
    @synchronized (self) {
        _ready = NO;
        if (_frame) CVPixelBufferRelease(_frame);
        _frame = NULL;
    }
    _delay = 0;
}

- (void)fail:(NSString *)why generation:(NSUInteger)g {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (g != self->_generation) return;
        [self stopStream];
        if (self.failed) self.failed(why);
    });
}

- (void)show:(CGDirectDisplayID)desk size:(CGSize)size {
    [self stopStream];
    _starting = YES;
    [self start:desk size:size tries:15 generation:_generation];
}

- (void)start:(CGDirectDisplayID)desk size:(CGSize)size tries:(int)tries generation:(NSUInteger)g {
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g != self->_generation) return;
            SCDisplay *display = nil;
            for (SCDisplay *d in content.displays) if (d.displayID == desk) display = d;
            // Just after a change the list may be behind. A stream made from an old, larger size
            // would take in what lies beyond the desktop, too.
            if (tries > 0 && (!display || display.width != (NSInteger)size.width || display.height != (NSInteger)size.height)) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{
                    if (g == self->_generation) [self start:desk size:size tries:tries - 1 generation:g];
                });
                return;
            }
            if (!display) {
                [self fail:error ? error.localizedDescription : @"系统的抓屏接口里看不到虚拟屏" generation:g];
                return;
            }
            SCStreamConfiguration *cfg = [SCStreamConfiguration new];
            cfg.width = (size_t)size.width;
            cfg.height = (size_t)size.height;
            cfg.sourceRect = CGRectMake(0, 0, size.width, size.height);
            cfg.pixelFormat = kCVPixelFormatType_32BGRA;
            cfg.minimumFrameInterval = CMTimeMake(1, 120);   // asking for exactly 1/60 drops frames
            cfg.queueDepth = 4;
            cfg.showsCursor = YES;
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
            SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:cfg delegate:self];
            NSError *err = nil;
            if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:self->_capture error:&err]) {
                [self fail:err.localizedDescription generation:g];
                return;
            }
            self->_stream = stream;
            self->_starting = NO;
            @synchronized (self) { self->_ready = YES; }
            [stream startCaptureWithCompletionHandler:^(NSError *e) {
                if (e) [self fail:e.localizedDescription generation:g];
            }];
        });
    }];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (stream == self->_stream) [self fail:error.localizedDescription generation:self->_generation];
    });
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen) return;
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    NSDictionary *info = attachments.firstObject;
    if ([info[SCStreamFrameInfoStatus] integerValue] != SCFrameStatusComplete) return;   // nothing changed
    CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
    if (!image || !CVPixelBufferGetIOSurface(image)) return;
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    @synchronized (self) {
        if (!_ready) return;
        CVPixelBufferRetain(image);
        if (_frame) CVPixelBufferRelease(_frame);
        _frame = image;
        _frameTime = [info[SCStreamFrameInfoDisplayTime] unsignedLongLongValue] * (double)base.numer / base.denom / 1e9;
    }
    [self wantDrawing];
}

- (void)setUniforms:(Uniforms)u {
    @synchronized (self) { _uniforms = u; }
    [self wantDrawing];
}

- (void)setStill:(CVPixelBufferRef)still uniforms:(Uniforms)u {
    @synchronized (self) {
        if (!still && !_still) return;
        if (still) CVPixelBufferRetain(still);
        if (_still) CVPixelBufferRelease(_still);
        _still = still;
        _stillUniforms = u;
    }
    [self wantDrawing];
}

- (void)wantDrawing {
    @synchronized (self) {
        BOOL live = _ready && _frame && _uniforms.signal.x > 0;
        if (_drawing || !_layer || (!_still && !live)) return;
        _drawing = YES;
    }
    dispatch_async(_draw, ^{ [self drawNewest]; });
}

- (void)drawNewest {
    @autoreleasepool {
        id<CAMetalDrawable> drawable = [_layer nextDrawable];   // waits for the PVM's next refresh
        CVPixelBufferRef frame;
        Uniforms u;
        double time;
        @synchronized (self) {                                  // so pick the frame only now
            _drawing = NO;
            frame = _still ?: _ready ? _frame : NULL;
            if (frame) CVPixelBufferRetain(frame);
            u = _still ? _stillUniforms : _uniforms;
            time = _still ? 0 : _frameTime;
            _frameTime = 0;
        }
        if (!frame) return;
        u.desk = simd_make_float2(CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame));
        if (!drawable) {               // timed out; without a retry a still picture would stay stale
            CVPixelBufferRelease(frame);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), _draw, ^{ [self wantDrawing]; });
            return;
        }

        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:CVPixelBufferGetWidth(frame)
                                                                                     height:CVPixelBufferGetHeight(frame) mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> desk = [_renderer.device newTextureWithDescriptor:td iosurface:CVPixelBufferGetIOSurface(frame) plane:0];
        id<MTLCommandBuffer> buffer = [_commands commandBuffer];
        [_renderer encode:buffer from:desk to:drawable.texture uniforms:u];
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> b) { CVPixelBufferRelease(frame); }];
        if (time > 0) {
            [drawable addPresentedHandler:^(id<MTLDrawable> d) {
                double late = d.presentedTime - time;
                if (d.presentedTime <= 0 || late < 0 || late > 1) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    self->_delay = self->_delay > 0 ? self->_delay * 0.9 + late * 0.1 : late;
                });
            }];
        }
        [buffer presentDrawable:drawable];
        [buffer commit];
    }
}

- (void)close {
    [self stopStream];
    [self setStill:NULL uniforms:(Uniforms){0}];
    dispatch_sync(_draw, ^{});     // nothing may still be using the layer
    [_window orderOut:nil];
    _window = nil;
    _layer = nil;
    if (_activity) [NSProcessInfo.processInfo endActivity:_activity];
    _activity = nil;
}

- (void)dealloc {
    if (_frame) CVPixelBufferRelease(_frame);
    if (_still) CVPixelBufferRelease(_still);
}
@end

// One pixel wide is enough; the layer stretches it sideways.
static CGImageRef CreateLines(size_t h, int perRow, float dark) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, 1, h, 8, 4, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!c) return NULL;
    CGContextSetRGBFillColor(c, 0, 0, 0, dark);
    for (size_t y = perRow - 1; y < h; y += perRow) CGContextFillRect(c, CGRectMake(0, h - 1 - y, 1, 1));
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return image;
}

@implementation Mask {
    NSWindow *_window;
    CALayer *_lines, *_left, *_right;
}

- (void)cover:(CGDirectDisplayID)pvm perRow:(int)perRow adjust:(Adjust)a {
    BOOL lines = perRow >= 2 && a.dark > 0;
    if (!lines && a.left <= 0 && a.right <= 0) { [self close]; return; }
    if (!_window) {
        _window = CoverWindow(NO);
        NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)];
        v.layer = [CALayer layer];
        v.wantsLayer = YES;
        _window.contentView = v;
        _lines = [CALayer layer];
        _lines.magnificationFilter = _lines.minificationFilter = kCAFilterNearest;
        _lines.contentsGravity = kCAGravityResize;
        _left = [CALayer layer];
        _right = [CALayer layer];
        _left.backgroundColor = _right.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
        for (CALayer *l in @[_lines, _left, _right]) [v.layer addSublayer:l];
    }
    NSRect frame = WindowFrameForDisplay(pvm);
    double w = frame.size.width, h = frame.size.height;
    [_window setFrame:frame display:YES];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGImageRef image = lines ? CreateLines((size_t)h, perRow, a.dark) : NULL;
    _lines.contents = (__bridge id)image;
    if (image) CGImageRelease(image);
    _lines.frame = CGRectMake(0, 0, w, h);
    _left.frame = CGRectMake(0, 0, round(a.left * w), h);
    _right.frame = CGRectMake(w - round(a.right * w), 0, round(a.right * w), h);
    [CATransaction commit];
    [_window orderFrontRegardless];
}

- (void)close { [_window orderOut:nil]; _window = nil; }
@end
