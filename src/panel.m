#import "panel.h"
#import "pattern.h"

typedef float *(^Slot)(Adjust *a);         // where a row keeps its value

@interface Row : NSObject
@property (copy) Slot slot;
@property NSSlider *slider;
@property NSTextField *field;
@property double scale;                    // shown = stored × scale
@property int decimals;
@property BOOL needsDesk;
@property BOOL timing;                     // waits for the button instead of acting at once
@end
@implementation Row
@end

// Letters and digits pick a pattern, as in pattern.html, arrows step through them, Esc turns them off.
@interface KeyWindow : NSWindow
@property (copy) BOOL (^typed)(NSString *key);
@end
@implementation KeyWindow
- (void)keyDown:(NSEvent *)e {
    BOOL command = (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) != 0;
    if (command || !self.typed(e.charactersIgnoringModifiers.lowercaseString)) [super keyDown:e];
}
- (void)cancelOperation:(id)sender { self.typed(@"0"); }
@end

@interface MainWindow () <NSTabViewDelegate, NSWindowDelegate, NSMenuDelegate>
@end

@implementation MainWindow {
    KeyWindow *_window;
    NSTabView *_tabs;
    NSMutableArray<Row *> *_rows;
    NSMutableArray<NSButton *> *_points, *_patterns;
    NSMutableArray<NSPopUpButton *> *_popups;
    NSSegmentedControl *_colour, *_look;
    NSTextField *_size, *_black, *_porches, *_ask, *_hint, *_status;
    NSButton *_again, *_apply, *_keep, *_revert, *_useDesk;
    NSView *_hintRow;
    Row *_left, *_right, *_laterRow, *_syncRow;
    Adjust _a;
    PageState _s;
    NSString *_key, *_statusText;
    float _later, _sync;                   // as set on the page, perhaps not applied yet
    int _point;
}

static NSTextField *Label(NSString *s) { return [NSTextField labelWithString:s]; }

static NSTextField *Small(NSString *s, CGFloat width) {
    NSTextField *t = [NSTextField wrappingLabelWithString:s];
    t.textColor = NSColor.secondaryLabelColor;
    t.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
    t.selectable = NO;
    t.preferredMaxLayoutWidth = width;
    return t;
}

static NSTextField *Heading(NSString *s) {
    NSTextField *t = Label(s);
    t.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
    return t;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _a = kNeutral;
    _rows = [NSMutableArray array];
    _points = [NSMutableArray array];
    _patterns = [NSMutableArray array];
    _popups = [NSMutableArray array];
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
    CGFloat widths[4] = {64, 276, 60, 32};
    for (int i = 0; i < 4; i++) [g columnAtIndex:i].width = widths[i];
    [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    [g columnAtIndex:1].xPlacement = [g columnAtIndex:2].xPlacement = NSGridCellPlacementFill;
    return g;
}

static NSArray<NSView *> *Line(NSString *name, NSView *v) { return @[Label(name), v, NSGridCell.emptyContentView, NSGridCell.emptyContentView]; }

static NSStackView *Stack(NSArray<NSView *> *views, CGFloat spacing, CGFloat inset) {
    NSStackView *s = [NSStackView stackViewWithViews:views];
    s.orientation = NSUserInterfaceLayoutOrientationVertical;
    s.alignment = NSLayoutAttributeLeading;
    s.spacing = spacing;
    s.edgeInsets = NSEdgeInsetsMake(inset, inset, inset, inset);
    s.translatesAutoresizingMaskIntoConstraints = NO;
    return s;
}

static NSStackView *Across(NSArray<NSView *> *views) {
    NSStackView *s = [NSStackView stackViewWithViews:views];
    s.spacing = 10;
    return s;
}

- (void)page:(NSString *)title spacing:(CGFloat)spacing views:(NSArray<NSView *> *)views {
    NSTabViewItem *t = [[NSTabViewItem alloc] initWithIdentifier:title];
    t.label = title;
    NSView *s = Stack(views, spacing, 14), *box = [NSView new];
    [box addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor constraintEqualToAnchor:box.topAnchor], [s.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [s.trailingAnchor constraintLessThanOrEqualToAnchor:box.trailingAnchor], [s.bottomAnchor constraintLessThanOrEqualToAnchor:box.bottomAnchor]]];
    t.view = box;
    [_tabs addTabViewItem:t];
}

