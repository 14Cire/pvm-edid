#import "panel.h"

typedef float *(^Slot)(Adjust *a);         // where a row keeps its value

@interface Row : NSObject
@property (copy) Slot slot;
@property NSSlider *slider;
@property NSTextField *field;
@property double scale;                    // shown = stored × scale
@property int decimals;
@property BOOL needsDesk;
@end
@implementation Row
@end

@interface AdjustPanel () <NSTabViewDelegate>
@end

@implementation AdjustPanel {
    NSPanel *_window;
    NSTabView *_tabs;
    NSMutableArray<Row *> *_rows;
    NSMutableArray<NSButton *> *_points;
    NSSegmentedControl *_colour, *_look;
    NSTextField *_hint;
    Adjust _a;
    BOOL _desk;
    int _lines, _point;
}

static NSTextField *Label(NSString *s) {
    NSTextField *t = [NSTextField labelWithString:s];
    t.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
    return t;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _a = kNeutral;
    _rows = [NSMutableArray array];
    _points = [NSMutableArray array];
    _point = 2;                            // top right
    return self;
}

// ---------------------------------------------------------------- building

- (NSArray<NSView *> *)row:(NSString *)name from:(double)lo to:(double)hi scale:(double)scale unit:(NSString *)unit
                  decimals:(int)decimals desk:(BOOL)needsDesk slot:(Slot)slot {
    Row *r = [Row new];
    r.slot = slot;
    r.scale = scale;
    r.decimals = decimals;
    r.needsDesk = needsDesk;
    r.slider = [NSSlider sliderWithValue:0 minValue:lo maxValue:hi target:self action:@selector(slid:)];
    r.slider.continuous = YES;
    r.slider.tag = _rows.count;
    r.slider.accessibilityLabel = name;
    r.field = [NSTextField textFieldWithString:@""];
    r.field.alignment = NSTextAlignmentRight;
    r.field.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
    r.field.target = self;
    r.field.action = @selector(typed:);
    r.field.tag = _rows.count;
    r.field.accessibilityLabel = name;
    [_rows addObject:r];
    return @[Label(name), r.slider, r.field, Label(unit)];
}

static NSGridView *Grid(NSArray<NSArray<NSView *> *> *rows) {
    NSGridView *g = [NSGridView gridViewWithViews:rows];
    g.rowSpacing = 9;
    g.columnSpacing = 8;
    g.rowAlignment = NSGridRowAlignmentFirstBaseline;
    CGFloat widths[4] = {64, 200, 60, 20};
    for (int i = 0; i < 4; i++) [g columnAtIndex:i].width = widths[i];
    [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    [g columnAtIndex:1].xPlacement = [g columnAtIndex:2].xPlacement = NSGridCellPlacementFill;
    return g;
}

static NSView *Stack(NSArray<NSView *> *views) {
    NSStackView *s = [NSStackView stackViewWithViews:views];
    s.orientation = NSUserInterfaceLayoutOrientationVertical;
    s.alignment = NSLayoutAttributeLeading;
    s.spacing = 12;
    s.edgeInsets = NSEdgeInsetsMake(14, 14, 14, 14);
    return s;
}

- (void)page:(NSString *)title views:(NSArray<NSView *> *)views {
    NSTabViewItem *t = [[NSTabViewItem alloc] initWithIdentifier:title];
    t.label = title;
    NSView *s = Stack(views), *box = [NSView new];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor constraintEqualToAnchor:box.topAnchor], [s.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [s.trailingAnchor constraintLessThanOrEqualToAnchor:box.trailingAnchor], [s.bottomAnchor constraintLessThanOrEqualToAnchor:box.bottomAnchor]]];
    t.view = box;
    [_tabs addTabViewItem:t];
}

#define SLOT(field) ^float *(Adjust *a) { return &a->field; }

