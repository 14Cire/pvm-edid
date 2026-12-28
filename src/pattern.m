#import "pattern.h"

NSArray<NSArray<NSString *> *> *PatternList(void) {
    return @[@[@"可见边框", @"v"], @[@"网格 + 圆", @"9"], @[@"汇聚网格", @"c"], @[@"PLUGE", @"p"], @[@"灰阶", @"7"], @[@"彩条", @"6"],
             @[@"全白", @"1"], @[@"红", @"r"], @[@"绿", @"g"], @[@"蓝", @"b"], @[@"钳位", @"k"]];
}

BOOL PatternIsFrame(NSString *key) { return [key isEqual:@"v"]; }
BOOL PatternIsClamp(NSString *key) { return [key isEqual:@"k"]; }

// Device colours: the numbers go out as they are.
static void Fill(CGContextRef c, double x, double y, double w, double h, int r, int g, int b) {
    CGContextSetRGBFillColor(c, r / 255.0, g / 255.0, b / 255.0, 1);
    CGContextFillRect(c, CGRectMake(x, y, w, h));
}

static void Frame(CGContextRef c, double w, double h, double thick) {
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGRect sides[4] = {{{0, 0}, {w, thick}}, {{0, h - thick}, {w, thick}}, {{0, 0}, {thick, h}}, {{w - thick, 0}, {thick, h}}};
    CGContextFillRects(c, sides, 4);
}

// Square cells, lined up with the middle of the picture.
static void Lines(CGContextRef c, double w, double h, int rows, double thick) {
    double cell = h / rows;
    for (double x = fmod(w / 2, cell); x <= w; x += cell) Fill(c, MIN(round(x), w - thick), 0, thick, h, 255, 255, 255);
    for (int i = 0; i <= rows; i++) Fill(c, 0, MIN(round(i * cell), h - thick), w, thick, 255, 255, 255);
}

static void Say(NSString *text, double x, double y, double size, NSColor *colour) {   // centred on x, y
    NSDictionary *a = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightMedium], NSForegroundColorAttributeName: colour};
    NSSize s = [text sizeWithAttributes:a];
    [text drawAtPoint:NSMakePoint(x - s.width / 2, y - s.height / 2) withAttributes:a];
}