- (NSView *)popup:(int)which title:(NSString *)title width:(CGFloat)width {
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:which == PresetMenu];
    p.tag = which;
    p.menu.autoenablesItems = NO;
    p.menu.delegate = self;
    p.accessibilityLabel = title;
    [p.widthAnchor constraintEqualToConstant:width].active = YES;
    [_popups addObject:p];
    if (p.pullsDown) return p;
    NSStackView *pair = Across(@[Label(title), p]);
    pair.spacing = 6;
    return pair;
}

- (NSView *)patternButtons {
    enum { ACROSS = 6 };
    NSSize size = {52, 39};
    NSMutableArray<NSArray<NSString *> *> *all = [NSMutableArray arrayWithObject:@[@"关", @""]];
    NSMutableArray *rows = [NSMutableArray array];
    [all addObjectsFromArray:PatternList()];
    for (NSUInteger i = 0; i < all.count; i += ACROSS) {
        NSMutableArray *line = [NSMutableArray array];
        for (NSUInteger k = i; k < i + ACROSS; k++) {
            if (k >= all.count) { [line addObject:NSGridCell.emptyContentView]; continue; }
            NSString *key = all[k][1];
            NSImage *thumb = key.length ? PatternThumbnail(key, size) : [NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect r) {
                [NSColor.tertiaryLabelColor set];
                NSFrameRect(r);
                return YES;
            }];
            NSButton *b = [NSButton buttonWithTitle:all[k][0] image:thumb target:self action:@selector(pickedPattern:)];
            b.bezelStyle = NSBezelStyleFlexiblePush;
            b.buttonType = NSButtonTypePushOnPushOff;
            b.imagePosition = NSImageAbove;
            b.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
            b.identifier = key;
            [b.widthAnchor constraintEqualToConstant:78].active = YES;
            [b.heightAnchor constraintEqualToConstant:66].active = YES;
            [_patterns addObject:b];
            [line addObject:b];
        }
        [rows addObject:line];
    }
    NSGridView *g = [NSGridView gridViewWithViews:rows];
    g.rowSpacing = g.columnSpacing = 6;
    return g;
}

#define SLOT(field) ^float *(Adjust *a) { return &a->field; }