- (void)build {
    _tabs = [NSTabView new];

    _look = [NSSegmentedControl segmentedControlWithLabels:@[@"关", @"240 线", @"360 线"] trackingMode:NSSegmentSwitchTrackingSelectOne
                                                    target:self action:@selector(pickedLook:)];
    NSGridView *size = Grid(@[
        [self row:@"高度" from:50 to:120 scale:100 unit:@"%" decimals:1 desk:YES slot:SLOT(height)],
        [self row:@"宽度" from:50 to:120 scale:100 unit:@"%" decimals:1 desk:YES slot:SLOT(width)],
        [self row:@"上下" from:-60 to:60 scale:1 unit:@"点" decimals:1 desk:YES slot:SLOT(y)],
        [self row:@"左右" from:-80 to:80 scale:1 unit:@"点" decimals:1 desk:YES slot:SLOT(x)],
        @[Label(@"扫描线"), _look, NSGridCell.emptyContentView, NSGridCell.emptyContentView],
        [self row:@"暗线深浅" from:0 to:100 scale:100 unit:@"%" decimals:0 desk:NO slot:SLOT(dark)]]);
    [size cellForView:_look].xPlacement = NSGridCellPlacementLeading;
    [self page:@"画面" views:@[size]];

    NSView *shape = Grid(@[
        [self row:@"顶部收窄" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(top)],
        [self row:@"底部收窄" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(bottom)],
        [self row:@"梯形" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(trapezoid)],
        [self row:@"枕形" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(pin)],
        [self row:@"倾斜" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(angle)],
        [self row:@"弓形" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(bow)]]);
    [self page:@"几何" views:@[shape]];

    NSArray *names = @[@"左上", @"上", @"右上", @"左", @"中", @"右", @"左下", @"下", @"右下"];
    NSMutableArray *lines = [NSMutableArray array];
    for (int y = 0; y < 3; y++) {
        NSMutableArray *line = [NSMutableArray array];
        for (int x = 0; x < 3; x++) {
            NSButton *b = [NSButton buttonWithTitle:names[y * 3 + x] target:self action:@selector(pickedPoint:)];
            b.buttonType = NSButtonTypePushOnPushOff;
            b.tag = y * 3 + x;
            [_points addObject:b];
            [line addObject:b];
        }
        [lines addObject:line];
    }
    NSGridView *points = [NSGridView gridViewWithViews:lines];
    points.rowSpacing = 4;
    points.columnSpacing = 4;
    for (int x = 0; x < 3; x++) {
        [points columnAtIndex:x].width = 66;
        [points columnAtIndex:x].xPlacement = NSGridCellPlacementFill;
    }
    _colour = [NSSegmentedControl segmentedControlWithLabels:@[@"红", @"蓝"] trackingMode:NSSegmentSwitchTrackingSelectOne
                                                      target:self action:@selector(pickedColour:)];
    _colour.selectedSegment = 0;
    __weak AdjustPanel *me = self;
    Slot dx = ^float *(Adjust *a) { return [me slotIn:a axis:0]; }, dy = ^float *(Adjust *a) { return [me slotIn:a axis:1]; };
    NSGridView *move = Grid(@[
        @[Label(@"移动"), _colour, NSGridCell.emptyContentView, NSGridCell.emptyContentView],
        [self row:@"上下" from:-5 to:5 scale:1 unit:@"点" decimals:2 desk:YES slot:dy],
        [self row:@"左右" from:-5 to:5 scale:1 unit:@"点" decimals:2 desk:YES slot:dx]]);
    [move cellForView:_colour].xPlacement = NSGridCellPlacementLeading;
    NSTextField *how = [NSTextField wrappingLabelWithString:@"绿色不动，把红、蓝挪到绿色上：向下、向右是正数。先选位置，再选颜色。1 点约 0.28 毫米。"];
    how.textColor = NSColor.secondaryLabelColor;
    how.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    how.preferredMaxLayoutWidth = 340;
    [self page:@"汇聚" views:@[points, move, how]];

    NSView *colour = Grid(@[
        [self row:@"伽马" from:0.5 to:2 scale:1 unit:@"" decimals:2 desk:NO slot:SLOT(gamma)],
        [self row:@"黑位" from:-5 to:10 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(black)],
        [self row:@"红" from:50 to:100 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(gain[0])],
        [self row:@"绿" from:50 to:100 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(gain[1])],
        [self row:@"蓝" from:50 to:100 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(gain[2])]]);
    [self page:@"颜色" views:@[colour]];

    _hint = [NSTextField wrappingLabelWithString:@"灰掉的几项要重画画面才能调：先在菜单“桌面”里选一档 LoDPI。720p 想保持清晰就选 960×720。"];
    _hint.textColor = NSColor.secondaryLabelColor;
    _hint.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _hint.preferredMaxLayoutWidth = 380;

    NSButton *reset = [NSButton buttonWithTitle:@"还原这一页" target:self action:@selector(reset:)];
    NSButton *grid = [NSButton buttonWithTitle:@"网格 + 圆" target:self action:@selector(showGrid:)];
    NSButton *dots = [NSButton buttonWithTitle:@"汇聚网格" target:self action:@selector(showDots:)];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[reset, grid, dots]];
    buttons.spacing = 8;

    _tabs.delegate = self;

    NSStackView *all = (NSStackView *)Stack(@[_tabs, _hint, buttons]);
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [_tabs.widthAnchor constraintEqualToConstant:400].active = YES;
    [_tabs.heightAnchor constraintEqualToConstant:290].active = YES;

    _window = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 428, 400)
                                         styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskUtilityWindow
                                           backing:NSBackingStoreBuffered defer:YES];
    _window.title = @"侬：画面调节";
    _window.releasedWhenClosed = NO;
    _window.hidesOnDeactivate = NO;
    _window.floatingPanel = YES;
    [_window.contentView addSubview:all];
    [NSLayoutConstraint activateConstraints:@[
        [all.topAnchor constraintEqualToAnchor:_window.contentView.topAnchor], [all.bottomAnchor constraintEqualToAnchor:_window.contentView.bottomAnchor],
        [all.leadingAnchor constraintEqualToAnchor:_window.contentView.leadingAnchor], [all.trailingAnchor constraintEqualToAnchor:_window.contentView.trailingAnchor],
        [all.widthAnchor constraintEqualToConstant:428]]];
    [_window center];
}

