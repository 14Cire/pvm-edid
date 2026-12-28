// Checks the arithmetic and the shader without touching any display. Run by tests/run.sh.
//   selftest <output folder>
//   selftest timing <EDID file> <width> <lines>    prints the line timing in that file
#import <Cocoa/Cocoa.h>
#import "../src/layout.h"
#import "../src/pattern.h"
#import "../src/picture.h"
#import "../src/pvm.h"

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
    Check(CGPointEqualToPoint(l.desk, CGPointZero) && CGPointEqualToPoint(l.pvm, CGPointMake(640, -480)), "the PVM as the only display");

    l = PlanLayout(&mac, 1, mac, CGSizeMake(640, 480), sig);
    Check(CGPointEqualToPoint(l.desk, CGPointMake(1512, 0)), "a PVM that mirrored the Mac goes to its right: %g,%g", l.desk.x, l.desk.y);

    // Whatever the arrangement: nothing overlaps, the desktop touches a neighbour, the PVM only corners.
    srandom(7);
    int bad = 0, edges = 0, behind = 0, N = 20000;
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
        if (CGRectGetMaxX(v) > CGRectGetMinX(d) && CGRectGetMaxY(v) > CGRectGetMinY(d)) behind++;
        if (edge > 0) edges++;
    }
    (void)tall;
    Check(bad == 0, "%d random arrangements of three displays: %d with overlaps or gaps", N, bad);
    Check(edges == 0, "the covered PVM desktop shares an edge in %d of them", edges);
    Check(behind < N / 20, "and lies below and to the right of the desktop in %d", behind);
}

// ---------------------------------------------------------------- line timing