// The context is flipped: y points down.
static void Draw(CGContextRef c, NSString *key, PatternSpace s) {
    double w = s.size.width, h = s.size.height;
    BOOL tiny = h < 200;                       // a thumbnail: fewer and thicker lines
    int rows = tiny ? 4 : 12;
    double cell = h / rows, thick = tiny ? 2 : 1;
    unichar k = key.length ? [key characterAtIndex:0] : '1';
    Fill(c, 0, 0, w, h, 0, 0, 0);
    switch (k) {
        case '1': Fill(c, 0, 0, w, h, 255, 255, 255); break;
        case 'r': Fill(c, 0, 0, w, h, 255, 0, 0); break;
        case 'g': Fill(c, 0, 0, w, h, 0, 255, 0); break;
        case 'b': Fill(c, 0, 0, w, h, 0, 0, 255); break;
        case '6': {
            static const int bar[8][3] = {{191, 191, 191}, {191, 191, 0}, {0, 191, 191}, {0, 191, 0}, {191, 0, 191}, {191, 0, 0}, {0, 0, 191}, {0, 0, 0}};
            for (int i = 0; i < 8; i++) Fill(c, floor(i * w / 8), 0, ceil(w / 8), h, bar[i][0], bar[i][1], bar[i][2]);
            break;
        }
        case '7':
            for (int i = 0; i < 11; i++) { int v = (int)lround(i * 25.5); Fill(c, floor(i * w / 11), 0, ceil(w / 11), h, v, v, v); }
            break;
        case 'p': {   // black level: 16 all over, bars a little below and above it, then four greys
            int greys[4] = {235, 180, 125, 70};
            Fill(c, 0, 0, w, h, 16, 16, 16);
            Fill(c, w * 0.1, h * 0.1, w * 0.1, h * 0.8, 7, 7, 7);
            Fill(c, w * 0.3, h * 0.1, w * 0.1, h * 0.8, 25, 25, 25);
            for (int i = 0; i < 4; i++) Fill(c, w * 0.5, h * (0.1 + 0.2 * i), w * 0.4, h * 0.2, greys[i], greys[i], greys[i]);
            break;
        }
        case 'c':
            Lines(c, w, h, rows, thick);
            Frame(c, w, h, thick);
            for (double x = fmod(w / 2, cell) + cell / 2; x < w; x += cell)
                for (int i = 0; i < rows; i++) Fill(c, round(x) - thick, round((i + 0.5) * cell) - thick, 2 * thick, 2 * thick, 255, 255, 255);
            break;
        case 'v':     // the very edge of the desktop
            Frame(c, w, h, MAX(2, round(h / 160)));
            Fill(c, round(w / 2), h * 0.06, 1, h * 0.88, 90, 90, 90);
            Fill(c, h * 0.06, round(h / 2), w - h * 0.12, 1, 90, 90, 90);
            if (s.visW <= 0) break;
            Fill(c, w / 2 - h * 0.36, h * 0.38, h * 0.72, h * 0.24, 0, 0, 0);
            Say([NSString stringWithFormat:@"宽 %.1f%%　高 %.1f%%", s.visW * 100, s.visH * 100], w / 2, h * 0.455, h / 22, NSColor.whiteColor);
            if (s.desk.width > 0) Say([NSString stringWithFormat:@"桌面 %d×%d", (int)s.desk.width, (int)s.desk.height], w / 2, h * 0.545, h / 22, NSColor.lightGrayColor);
            break;
        case 'k': {   // white that starts, or ends, a little further in on each band
            static const double t[6] = {0, 0.25, 0.5, 1, 1.5, 2};
            double us = w / (s.lineTime > 0 ? s.lineTime : 10), band = h / 12, far = 2.6 * us;
            for (int i = 0; i < 12; i++) {
                BOOL right = i >= 6;
                double off = t[i % 6] * us, y = round(i * band), tall = round(band) - 2;
                double x0 = right ? far : off, x1 = right ? w - off : w - far;
                Fill(c, round(x0), y, round(x1) - round(x0), tall, 255, 255, 255);
                if (s.lineTime > 0) Say([NSString stringWithFormat:@"%@ %.2f 微秒", right ? @"右" : @"左", t[i % 6]], w / 2, y + tall / 2, h / 28, NSColor.blackColor);
            }
            break;
        }
        default:
            Lines(c, w, h, rows, thick);
            Frame(c, w, h, 2);
            CGContextSetRGBStrokeColor(c, 1, 1, 1, 1);
            CGContextSetLineWidth(c, 2);
            CGContextStrokeEllipseInRect(c, CGRectMake(w / 2 - h * 0.45, h * 0.05, h * 0.9, h * 0.9));
    }
}

// `pixels` may be NULL. `margin`: share of the size left blue on each side, for a thumbnail of the frame.
static CGContextRef CreateDrawing(void *pixels, size_t w, size_t h, size_t stride, NSString *key, PatternSpace s, double margin) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(pixels, w, h, 8, stride, rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    if (!c) return NULL;
    CGContextTranslateCTM(c, 0, h);
    CGContextScaleCTM(c, w / s.size.width, -(double)h / s.size.height);
    if (margin > 0) {
        Fill(c, 0, 0, s.size.width, s.size.height, 0, 0, 200);
        CGContextTranslateCTM(c, margin * s.size.width, margin * s.size.height);
        CGContextScaleCTM(c, 1 - 2 * margin, 1 - 2 * margin);
    }
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
    Draw(c, key, s);
    [NSGraphicsContext restoreGraphicsState];
    return c;
}

CVPixelBufferRef CreatePattern(NSString *key, PatternSpace s) {
    CVPixelBufferRef b = NULL;
    NSDictionary *a = @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}, (id)kCVPixelBufferMetalCompatibilityKey: @YES};
    if (CVPixelBufferCreate(NULL, (size_t)s.size.width, (size_t)s.size.height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)a, &b) != kCVReturnSuccess) return NULL;
    CVPixelBufferLockBaseAddress(b, 0);
    CGContextRelease(CreateDrawing(CVPixelBufferGetBaseAddress(b), CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), CVPixelBufferGetBytesPerRow(b), key, s, 0));
    CVPixelBufferUnlockBaseAddress(b, 0);
    return b;
}

NSImage *PatternThumbnail(NSString *key, NSSize size) {
    CGSize twice = {size.width * 2, size.height * 2};
    CGContextRef c = CreateDrawing(NULL, (size_t)twice.width, (size_t)twice.height, 0, key, (PatternSpace){.size = twice}, PatternIsFrame(key) ? 0.12 : 0);
    CGImageRef i = c ? CGBitmapContextCreateImage(c) : NULL;
    NSImage *image = i ? [[NSImage alloc] initWithCGImage:i size:size] : nil;
    CGImageRelease(i);
    CGContextRelease(c);
    return image;
}