- (float *)slotIn:(Adjust *)a axis:(int)axis { return &a->conv[MAX(0, _colour.selectedSegment)][_point][axis]; }

// ---------------------------------------------------------------- showing values

- (void)show {
    if (!_window) [self build];
    [self refresh];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:nil];
}

// No field starts out selected, or a stray key would change the picture.
- (void)tabView:(NSTabView *)t didSelectTabViewItem:(NSTabViewItem *)i { [_window makeFirstResponder:nil]; }

- (void)setAdjust:(Adjust)a desk:(BOOL)desk lines:(int)lines {
    _a = a;
    _desk = desk;
    _lines = lines;
    if (_window) [self refresh];
}

- (void)refresh {
    Adjust a = _a;
    for (Row *r in _rows) {
        double shown = *r.slot(&a) * r.scale;
        r.slider.doubleValue = shown;
        r.field.stringValue = [NSString stringWithFormat:@"%.*f", r.decimals, shown];
        r.slider.enabled = r.field.enabled = _desk || !r.needsDesk;
    }
    for (NSButton *b in _points) {
        b.state = b.tag == _point;
        b.enabled = _desk;
    }
    _colour.enabled = _desk;
    int looks[3] = {0, 240, 360};
    for (int i = 0; i < 3; i++) {
        [_look setEnabled:i == 0 || LinesPerRow(_lines, looks[i]) > 0 forSegment:i];
        if (a.look == looks[i]) _look.selectedSegment = i;
    }
    _hint.hidden = _desk;
    // Keep the title bar where it is when the hint comes or goes.
    NSSize fit = _window.contentView.fittingSize;
    NSRect f = [_window frameRectForContentRect:NSMakeRect(0, 0, fit.width, fit.height)], now = _window.frame;
    if (!NSEqualSizes(f.size, now.size)) [_window setFrame:NSMakeRect(now.origin.x, NSMaxY(now) - f.size.height, f.size.width, f.size.height) display:YES];
}

// ---------------------------------------------------------------- changing them

- (void)store:(double)shown in:(Row *)r {
    *r.slot(&_a) = shown / r.scale;
    [self refresh];
    if (self.changed) self.changed(_a);
}

- (void)slid:(NSSlider *)s {
    Row *r = _rows[s.tag];
    Adjust neutral = kNeutral;
    double v = s.doubleValue, home = *r.slot(&neutral) * r.scale;
    BOOL fine = (NSEvent.modifierFlags & NSEventModifierFlagOption) != 0;
    if (!fine && fabs(v - home) < (s.maxValue - s.minValue) * 0.012) v = home;   // Option turns the catch off
    [self store:v in:r];
}

- (void)typed:(NSTextField *)f {
    Row *r = _rows[f.tag];
    double v = f.doubleValue;
    [self store:MIN(MAX(v, r.slider.minValue), r.slider.maxValue) in:r];
}

- (void)pickedLook:(NSSegmentedControl *)c {
    int looks[3] = {0, 240, 360};
    _a.look = looks[c.selectedSegment];
    if (self.changed) self.changed(_a);
}

- (void)pickedPoint:(NSButton *)b { _point = (int)b.tag; [self refresh]; }
- (void)pickedColour:(id)sender { [self refresh]; }

- (void)reset:(id)sender {
    switch ([_tabs indexOfTabViewItem:_tabs.selectedTabViewItem]) {
        case 0:
            _a.height = _a.width = 1;
            _a.x = _a.y = 0;
            _a.look = 0;
            _a.dark = kNeutral.dark;
            break;
        case 1: _a.top = _a.bottom = _a.trapezoid = _a.pin = _a.angle = _a.bow = 0; break;
        case 2: memset(_a.conv, 0, sizeof _a.conv); break;
        case 3:
            _a.gamma = 1;
            _a.black = 0;
            for (int i = 0; i < 3; i++) _a.gain[i] = 1;
            break;
    }
    [self refresh];
    if (self.changed) self.changed(_a);
}

- (void)showGrid:(id)sender { if (self.pattern) self.pattern(@"9"); }
- (void)showDots:(id)sender { if (self.pattern) self.pattern(@"c"); }
@end
