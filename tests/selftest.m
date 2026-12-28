// Checks the arithmetic and the shader without touching any display. Run by tests/run.sh.
#import <Cocoa/Cocoa.h>
#import "../src/layout.h"
#import "../src/picture.h"

static int gFailed, gChecks;
static void Check(BOOL ok, const char *fmt, ...) {
    va_list v;
    va_start(v, fmt);
    gChecks++;
    if (!ok) gFailed++;
    printf("%s  ", ok ? "ok  " : "FAIL");
    vprintf(fmt, v);
    printf("\n");
    va_end(v);
}

// ---------------------------------------------------------------- layout

static void TestLayout(void) {
    CGRect mac = {{0, 0}, {1512, 982}}, tall = {{1512, -600}, {1200, 1920}};
    CGSize sig = {1920, 480};
    Layout l = PlanLayout(&mac, 1, CGRectMake(1512, 0, 960, 720), CGSizeMake(640, 480), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointMake(1512, 0)), "right of the Mac, top edges level: %g,%g", l.desk.x, l.desk.y);
    l = PlanLayout(&mac, 1, CGRectMake(-960, 0, 960, 720), CGSizeMake(640, 480), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointMake(-640, 0)), "left of the Mac: %g,%g", l.desk.x, l.desk.y);
    l = PlanLayout(&mac, 1, CGRectMake(1512, 262, 960, 720), CGSizeMake(640, 480), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointMake(1512, 502)), "bottom edges level stay level: %g,%g", l.desk.x, l.desk.y);
    l = PlanLayout(&mac, 1, CGRectMake(300, -720, 960, 720), CGSizeMake(1280, 960), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointMake(300, -960)), "above, larger than before: %g,%g", l.desk.x, l.desk.y);
    l = PlanLayout(NULL, 0, CGRectMake(0, 0, 960, 720), CGSizeMake(640, 480), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointZero) && CGPointEqualToPoint(l.pvm, CGPointMake(640, 480)), "the PVM as the only display");

    l = PlanLayout(&mac, 1, mac, CGSizeMake(640, 480), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointMake(1512, 0)), "a PVM that mirrored the Mac goes to its right: %g,%g", l.desk.x, l.desk.y);

    // Whatever the arrangement: nothing overlaps, the desktop touches a neighbour, the PVM only corners.
    srandom(7);
    int bad = 0, edges = 0, N = 20000;
    NSArray<NSValue *> *desks = @[@(NSMakeSize(640, 480)), @(NSMakeSize(854, 480)), @(NSMakeSize(1280, 960))];
    for (int k = 0; k < N; k++) {
        CGRect r[3] = {mac};
        int n = 1;
        CGSize extra[3] = {{1200, 1920}, {960 + random() % 1600, 600 + random() % 900}, {960, 720}};
        CGRect home = CGRectZero;
        for (int e = 0; e < 3; e++) {                      // each new display goes against an old one
            CGRect c;
            BOOL free;
            do {
                CGRect o = r[random() % n];
                CGFloat slideX = o.origin.x - extra[e].width + 1 + random() % (long)(o.size.width + extra[e].width - 2);
                CGFloat slideY = o.origin.y - extra[e].height + 1 + random() % (long)(o.size.height + extra[e].height - 2);
                switch (random() % 4) {
                    case 0: c.origin = CGPointMake(CGRectGetMaxX(o), slideY); break;
                    case 1: c.origin = CGPointMake(o.origin.x - extra[e].width, slideY); break;
                    case 2: c.origin = CGPointMake(slideX, CGRectGetMaxY(o)); break;
                    default: c.origin = CGPointMake(slideX, o.origin.y - extra[e].height);
                }
                c.size = extra[e];
                free = YES;
                for (int i = 0; i < n; i++) free = free && !Overlaps(c, r[i]);
            } while (!free);
            if (e == 2) home = c; else r[n++] = c;
        }
        CGSize s = desks[random() % 3].sizeValue;
        Layout p = PlanLayout(r, n, home, s, sig);
        CGRect d = {p.desk, s}, v = {p.pvm, sig};
        CGFloat touch = 0, edge = SharedBorder(v, d);
        BOOL clash = Overlaps(d, v);
        for (int i = 0; i < n; i++) {
            clash = clash || Overlaps(d, r[i]) || Overlaps(v, r[i]);
            touch += SharedBorder(d, r[i]);
            edge += SharedBorder(v, r[i]);
        }
        if (clash || touch == 0) bad++;
        if (edge > 0) edges++;
    }
    (void)tall;
    Check(bad == 0, "%d random arrangements of three displays: %d with overlaps or gaps", N, bad);
    Check(edges == 0, "the covered PVM desktop shares an edge in %d of them", edges);
}