- (void)build {
    enum { WIDE = 500, TEXT = 456 };       // the contents, and the text in the tabs
    _tabs = [NSTabView new];
    __weak MainWindow *me = self;

    _size = Label(@"");
    _size.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
    [self page:@"可见范围" spacing:12 views:@[Grid(@[
        [self row:@"可见宽度" from:70 to:100 scale:100 unit:@"%" decimals:1 desk:YES slot:SLOT(visW)],
        [self row:@"可见高度" from:70 to:100 scale:100 unit:@"%" decimals:1 desk:YES slot:SLOT(visH)],
        [self row:@"左右" from:-60 to:60 scale:1 unit:@"点" decimals:1 desk:YES slot:SLOT(x)],
        [self row:@"上下" from:-60 to:60 scale:1 unit:@"点" decimals:1 desk:YES slot:SLOT(y)],
        Line(@"桌面", _size)]),
        Small(@"先点上面的“可见边框”。蓝色是桌面以外的部分：调到四条白边都刚好露出来、蓝色看不见，桌面就正好放进看得见的地方。像素大小不变，不会变虚。", TEXT)]];

    _look = [NSSegmentedControl segmentedControlWithLabels:@[@"关", @"240 线", @"360 线"] trackingMode:NSSegmentSwitchTrackingSelectOne
                                                    target:self action:@selector(pickedLook:)];
    NSGridView *scan = Grid(@[
        [self row:@"缩放高度" from:50 to:120 scale:100 unit:@"%" decimals:1 desk:YES slot:SLOT(height)],
        [self row:@"缩放宽度" from:50 to:120 scale:100 unit:@"%" decimals:1 desk:YES slot:SLOT(width)],
        Line(@"扫描线", _look),
        [self row:@"暗线深浅" from:0 to:100 scale:100 unit:@"%" decimals:0 desk:NO slot:SLOT(dark)]]);
    [scan cellForView:_look].xPlacement = NSGridCellPlacementLeading;
    [self page:@"画面" spacing:12 views:@[scan, Small(@"缩放要重新取样，小字会虚一点。只是想躲开看不见的边，用“可见范围”。", TEXT)]];

    [self page:@"几何" spacing:12 views:@[Grid(@[
        [self row:@"顶部收窄" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(top)],
        [self row:@"底部收窄" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(bottom)],
        [self row:@"梯形" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(trapezoid)],
        [self row:@"枕形" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(pin)],
        [self row:@"倾斜" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(angle)],
        [self row:@"弓形" from:-10 to:10 scale:100 unit:@"%" decimals:2 desk:YES slot:SLOT(bow)]])]];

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
    Slot dx = ^float *(Adjust *a) { return [me slotIn:a axis:0]; }, dy = ^float *(Adjust *a) { return [me slotIn:a axis:1]; };
    NSGridView *move = Grid(@[
        Line(@"移动", _colour),
        [self row:@"上下" from:-5 to:5 scale:1 unit:@"点" decimals:2 desk:YES slot:dy],
        [self row:@"左右" from:-5 to:5 scale:1 unit:@"点" decimals:2 desk:YES slot:dx]]);
    [move cellForView:_colour].xPlacement = NSGridCellPlacementLeading;
    [self page:@"汇聚" spacing:12 views:@[points, move, Small(@"绿色不动，把红、蓝挪到绿色上：向下、向右是正数。先选位置，再选颜色。1 点约 0.28 毫米。", TEXT)]];

    [self page:@"颜色" spacing:12 views:@[Grid(@[
        [self row:@"伽马" from:0.5 to:2 scale:1 unit:@"" decimals:2 desk:NO slot:SLOT(gamma)],
        [self row:@"黑位" from:-5 to:10 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(black)],
        [self row:@"红" from:50 to:100 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(gain[0])],
        [self row:@"绿" from:50 to:100 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(gain[1])],
        [self row:@"蓝" from:50 to:100 scale:100 unit:@"%" decimals:1 desk:NO slot:SLOT(gain[2])]])]];

    NSGridView *black = Grid(@[
        [self row:@"左边留黑" from:0 to:2.5 scale:1 unit:@"微秒" decimals:2 desk:NO slot:SLOT(left)],
        [self row:@"右边留黑" from:0 to:2.5 scale:1 unit:@"微秒" decimals:2 desk:NO slot:SLOT(right)]]);
    _left = _rows[_rows.count - 2];
    _right = _rows.lastObject;
    NSGridView *porch = Grid(@[
        [self row:@"同步宽度" from:0.4 to:3 scale:1 unit:@"微秒" decimals:2 desk:NO slot:^float *(Adjust *a) { return [me pending:1]; }],
        [self row:@"画面右移" from:-1 to:1 scale:1 unit:@"微秒" decimals:2 desk:NO slot:^float *(Adjust *a) { return [me pending:0]; }]]);
    _syncRow = _rows[_rows.count - 2];
    _laterRow = _rows.lastObject;
    _syncRow.timing = _laterRow.timing = YES;
    _black = Small(@"", TEXT);
    _porches = Small(@"", TEXT);
    _ask = Label(@"侬的画面正常吗？");
    _apply = [NSButton buttonWithTitle:@"应用到侬" target:self action:@selector(applyTiming:)];
    _keep = [NSButton buttonWithTitle:@"保留" target:self action:@selector(answered:)];
    _revert = [NSButton buttonWithTitle:@"还原" target:self action:@selector(answered:)];
    [self page:@"时序" spacing:8 views:@[
        Heading(@"留黑：代替 CLP P DLY，马上生效"), black, _black,
        Heading(@"信号时序：侬要重新同步，会黑屏几秒"), porch, _porches, Across(@[_apply, _ask, _keep, _revert])]];
    _tabs.delegate = self;

    _status = Small(@"", 390);
    _status.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
    _status.textColor = NSColor.labelColor;
    _status.maximumNumberOfLines = 2;
    [_status.widthAnchor constraintEqualToConstant:390].active = YES;
    _again = [NSButton buttonWithTitle:@"重新连接" target:self action:@selector(connect:)];
    NSStackView *head = Across(@[_status, _again]), *choices = Across(@[
        [self popup:SignalMenu title:@"信号" width:142], [self popup:DeskMenu title:@"桌面" width:168], [self popup:ShapeMenu title:@"形状" width:62]]);
    choices.distribution = head.distribution = NSStackViewDistributionEqualSpacing;

    _hint = Small(@"", 330);
    _useDesk = [NSButton buttonWithTitle:@"" target:self action:@selector(useDesk:)];
    _hintRow = Across(@[_hint, _useDesk]);
    NSButton *reset = [NSButton buttonWithTitle:@"还原这一页" target:self action:@selector(reset:)];
    NSStackView *all = Stack(@[head, choices, [self patternButtons], _tabs, _hintRow, Across(@[reset, [self popup:PresetMenu title:@"预设" width:76]])], 12, 14);
    [head.widthAnchor constraintEqualToConstant:WIDE].active = [choices.widthAnchor constraintEqualToConstant:WIDE].active = YES;
    [_tabs.widthAnchor constraintEqualToConstant:WIDE].active = YES;
    [_tabs.heightAnchor constraintEqualToConstant:336].active = YES;

    _window = [[KeyWindow alloc] initWithContentRect:NSMakeRect(0, 0, WIDE + 28, 660) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                             backing:NSBackingStoreBuffered defer:YES];
    _window.title = @"Non";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    _window.restorable = NO;
    _window.typed = ^BOOL(NSString *k) { return [me typedKey:k]; };
    [_window.contentView addSubview:all];
    [NSLayoutConstraint activateConstraints:@[
        [all.topAnchor constraintEqualToAnchor:_window.contentView.topAnchor], [all.bottomAnchor constraintEqualToAnchor:_window.contentView.bottomAnchor],
        [all.leadingAnchor constraintEqualToAnchor:_window.contentView.leadingAnchor], [all.trailingAnchor constraintEqualToAnchor:_window.contentView.trailingAnchor],
        [all.widthAnchor constraintEqualToConstant:WIDE + 28]]];
}

