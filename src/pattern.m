#import "pattern.h"
#import "picture.h"

@interface PatternView : NSView
@property (nonatomic, copy) NSString *key;
@end

@implementation PatternView

- (BOOL)isFlipped { return YES; }
- (void)setKey:(NSString *)key { _key = [key copy]; self.needsDisplay = YES; }

// Device colours: the numbers go out as they are.
static void Fill(CGContextRef c, double x, double y, double w, double h, int r, int g, int b) {
    CGContextSetRGBFillColor(c, r / 255.0, g / 255.0, b / 255.0, 1);
    CGContextFillRect(c, CGRectMake(x, y, w, h));
}

// Square cells, twelve rows of them, lined up with the middle of the picture.
static void Lines(CGContextRef c, double w, double h) {
    double cell = h / 12;
    for (double x = fmod(w / 2, cell); x <= w; x += cell) Fill(c, MIN(round(x), w - 1), 0, 1, h, 255, 255, 255);
    for (int i = 0; i <= 12; i++) Fill(c, 0, MIN(round(i * cell), h - 1), w, 1, 255, 255, 255);
}

- (void)drawRect:(NSRect)dirty {
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    double w = self.bounds.size.width, h = self.bounds.size.height, cell = h / 12;
    unichar k = self.key.length ? [self.key characterAtIndex:0] : '1';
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
            Lines(c, w, h);
            Fill(c, 0, 0, 1, h, 255, 255, 255);
            Fill(c, w - 1, 0, 1, h, 255, 255, 255);
            for (double x = fmod(w / 2, cell) + cell / 2; x < w; x += cell)
                for (int i = 0; i < 12; i++) Fill(c, round(x) - 1, round((i + 0.5) * cell) - 1, 2, 2, 255, 255, 255);
            break;
        default:
            Lines(c, w, h);
            CGContextSetRGBStrokeColor(c, 1, 1, 1, 1);
            CGContextSetLineWidth(c, 2);
            CGContextStrokeRect(c, CGRectMake(1, 1, w - 2, h - 2));
            CGContextStrokeEllipseInRect(c, CGRectMake(w / 2 - h * 0.45, h * 0.05, h * 0.9, h * 0.9));
    }
}
@end

@interface KeyWindow : NSWindow
@property (copy) void (^step)(int by);
@end

@implementation KeyWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)keyDown:(NSEvent *)e {
    unichar k = e.charactersIgnoringModifiers.length ? [e.charactersIgnoringModifiers characterAtIndex:0] : 0;
    if (k == 27) [self orderOut:nil];
    else if (k == NSRightArrowFunctionKey || k == NSDownArrowFunctionKey || k == ' ') self.step(1);
    else if (k == NSLeftArrowFunctionKey || k == NSUpArrowFunctionKey) self.step(-1);
}
@end

@implementation PatternWindow {
    KeyWindow *_window;
    PatternView *_view;
}

+ (NSArray<NSArray<NSString *> *> *)patterns {
    return @[@[@"网格 + 圆", @"9"], @[@"汇聚网格", @"c"], @[@"PLUGE + 灰阶块", @"p"], @[@"75% 彩条", @"6"], @[@"灰阶", @"7"],
             @[@"全白", @"1"], @[@"纯红", @"r"], @[@"纯绿", @"g"], @[@"纯蓝", @"b"]];
}

- (void)step:(int)by {
    NSArray *all = PatternWindow.patterns;
    NSInteger n = all.count;
    for (NSInteger i = 0; i < n; i++) {
        if (![all[i][1] isEqual:_view.key]) continue;
        _view.key = all[(i + by + n) % n][1];
        return;
    }
}

- (void)show:(NSString *)key on:(CGDirectDisplayID)d {
    if (!_window) {
        _window = [[KeyWindow alloc] initWithContentRect:NSMakeRect(0, 0, 16, 16) styleMask:NSWindowStyleMaskBorderless
                                                 backing:NSBackingStoreBuffered defer:NO];
        _window.releasedWhenClosed = NO;
        _window.level = NSPopUpMenuWindowLevel;      // over the menu bar of that display
        _window.backgroundColor = NSColor.blackColor;
        _window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        _view = [PatternView new];
        _window.contentView = _view;
        __weak PatternWindow *me = self;
        _window.step = ^(int by) { [me step:by]; };
    }
    _view.key = key;
    [_window setFrame:WindowFrameForDisplay(d) display:YES];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

- (void)close { [_window orderOut:nil]; _window = nil; _view = nil; }
@end