// ---------------------------------------------------------------- shader

static Renderer *gRenderer;
static id<MTLCommandQueue> gQueue;
typedef struct { int w, h; uint8_t *px; } Image;     // BGRA

static Image NewImage(int w, int h) { return (Image){w, h, calloc((size_t)w * h, 4)}; }
static uint8_t *At(Image m, int x, int y) { return m.px + ((size_t)y * m.w + x) * 4; }
static double Linear(double c) { c /= 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }

static Image Render(Image src, Uniforms u) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:src.w height:src.h mipmapped:NO];
    id<MTLTexture> a = [gRenderer.device newTextureWithDescriptor:d];
    [a replaceRegion:MTLRegionMake2D(0, 0, src.w, src.h) mipmapLevel:0 withBytes:src.px bytesPerRow:src.w * 4];
    Image out = NewImage(u.signal.x, u.signal.y);
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:out.w height:out.h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> b = [gRenderer.device newTextureWithDescriptor:d];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    [gRenderer encode:c from:a to:b uniforms:u];
    [c commit];
    [c waitUntilCompleted];
    [b getBytes:out.px bytesPerRow:out.w * 4 fromRegion:MTLRegionMake2D(0, 0, out.w, out.h) mipmapLevel:0];
    return out;
}

static void Save(Image m, NSString *path) {
    CGColorSpaceRef s = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(m.px, m.w, m.h, 8, m.w * 4, s, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGImageRef i = CGBitmapContextCreateImage(c);
    [[[[NSBitmapImageRep alloc] initWithCGImage:i] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
    CGImageRelease(i);
    CGContextRelease(c);
    CGColorSpaceRelease(s);
}

static Image Noise(int w, int h) {
    Image m = NewImage(w, h);
    for (size_t i = 0; i < (size_t)w * h * 4; i++) m.px[i] = i % 4 == 3 ? 255 : random() & 255;
    return m;
}

static Image Flat(int w, int h, uint8_t v) {
    Image m = NewImage(w, h);
    memset(m.px, v, (size_t)w * h * 4);
    return m;
}

// Grid of square cells with a circle, the picture used by eye on the PVM.
static Image GridPicture(int w, int h) {
    Image m = NewImage(w, h);
    CGColorSpaceRef s = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(m.px, w, h, 8, w * 4, s, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGContextSetRGBFillColor(c, 0, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w, h));
    CGContextSetRGBStrokeColor(c, 1, 1, 1, 1);
    double cell = h / 12.0;
    for (double x = fmod(w / 2.0, cell); x <= w; x += cell) CGContextStrokeRect(c, CGRectMake(floor(x) + 0.5, 0, 0.001, h));
    for (double y = 0; y <= h; y += cell) CGContextStrokeRect(c, CGRectMake(0, floor(y) + 0.5, w, 0.001));
    CGContextSetLineWidth(c, 2);
    CGContextStrokeEllipseInRect(c, CGRectInset(CGRectMake((w - h) / 2.0, 0, h, h), h * 0.05, h * 0.05));
    CGContextRelease(c);
    CGColorSpaceRelease(s);
    return m;
}

static void TestShader(NSString *out) {
    NSString *why = nil;
    gRenderer = [[Renderer alloc] initWithError:&why];
    Check(gRenderer != nil, "shader compiles %s", why.UTF8String ?: "");
    if (!gRenderer) return;
    gQueue = [gRenderer.device newCommandQueue];
    Adjust n = kNeutral;
    double tube = 4.0 / 3;

    struct { int w, h, sw, sh; } exact[] = {{640, 480, 1920, 480}, {720, 540, 1440, 1080}, {960, 720, 960, 720}, {854, 480, 854, 480}, {960, 720, 1920, 720}};
    for (int k = 0; k < 5; k++) {
        Image s = Noise(exact[k].w, exact[k].h);
        CGSize sig = {exact[k].sw, exact[k].sh}, desk = {s.w, s.h};
        Image r = Render(s, MakeUniforms(n, sig, desk, (double)s.w / s.h));
        int fx = r.w / s.w, fy = r.h / s.h, worst = 0;
        for (int y = 0; y < r.h; y++) for (int x = 0; x < r.w; x++) for (int c = 0; c < 3; c++)
            worst = MAX(worst, abs(At(r, x, y)[c] - At(s, x / fx, y / fy)[c]));
        Check(worst <= 1, "%dx%d on %dx%d: every pixel repeated %dx%d, largest error %d of 255", s.w, s.h, r.w, r.h, fx, fy, worst);
        free(s.px); free(r.px);
    }

    {   // two rows into one line, averaged as light
        Image s = Noise(1280, 960);
        Image r = Render(s, MakeUniforms(n, CGSizeMake(1280, 480), CGSizeMake(1280, 960), tube));
        double worst = 0;
        for (int y = 0; y < r.h; y++) for (int x = 0; x < r.w; x++) for (int c = 0; c < 3; c++)
            worst = fmax(worst, fabs(Linear(At(r, x, y)[c]) - (Linear(At(s, x, 2 * y)[c]) + Linear(At(s, x, 2 * y + 1)[c])) / 2));
        Check(worst < 0.006, "1280x960 on 480 lines: mean light of two rows, largest error %.4f", worst);
        free(s.px); free(r.px);
    }

    struct { int lines, look, per; } looks[] = {{720, 240, 3}, {720, 360, 2}, {480, 240, 2}, {480, 360, 0}, {720, 480, 0}};
    for (int k = 0; k < 5; k++) Check(LinesPerRow(looks[k].lines, looks[k].look) == looks[k].per, "%d-line look on %d lines: %d lines per row", looks[k].look, looks[k].lines, looks[k].per);

    for (int k = 0; k < 6; k++) {   // evenly dark at every height, all the way down
        float heights[] = {1, 0.97f, 0.9f, 1, 0.97f, 0.713f};
        int lines = k < 3 ? 720 : 480;
        Adjust a = n;
        a.look = 240;
        a.dark = 1;
        a.height = heights[k];
        a.y = k == 2 ? 11 : 0;
        Image s = Flat(640, 480, 200), r = Render(s, MakeUniforms(a, CGSizeMake(960, lines), CGSizeMake(640, 480), tube));
        int per = LinesPerRow(lines, 240), first = -1, last = -1, wrong = 0;
        for (int y = 0; y < r.h; y++) if (At(r, 480, y)[1] > 100) { if (first < 0) first = y; last = y; }
        for (int y = first; y <= last; y++) {
            int want = (y - first) % per == per - 1 ? 0 : 200;
            if (abs(At(r, 480, y)[1] - want) > 1) wrong++;
        }
        int rows = (last - first + 2) / per;
        Check(wrong == 0 && abs(rows - (int)lround(240 * heights[k])) <= 0, "240-line look, %d lines, height %.1f%%: %d rows from line %d, %d uneven lines", lines, heights[k] * 100, rows, first, wrong);
        free(s.px); free(r.px);
    }

    {   // red moved one line down and two pixels right at every point, blue two lines up
        Adjust a = n;
        for (int i = 0; i < 9; i++) { a.conv[0][i][0] = 1; a.conv[0][i][1] = 1.5; a.conv[1][i][1] = -3; }
        Image s = Noise(640, 480), r = Render(s, MakeUniforms(a, CGSizeMake(1920, 480), CGSizeMake(640, 480), tube));
        int worst = 0;
        for (int y = 2; y < 476; y++) for (int x = 2; x < 1920; x++) {
            worst = MAX(worst, abs(At(r, x, y)[2] - At(s, (x - 2) / 3, y - 1)[2]));
            worst = MAX(worst, abs(At(r, x, y)[1] - At(s, x / 3, y)[1]));
            worst = MAX(worst, abs(At(r, x, y)[0] - At(s, x / 3, y + 2)[0]));
        }
        Check(worst <= 2, "convergence: red and blue move, green stays, largest error %d of 255", worst);
        free(s.px); free(r.px);
    }

    {   // only the top right corner, with scanlines that must follow
        Adjust a = n;
        a.conv[0][2][1] = 1.4f;
        a.look = 240;
        Image s = Flat(960, 720, 255), r = Render(s, MakeUniforms(a, CGSizeMake(960, 720), CGSizeMake(960, 720), tube));
        int left = 0;
        for (int y = 0; y < 720; y++) left = MAX(left, abs(At(r, 200, y)[2] - At(r, 200, y)[1]));
        int corner = 0;
        for (int y = 0; y < 60; y++) corner = MAX(corner, abs(At(r, 950, y)[2] - At(r, 950, y)[1]));
        Check(left == 0 && corner > 50, "one corner: untouched on the left (%d), moved in the corner (%d)", left, corner);
        free(s.px); free(r.px);
    }

    {   // width at the top and in the middle
        Adjust a = n;
        a.top = 0.05f;
        Image s = Flat(960, 720, 255), r = Render(s, MakeUniforms(a, CGSizeMake(960, 720), CGSizeMake(960, 720), tube));
        int w[3], ys[3] = {0, 360, 719};
        for (int k = 0; k < 3; k++) { w[k] = 0; for (int x = 0; x < 960; x++) w[k] += At(r, x, ys[k])[1] > 187; }
        Check(abs(w[0] - 912) <= 2 && w[1] == 960 && w[2] == 960, "top 5%% narrower: %d, %d, %d pixels at top, middle, bottom", w[0], w[1], w[2]);
        free(s.px); free(r.px);
    }

    {   // a circle on the desktop is one on the tube: 1920 pixels across are 4/3 of 480 lines
        struct { int w, h, sw, sh; double aspect; } c[] = {{640, 480, 1920, 480, tube}, {720, 540, 1440, 480, tube}, {1024, 768, 1360, 480, tube}, {854, 480, 1920, 480, 16.0 / 9}, {854, 480, 1920, 480, tube}, {640, 480, 960, 720, tube}, {960, 540, 1280, 720, tube}};
        for (int k = 0; k < 7; k++) {
            Image s = NewImage(c[k].w, c[k].h);
            double r0 = c[k].h * 0.4;
            for (int y = 0; y < s.h; y++) for (int x = 0; x < s.w; x++) {
                double q = hypot(x + 0.5 - s.w / 2.0, y + 0.5 - s.h / 2.0);
                memset(At(s, x, y), q < r0 ? 255 : 0, 4);
            }
            Image r = Render(s, MakeUniforms(n, CGSizeMake(c[k].sw, c[k].sh), CGSizeMake(s.w, s.h), c[k].aspect));
            double across = 0, down = 0;
            for (int x = 0; x < r.w; x++) across += Linear(At(r, x, r.h / 2)[1]);
            for (int y = 0; y < r.h; y++) down += Linear(At(r, r.w / 2, y)[1]);
            double ratio = (across / r.w * c[k].aspect) / (down / r.h);
            Check(fabs(ratio - 1) < 0.01, "circle from %dx%d on %dx%d, %s tube: width/height %.4f", s.w, s.h, r.w, r.h, c[k].aspect > 1.5 ? "16:9" : "4:3", ratio);
            free(s.px); free(r.px);
        }
    }

    {   // pictures to look at
        Image s = GridPicture(640, 480);
        Save(Render(s, MakeUniforms(n, CGSizeMake(1920, 480), CGSizeMake(640, 480), tube)), [out stringByAppendingPathComponent:@"render-480p.png"]);
        Adjust a = n;
        a.look = 240;
        a.dark = 0.8f;
        a.height = 0.95f;
        a.top = 0.04f;
        a.conv[0][2][1] = 4;
        a.conv[1][2][0] = -4;
        Save(Render(s, MakeUniforms(a, CGSizeMake(960, 720), CGSizeMake(640, 480), tube)), [out stringByAppendingPathComponent:@"render-720p-240.png"]);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *out = argc > 1 ? @(argv[1]) : NSTemporaryDirectory();
        Adjust a = kNeutral;
        a.top = 0.03f;
        a.conv[1][7][1] = -0.4f;
        a.look = 360;
        a.gain[2] = 0.9f;
        Adjust b = AdjustFromDictionary(AdjustToDictionary(a));
        Check(memcmp(&a, &b, sizeof a) == 0, "settings survive being saved");
        Adjust c = AdjustFromDictionary(@{@"height": @"tall", @"width": @9, @"conv": @[@1]});
        Check(c.height == 1 && c.width == 2 && c.conv[0][0][0] == 0, "nonsense in the settings is ignored or limited");
        TestLayout();
        TestShader(out);
        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