- (float *)slotIn:(Adjust *)a axis:(int)axis { return &a->conv[MAX(0, _colour.selectedSegment)][_point][axis]; }
- (float *)pending:(int)which { return which ? &_sync : &_later; }

// ---------------------------------------------------------------- showing

- (void)showAwayFrom:(NSArray<NSNumber *> *)displays {
    BOOL placed = _window != nil;
    if (!_window) {
        [self build];
        placed = [_window setFrameUsingName:@"Non"];      // where it was last time
        [_window setFrameAutosaveName:@"Non"];
    }
    [self refreshMenus];
    [self refresh];
    // On the PVM it would cover the very thing it is for.
    NSScreen *mine = nil;
    BOOL fine = NO;
    NSRect f = _window.frame;
    for (NSScreen *s in NSScreen.screens) {
        if ([displays containsObject:s.deviceDescription[@"NSScreenNumber"]]) continue;
        mine = mine ?: s;
        fine = fine || NSPointInRect(NSMakePoint(NSMidX(f), NSMidY(f)), s.frame);
    }
    if (mine && !(placed && fine)) {
        NSRect v = mine.visibleFrame;
        [_window setFrameOrigin:NSMakePoint(round(NSMidX(v) - f.size.width / 2), round(NSMidY(v) - f.size.height / 2))];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:nil];
}

- (void)windowWillClose:(NSNotification *)n { if (_key) [self pick:nil]; }

// No field starts out selected, or a stray key would change the picture.
- (void)tabView:(NSTabView *)t didSelectTabViewItem:(NSTabViewItem *)i { [_window makeFirstResponder:nil]; }

- (void)setAdjust:(Adjust)a state:(PageState)s pattern:(NSString *)key status:(NSString *)status {
    if (memcmp(&s.now, &_s.now, sizeof s.now) != 0 || memcmp(&s.standard, &_s.standard, sizeof s.standard) != 0) {
        _later = s.standard.front - s.now.front;
        _sync = s.now.sync;
    }
    _a = a;
    _s = s;
    _key = key;
    _statusText = status;
    if (_window) [self refresh];
}

// Our pop-up buttons ask for their contents before they open; refreshMenus keeps the titles right.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    for (NSPopUpButton *p in _popups) {
        if (p.menu != menu) continue;
        [menu removeAllItems];
        if (p.pullsDown) [menu addItemWithTitle:p.accessibilityLabel action:NULL keyEquivalent:@""];
        self.fill(menu, (int)p.tag);
        if (!p.pullsDown) for (NSMenuItem *i in menu.itemArray) if (i.state == NSControlStateValueOn) { [p selectItem:i]; break; }
    }
}