static void TestTiming(NSData *edid) {
    static const int modes[][2] = {{1280, 720}, {960, 720}, {1024, 720}, {1360, 480}, {1440, 480}, {1920, 480}, {1920, 576}, {2880, 240}, {2880, 288}};
    struct { double later, sync; } tries[] = {{0.5, 0}, {-0.8, 0}, {0, 1.2}, {0.4, 1.0}, {9, 0}, {-9, 9}, {0, 0.1}, {1, 9}};
    int others = 0, length = 0, sums = 0, bounds = 0, off = 0;
    for (int k = 0; k < 8; k++) {
        NSData *d = Retime(edid, 480, tries[k].later, tries[k].sync);
        for (int b = 0; b < 2; b++) { uint8_t s = 0; for (int i = 0; i < 128; i++) s += ((const uint8_t *)d.bytes)[b * 128 + i]; sums += s != 0; }
        for (int m = 0; m < 9; m++) {
            LineTiming a = TimingOf(edid, modes[m][0], modes[m][1]), t = TimingOf(d, modes[m][0], modes[m][1]);
            if (a.clock == 0) { others++; continue; }
            if (modes[m][1] != 480) { others += memcmp(&a, &t, sizeof a) != 0; continue; }
            length += fabs(a.front + a.sync + a.back - t.front - t.sync - t.back) > 1e-9 || a.active != t.active || a.clock != t.clock;
            bounds += t.front < 0.13 || t.back < 0.58 || t.sync < 0.38;
            if (k < 4) off += fabs(a.front - tries[k].later - t.front) > 0.01 || fabs((tries[k].sync ?: a.sync) - t.sync) > 0.01;
        }
    }
    Check(others == 0, "new timing for 480 lines: %d other modes missing or changed", others);
    Check(length == 0, "the length of a line stays, %d exceptions", length);
    Check(off == 0, "porches and sync are what was asked for, %d exceptions", off);
    Check(bounds == 0, "and stay within limits, %d exceptions", bounds);
    Check(sums == 0, "%d wrong checksums", sums);
    Check(Retime(edid, 480, 0, 0) == edid, "nothing asked for, nothing changed");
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

// A test pattern of the app.
static Image Drawn(NSString *key, PatternSpace s) {
    CVPixelBufferRef b = CreatePattern(key, s);
    Image m = NewImage((int)CVPixelBufferGetWidth(b), (int)CVPixelBufferGetHeight(b));
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    for (int y = 0; y < m.h; y++) memcpy(At(m, 0, y), (uint8_t *)CVPixelBufferGetBaseAddress(b) + y * CVPixelBufferGetBytesPerRow(b), m.w * 4);
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferRelease(b);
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

    struct { double w, h; double aspect; float visW, visH; double cw, ch; } cuts[] = {
        {640, 480, tube, 1, 1, 640, 480}, {640, 480, tube, 0.92f, 0.94f, 588, 450}, {960, 720, tube, 0.95f, 0.9f, 912, 648},
        {854, 480, 16.0 / 9, 1, 1, 854, 480}, {854, 480, tube, 0.92f, 0.94f, 784, 480}, {640, 480, 16.0 / 9, 0.92f, 0.94f, 640, 450}};
    for (int k = 0; k < 6; k++) {
        Adjust a = n;
        a.visW = cuts[k].visW;
        a.visH = cuts[k].visH;
        CGSize v = VisibleSize(CGSizeMake(cuts[k].w, cuts[k].h), cuts[k].aspect, a);
        Check(v.width == cuts[k].cw && v.height == cuts[k].ch, "%gx%g on a %s tube that shows %g x %g %%: %gx%g", cuts[k].w, cuts[k].h,
              cuts[k].aspect > 1.5 ? "16:9" : "4:3", cuts[k].visW * 100, cuts[k].visH * 100, v.width, v.height);
    }

    {   // a cut desktop keeps its pixels: whole ones on whole lines, blue around them if asked for
        struct { int w, h, sw, sh; float visW, visH, x, y; } c[] = {{640, 480, 1920, 480, 0.92f, 0.94f, 5, -4}, {960, 720, 960, 720, 0.913f, 0.937f, -7.3f, 3.4f}, {720, 540, 1440, 1080, 0.88f, 0.97f, 0, 0}};
        for (int k = 0; k < 3; k++) {
            Adjust a = n;
            a.visW = c[k].visW; a.visH = c[k].visH; a.x = c[k].x; a.y = c[k].y;
            CGSize base = {c[k].w, c[k].h}, sig = {c[k].sw, c[k].sh}, v = VisibleSize(base, tube, a);
            Uniforms u = MakeUniforms(a, sig, base, tube);
            u.outside = 1;
            CGRect f = PictureFrame(u);
            Image s = Noise(v.width, v.height), r = Render(s, u);
            int fx = c[k].sw / c[k].w, fy = c[k].sh / c[k].h, x0 = (int)lround(f.origin.x), y0 = (int)lround(f.origin.y), worst = 0, spill = 0;
            for (int y = 0; y < r.h; y++) for (int x = 0; x < r.w; x++) {
                BOOL in = x >= x0 && x < x0 + s.w * fx && y >= y0 && y < y0 + s.h * fy;
                static const uint8_t blue[3] = {255, 0, 0};
                const uint8_t *want = in ? At(s, (x - x0) / fx, (y - y0) / fy) : blue;
                for (int i = 0; i < 3; i++) { int d = abs(At(r, x, y)[i] - want[i]); if (in) worst = MAX(worst, d); else spill = MAX(spill, d); }
            }
            Check(worst <= 1 && spill <= 1 && f.size.width == s.w * fx, "%dx%d cut to %dx%d on %dx%d: starts at %d,%d, largest error %d inside, %d outside", c[k].w, c[k].h, s.w, s.h, r.w, r.h, x0, y0, worst, spill);
            free(s.px); free(r.px);
        }
    }

    {   // black strips
        Adjust a = n;
        a.left = 0.02f;
        a.right = 0.03f;
        Image s = Flat(640, 480, 255), r = Render(s, MakeUniforms(a, CGSizeMake(1920, 480), CGSizeMake(640, 480), tube));
        int l = 0, e = 0;
        while (l < 1920 && At(r, l, 200)[1] == 0) l++;
        while (e < 1920 && At(r, 1919 - e, 200)[1] == 0) e++;
        Check(l == 38 && e == 58, "2 and 3 %% of the line kept black: %d and %d pixels of 1920", l, e);
        free(s.px); free(r.px);
    }

    {   // the frame pattern ends where the desktop does, with the geometry in use
        Adjust a = n;
        a.visW = 0.93f; a.visH = 0.95f; a.x = 6; a.y = 2; a.top = 0.02f; a.angle = 0.01f;
        CGSize sig = {1920, 480}, base = {640, 480}, v = VisibleSize(base, tube, a);
        Uniforms u = MakeUniforms(a, sig, base, tube);
        u.outside = 0.6f;
        Image r = Render(Drawn(@"v", (PatternSpace){.size = v, .visW = a.visW, .visH = a.visH, .desk = v}), u), w = Render(Flat(v.width, v.height, 255), u);
        int differ = 0, edge = 0;
        for (int y = 0; y < r.h; y++) {
            int x[2][2] = {{-1, -1}, {-1, -1}};
            for (int k = 0; k < 2; k++) for (int i = 0; i < r.w; i++) if (At(k ? w : r, i, y)[2] > 100) { if (x[k][0] < 0) x[k][0] = i; x[k][1] = i; }
            differ += x[0][0] != x[1][0] || x[0][1] != x[1][1];
            edge += x[0][0] >= 0;
        }
        Check(differ == 0 && edge == (int)v.height, "frame pattern: %d lines, on %d of them it ends elsewhere than the desktop", edge, differ);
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
        Image s = Drawn(@"9", (PatternSpace){.size = {640, 480}});
        Save(Render(s, MakeUniforms(n, CGSizeMake(1920, 480), CGSizeMake(640, 480), tube)), [out stringByAppendingPathComponent:@"render-480p.png"]);
        Adjust a = n;
        a.look = 240;
        a.dark = 0.8f;
        a.height = 0.95f;
        a.top = 0.04f;
        a.conv[0][2][1] = 4;
        a.conv[1][2][0] = -4;
        Save(Render(s, MakeUniforms(a, CGSizeMake(960, 720), CGSizeMake(640, 480), tube)), [out stringByAppendingPathComponent:@"render-720p-240.png"]);
        for (NSArray *p in PatternList()) Save(Drawn(p[1], (PatternSpace){.size = {588, 450}, .lineTime = 25.42, .visW = 0.92, .visH = 0.94, .desk = {588, 450}}),
                                               [out stringByAppendingFormat:@"/pattern-%@.png", p[1]]);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 5 && !strcmp(argv[1], "timing")) {
            LineTiming t = TimingOf([NSData dataWithContentsOfFile:@(argv[2])], atoi(argv[3]), atoi(argv[4]));
            printf("front porch %.2f, sync %.2f, back porch %.2f\n", t.front, t.sync, t.back);
            return t.clock == 0;
        }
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
        a.visW = 0.9f; a.x = 3; a.left = 0.01f;
        b = WithPlacementOf(kNeutral, a);
        Check(b.visW == 0.9f && b.x == 3 && b.left == 0.01f && b.top == 0 && b.look == 0, "a preset leaves the visible range alone");
        TestLayout();
        TestTiming(LoadEDID(@"PVM-D14L5J_v3.bin"));
        TestShader(out);
        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