- (void)refreshMenus { for (NSPopUpButton *p in _popups) [self menuNeedsUpdate:p.menu]; }

- (BOOL)known { return _s.online && _s.now.clock > 0 && _s.standard.clock > 0; }

- (void)refresh {
    double line = _s.standard.active > 0 ? _s.standard.active : 25.4;     // kept as a share of the line
    _left.scale = _right.scale = line;
    if (self.known) {
        Limits l = TimingLimits(_s.standard);
        _laterRow.slider.minValue = l.laterMin;
        _laterRow.slider.maxValue = l.laterMax;
        _syncRow.slider.minValue = l.syncMin;
        _syncRow.slider.maxValue = l.syncMax;
    }
    Adjust a = _a;
    BOOL idle = self.known && _s.ready && !_s.question;
    for (Row *r in _rows) {
        double shown = *r.slot(&a) * r.scale;
        r.slider.doubleValue = shown;
        r.field.stringValue = [NSString stringWithFormat:@"%.*f", r.decimals, shown];
        r.slider.enabled = r.field.enabled = r.timing ? idle : _s.desk || !r.needsDesk;
    }
    for (NSButton *b in _patterns) {
        b.state = [b.identifier isEqual:_key ?: @""];
        b.enabled = _s.online;
    }
    for (NSButton *b in _points) {
        b.state = b.tag == _point;
        b.enabled = _s.desk;
    }
    _colour.enabled = _s.desk;
    int looks[3] = {0, 240, 360};
    for (int i = 0; i < 3; i++) {
        [_look setEnabled:i == 0 || LinesPerRow(_s.lines, looks[i]) > 0 forSegment:i];
        if (a.look == looks[i]) _look.selectedSegment = i;
    }
    _size.stringValue = _s.desk ? [NSString stringWithFormat:@"%d×%d", (int)_s.size.width, (int)_s.size.height] : @"直通";

    NSString *help = @"不知道留多少，就点“钳位”测试图：哪一条开始不发暗，就留那条上写的数。";
    _black.stringValue = _s.online ? [NSString stringWithFormat:@"现在左边有 %.2f 微秒黑，右边有 %.2f 微秒。%@", _s.left, _s.right, help] : help;
    _porches.stringValue = self.timingText;
    _apply.enabled = idle && self.timingPending;
    _apply.hidden = _s.question > 0;
    _ask.hidden = _keep.hidden = _revert.hidden = !_s.question;
    _revert.title = [NSString stringWithFormat:@"还原（%d）", _s.question];

    BOOL small = _s.lines == 480;
    _hintRow.hidden = _s.desk;
    _hint.stringValue = small ? @"灰掉的几项，换成虚拟屏（LoDPI）桌面之后才能调。" : @"灰掉的几项，换成虚拟屏桌面之后才能调。960×720 是逐点对应的，和直通一样清楚。";
    _useDesk.title = small ? @"改用 640×480 桌面" : @"改用 960×720 桌面";
    _status.stringValue = _statusText ?: @"";
    _again.title = _s.online ? @"重新连接" : @"连接侬";

    // Keep the title bar where it is when the hint comes or goes.
    [_window layoutIfNeeded];
    NSSize fit = _window.contentView.fittingSize;
    NSRect f = [_window frameRectForContentRect:NSMakeRect(0, 0, fit.width, fit.height)], now = _window.frame;
    if (!NSEqualSizes(f.size, now.size)) [_window setFrame:NSMakeRect(now.origin.x, NSMaxY(now) - f.size.height, f.size.width, f.size.height) display:YES];
}

// ---------------------------------------------------------------- timing

- (double)syncToApply { return fabs(_sync - _s.standard.sync) < 0.006 ? 0 : _sync; }     // 0: the standard width
- (BOOL)timingPending { return fabs(_later - (_s.standard.front - _s.now.front)) > 0.006 || fabs(_sync - _s.now.sync) > 0.006; }

- (NSString *)timingText {
    if (!self.known) return @"侬连上之后才能调。";
    LineTiming t = _s.now, s = _s.standard;
    NSString *text = [NSString stringWithFormat:@"现在：前肩 %.2f，同步 %.2f，后肩 %.2f 微秒。", t.front, t.sync, t.back];
    if (self.timingPending) return [text stringByAppendingFormat:@"\n应用后：前肩 %.2f，同步 %.2f，后肩 %.2f 微秒。", s.front - _later, _sync, s.back + _later + s.sync - _sync];
    return [text stringByAppendingString:@"\n同步调窄，后肩就变长，画面基本不动。画面右移也能让后肩变长，再用侬自己的水平位置移回来。"];
}

- (void)applyTiming:(id)sender { if (self.timing) self.timing(fabs(_later) < 0.006 ? 0 : _later, self.syncToApply); }
- (void)answered:(id)sender { if (self.answer) self.answer(sender == _keep); }

// ---------------------------------------------------------------- changing

- (void)store:(double)shown in:(Row *)r {
    *r.slot(&_a) = shown / r.scale;
    [self refresh];
    if (!r.timing && self.changed) self.changed(_a);
}

- (void)slid:(NSSlider *)s {
    Row *r = _rows[s.tag];
    Adjust neutral = kNeutral;
    double v = s.doubleValue, home = r == _syncRow ? _s.standard.sync : r == _laterRow ? 0 : *r.slot(&neutral) * r.scale;
    BOOL fine = (NSEvent.modifierFlags & NSEventModifierFlagOption) != 0;
    if (!fine && fabs(v - home) < (s.maxValue - s.minValue) * 0.012) v = home;   // catches there; Option turns it off
    [self store:v in:r];
}

- (void)typed:(NSTextField *)f {
    Row *r = _rows[f.tag];
    [self store:MIN(MAX(f.doubleValue, r.slider.minValue), r.slider.maxValue) in:r];
}

- (void)pickedLook:(NSSegmentedControl *)c {
    int looks[3] = {0, 240, 360};
    _a.look = looks[c.selectedSegment];
    if (self.changed) self.changed(_a);
}

- (void)pickedPoint:(NSButton *)b { _point = (int)b.tag; [self refresh]; }
- (void)pickedColour:(id)sender { [self refresh]; }
- (void)connect:(id)sender { if (self.connect) self.connect(); }
- (void)useDesk:(id)sender { if (self.wantsDesk) self.wantsDesk(); }

- (void)pick:(NSString *)key { if (self.pattern) self.pattern(key.length ? key : nil); }
- (void)pickedPattern:(NSButton *)b { [self pick:[b.identifier isEqual:_key ?: @""] ? nil : b.identifier]; }   // a second click turns it off

- (BOOL)typedKey:(NSString *)k {
    NSArray<NSArray *> *all = PatternList();
    NSUInteger now = NSNotFound, n = all.count;
    for (NSUInteger i = 0; i < n; i++) if ([all[i][1] isEqual:_key]) now = i;
    unichar c = k.length ? [k characterAtIndex:0] : 0;
    if (c == NSRightArrowFunctionKey) { [self pick:all[now == NSNotFound ? 0 : (now + 1) % n][1]]; return YES; }
    if (c == NSLeftArrowFunctionKey) { [self pick:all[now == NSNotFound ? n - 1 : (now + n - 1) % n][1]]; return YES; }
    if (c == '0' || c == 27) { [self pick:nil]; return YES; }
    for (NSArray *p in all) if ([p[1] isEqual:k]) { [self pick:k]; return YES; }
    return NO;
}

- (void)reset:(id)sender {
    switch ([_tabs indexOfTabViewItem:_tabs.selectedTabViewItem]) {
        case 0: _a.visW = _a.visH = 1; _a.x = _a.y = 0; break;
        case 1: _a.height = _a.width = 1; _a.look = 0; _a.dark = kNeutral.dark; break;
        case 2: _a.top = _a.bottom = _a.trapezoid = _a.pin = _a.angle = _a.bow = 0; break;
        case 3: memset(_a.conv, 0, sizeof _a.conv); break;
        case 4: _a.gamma = 1; _a.black = 0; for (int i = 0; i < 3; i++) _a.gain[i] = 1; break;
        case 5: _a.left = _a.right = 0; _later = 0; _sync = _s.standard.sync; break;   // still to be applied
    }
    [self refresh];
    if (self.changed) self.changed(_a);
}
@end
