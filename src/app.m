#import "app.h"
#import "desk.h"
#import "layout.h"
#import "panel.h"
#import "pattern.h"
#import "picture.h"
#import "pvm.h"
#import <ServiceManagement/ServiceManagement.h>

// ---------------------------------------------------------------- sizes

static NSString *Key(CGSize s) { return [NSString stringWithFormat:@"%dx%d", (int)s.width, (int)s.height]; }
static NSString *Text(CGSize s) { return [NSString stringWithFormat:@"%d×%d", (int)s.width, (int)s.height]; }

static CGSize ParseSize(NSString *s) {
    unsigned w = 0, h = 0;
    if (![s isKindOfClass:[NSString class]] || sscanf(s.UTF8String, "%ux%u", &w, &h) != 2) return CGSizeZero;
    return CGSizeMake(w, h);
}

// The two families of signals the PVM gets from the Mac. The 480-line ones are 1360 pixels wide
// or more: with fewer, the pixel clock falls below what this Mac puts out (about 56 MHz).
static NSArray<NSString *> *Signals(int family) {
    return family == 480 ? @[@"1920x480", @"1440x480", @"1360x480"] : @[@"960x720", @"1280x720"];
}

// The 480-line signal that is a whole multiple of the desktop's width, or else the finest one.
static CGSize BestSignal480(CGSize desk) {
    for (NSString *s in @[@"1920x480", @"1440x480"]) {
        CGSize z = ParseSize(s);
        if (desk.width > 0 && fmod(z.width, desk.width) == 0) return z;
    }
    return CGSizeMake(1920, 480);
}

static double Now(void) { return NSProcessInfo.processInfo.systemUptime; }

// The app icon's circle for the menu bar: a ring made of scanlines.
static NSImage *Glyph(void) {
    NSImage *i = [NSImage imageWithSize:NSMakeSize(16, 16) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSBezierPath *lines = [NSBezierPath bezierPath];
        for (int k = 0; k < 6; k++) [lines appendBezierPathWithRect:NSMakeRect(0, 1 + 2.5 * k, 16, 1.5)];
        [lines addClip];
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(2.5, 2.5, 11, 11)];
        ring.lineWidth = 3;
        [NSColor.blackColor setStroke];
        [ring stroke];
        return YES;
    }];
    i.template = YES;
    i.accessibilityDescription = @"Non";
    return i;
}

// ---------------------------------------------------------------- app

typedef enum { Working, Ready, Stopped } Phase;

@interface App : NSObject <NSApplicationDelegate, NSMenuDelegate>
- (void)displaysChanged;
@end

static void DisplaysChanged(CGDirectDisplayID d, CGDisplayChangeSummaryFlags flags, void *ctx) {
    if (!(flags & kCGDisplayBeginConfigurationFlag)) [(__bridge App *)ctx displaysChanged];
}

@implementation App {
    NSStatusItem *_item;
    NSUserDefaults *_store;
    NSData *_edid;

    Phase _phase;
    NSString *_problem;           // why we stopped, or what the user has to do
    BOOL _asked;                  // the user clicked: pick the adapter by hand if we cannot
    BOOL _paused;                 // the user restored the adapter's EDID: leave it alone
    BOOL _asleep;                 // displays are off: whatever is missing will be back

    double _attachUntil;          // EDID written, PVM expected by then; 0 = not waiting
    int _attachIndex;
    NSString *_newAdapter;        // to remember once it works
    int _writes;                  // EDIDs written since things last worked
    BOOL _rewrote;
    double _lostAt;

    int _tries, _steady, _placeTries, _reverts, _breaks;
    double _readyAt, _brokeAt;
    NSArray<NSNumber *> *_known;  // displays that were online when we settled

    Desk *_desk;
    double _deskUntil;
    CGRect _home;                 // the PVM's place when there is no virtual desktop
    Overlay *_overlay;
    CGDirectDisplayID _shownDesk;
    CGSize _shownSize;
    LineMask *_mask;
    PointerGuard *_guard;
    AdjustPanel *_panel;
    PatternWindow *_pattern;
}

// ---------------------------------------------------------------- settings

- (int)family { return [_store integerForKey:@"family"] == 480 ? 480 : 720; }
- (NSString *)key:(NSString *)name { return [NSString stringWithFormat:@"%@.%d", name, self.family]; }

- (CGSize)wantedDesk {
    CGSize s = ParseSize([_store stringForKey:[self key:@"desk"]]);
    return [Desk offers:s] ? s : CGSizeZero;
}

- (BOOL)automaticSignal { return self.family == 480 && ![Signals(480) containsObject:[_store stringForKey:@"signal.480"] ?: @""]; }

- (CGSize)wantedSignal {
    if (self.automaticSignal) return BestSignal480(self.wantedDesk);
    NSString *s = [_store stringForKey:[self key:@"signal"]];
    return ParseSize([Signals(self.family) containsObject:s ?: @""] ? s : @"960x720");
}

// Shape of the raster on the tube.
- (double)aspect { return [_store boolForKey:[self key:@"wide"]] ? 16.0 / 9 : 4.0 / 3; }

- (Adjust)adjust { return AdjustFromDictionary([_store dictionaryForKey:[self key:@"adjust"]]); }
- (void)setAdjust:(Adjust)a { [_store setObject:AdjustToDictionary(a) forKey:[self key:@"adjust"]]; }

- (BOOL)mayCapture { return CGPreflightScreenCaptureAccess(); }

// ---------------------------------------------------------------- start and stop

// Two of us would fight over the PVM. The one just opened wins, it may be a newer build.
static void ReplaceOtherInstances(void) {
    NSString *me = NSBundle.mainBundle.bundleIdentifier;
    if (!me) return;
    for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:me]) {
        if (a.processIdentifier == getpid()) continue;
        [a terminate];
        for (int i = 0; i < 30 && !a.terminated; i++) Pause(0.1);
        if (!a.terminated) [a forceTerminate];
        Pause(1);
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    ReplaceOtherInstances();
    _store = NSUserDefaults.standardUserDefaults;
    [_store registerDefaults:@{@"family": @720, @"signal.720": @"960x720", @"signal.480": @"auto",
                               @"desk.720": @"direct", @"desk.480": @"640x480", @"autoConnect": @YES}];
    _mask = [LineMask new];
    _guard = [PointerGuard new];

    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _item.button.image = Glyph();
    _item.menu = [NSMenu new];
    _item.menu.delegate = self;
    _item.menu.autoenablesItems = NO;

    _edid = LoadEDID([NSBundle.mainBundle pathForResource:@"PVM-D14L5J_v3" ofType:@"bin"]);
    if (!_edid || !LoadCGS()) { [self stop:@"程序文件不完整，或者这个版本的 macOS 换了接口"]; return; }

    CGDisplayRegisterReconfigurationCallback(DisplaysChanged, (__bridge void *)self);
    NSNotificationCenter *c = NSWorkspace.sharedWorkspace.notificationCenter;
    [c addObserver:self selector:@selector(woke) name:NSWorkspaceDidWakeNotification object:nil];
    [c addObserver:self selector:@selector(woke) name:NSWorkspaceScreensDidWakeNotification object:nil];
    [c addObserver:self selector:@selector(slept) name:NSWorkspaceScreensDidSleepNotification object:nil];
    [c addObserver:self selector:@selector(slept) name:NSWorkspaceWillSleepNotification object:nil];
    [self begin];
    // A rebuilt app counts as a new one for macOS and has to be let in again.
    if (self.wantedDesk.width > 0 && !self.mayCapture) [self performSelector:@selector(askCapture:) withObject:nil afterDelay:1];
}

// Keep the virtual desktop through sleep, or every window on it would move to another screen.
- (void)slept {
    _asleep = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(begin) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(step) object:nil];
}

- (void)woke {
    _asleep = NO;
    _breaks = _writes = 0;
    _shownDesk = 0;               // a stream that slept is not to be trusted
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(begin) object:nil];
    [self performSelector:@selector(begin) withObject:nil afterDelay:2.5];
}

// Opening the app again is how pvm-auto was used: connect.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)v { [self connect:nil]; return NO; }

- (void)soon:(double)delay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(step) object:nil];
    [self performSelector:@selector(step) withObject:nil afterDelay:delay inModes:@[NSRunLoopCommonModes]];
}

- (void)begin {
    if (_asleep) return;
    _phase = Working;
    _problem = nil;
    _tries = _steady = _placeTries = 0;
    _rewrote = NO;
    [self refreshButton];
    [self soon:0.1];
}

- (void)stop:(NSString *)why {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(step) object:nil];
    _phase = Stopped;
    _problem = why;
    _asked = NO;
    NSLog(@"stopped: %@", why);
    [self refreshButton];
}

- (void)refreshButton {
    _item.button.appearsDisabled = _phase != Ready;
    _item.button.toolTip = _problem ?: (_phase == Working ? @"正在切换……" : self.summary);
}

- (void)takeDown {
    [_pattern close];
    [_overlay close];
    [_mask close];
    [_guard stop];
    _shownDesk = 0;
    _desk = nil;
}

// ---------------------------------------------------------------- getting there

// Compares what is with what is wanted, changes one thing, and looks again a moment later.
// macOS rearranges displays on its own whenever one comes or goes, so nothing is assumed.
- (void)step {
    CGDirectDisplayID pvm = PVMOnline();
    if (!pvm) { [self stepWithoutPVM]; return; }
    _lostAt = _attachUntil = 0;
    _asked = NO;
    if (_newAdapter) { RememberAdapter(_newAdapter); _newAdapter = nil; }

    CGSize signal = self.wantedSignal, size = self.wantedDesk;
    if (size.width > 0 && !self.mayCapture) {    // a desktop nobody could see: change nothing
        [self takeDown];
        [self stop:@"LoDPI 桌面要先给“录屏”权限"];
        return;
    }

    // The virtual desktop: there or gone, and the right size.
    if (size.width > 0 && !_desk) {
        CGDisplayConfigRef cfg;
        if (CGDisplayIsInMirrorSet(pvm) && _tries++ < 3 && CGBeginDisplayConfiguration(&cfg) == kCGErrorSuccess) {
            Unmirror(cfg, pvm);                 // a mirrored PVM has no place of its own to take over
            CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
            [self soon:1.5];
            return;
        }
        _home = CGDisplayBounds(pvm);
        _desk = [[Desk alloc] initWithSize:size];
        if (!_desk) { [self stop:@"这个版本的 macOS 建不了虚拟屏"]; return; }
        _deskUntil = Now() + 10;
        [self soon:0.8];
        return;
    }
    if (size.width > 0 && !CGSizeEqualToSize(_desk.size, size)) {
        if (![_desk resize:size]) { [self stop:[NSString stringWithFormat:@"macOS 不接受 %@ 的虚拟屏", Text(size)]]; return; }
        [self soon:0.8];
        return;
    }
    if (size.width == 0 && _desk) {
        [self takeDown];
        [self soon:1.2];
        return;
    }
    CGDirectDisplayID desk = _desk.displayID;
    if (_desk && !IsOnline(desk)) {
        if (Now() > _deskUntil) { [self takeDown]; [self stop:@"虚拟屏没有出现"]; return; }
        [self soon:0.4];
        return;
    }
    if (_desk && !CGSizeEqualToSize(CGDisplayBounds(desk).size, size)) {
        if (_tries++ >= 5) { [self takeDown]; [self stop:[NSString stringWithFormat:@"macOS 不让虚拟屏停在 %@", Text(size)]]; return; }
        [_desk resize:size];
        [self soon:1];
        return;
    }

    // Signal, mirroring and places, changed together.
    int mode = FindMode(pvm, (uint32_t)signal.width, (uint32_t)signal.height);
    if (mode < 0) {
        int i = _rewrote || _writes++ >= 3 ? 0 : FindAdapterIndex(nil);
        _rewrote = YES;
        if (i > 0 && SetEDID(i, _edid)) {           // an older EDID was active
            _attachIndex = i;
            _attachUntil = Now() + 20;
            [self soon:3];
            return;
        }
        [self stop:[NSString stringWithFormat:@"侬的模式列表里没有 %@", Text(signal)]];
        return;
    }
    Layout plan = [self planFor:pvm signal:signal desk:size];
    BOOL modeOK = CurrentMode(pvm) == mode;
    BOOL mirrored = CGDisplayIsInMirrorSet(pvm) || (_desk && CGDisplayIsInMirrorSet(desk));
    BOOL placed = !_desk || _placeTries >= 2 ||     // macOS may insist on its own idea; the pointer guard copes
                  (CGPointEqualToPoint(CGDisplayBounds(desk).origin, plan.desk) && CGPointEqualToPoint(CGDisplayBounds(pvm).origin, plan.pvm));
    if (modeOK && !mirrored && placed) {
        if (![self present:pvm]) return;
        if (++_steady < 3) { [self soon:0.8]; return; }   // macOS sometimes snaps back
        _phase = Ready;
        _problem = nil;
        _writes = 0;
        _readyAt = Now();
        _known = [OnlineDisplays() sortedArrayUsingSelector:@selector(compare:)];
        NSLog(@"ready: %@", self.summary);
        [self refreshButton];
        return;
    }
    _steady = 0;
    if (_tries++ >= 5) { [self stop:@"macOS 一直把设置改回去，没能切过去"]; return; }
    if (modeOK && !mirrored) _placeTries++;

    CGDisplayConfigRef cfg;
    if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) { [self soon:1]; return; }
    Unmirror(cfg, pvm);
    if (_desk) Unmirror(cfg, desk);
    if (!modeOK) ConfigureMode(cfg, pvm, mode);
    if (_desk) {
        CGConfigureDisplayOrigin(cfg, desk, (int32_t)plan.desk.x, (int32_t)plan.desk.y);
        CGConfigureDisplayOrigin(cfg, pvm, (int32_t)plan.pvm.x, (int32_t)plan.pvm.y);
    }
    CGError err = CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
    if (_desk) NSLog(@"signal %@ (mode %d), desk %@ at %g,%g, pvm at %g,%g: CGError %d", Text(signal), mode, Text(size),
                     plan.desk.x, plan.desk.y, plan.pvm.x, plan.pvm.y, err);
    else NSLog(@"signal %@ (mode %d): CGError %d", Text(signal), mode, err);
    [self soon:1];
}

- (Layout)planFor:(CGDirectDisplayID)pvm signal:(CGSize)signal desk:(CGSize)size {
    CGRect others[16];
    int n = 0;
    for (NSNumber *x in OnlineDisplays()) {
        CGDirectDisplayID d = x.unsignedIntValue;
        if (d == pvm || d == _desk.displayID || n >= 16 || CGDisplayMirrorsDisplay(d) != kCGNullDirectDisplay) continue;
        others[n++] = CGDisplayBounds(d);
    }
    return PlanLayout(others, n, _home, size, signal);
}

- (void)stepWithoutPVM {
    double now = Now();
    if (_desk || _overlay.running) {   // a display that is only switching modes comes straight back
        if (_lostAt == 0) _lostAt = now;
        if (now - _lostAt < 4) { [self soon:0.5]; return; }
    }
    [self takeDown];
    if (_attachUntil > 0) {
        if (now < _attachUntil) { [self soon:0.7]; return; }
        _attachUntil = 0;
        _newAdapter = nil;
        SetEDID(_attachIndex, nil);
        [self stop:@"写入 EDID 后 20 秒内侬没有出现，已还原那一路"];
        return;
    }
    if (_paused) { [self stop:@"转接器已还原，点“连接侬”重新接管"]; return; }
    if (!_asked && ![_store boolForKey:@"autoConnect"]) { [self stop:@"没有连接"]; return; }
    if (!_asked && _writes >= 3) { [self stop:@"试了几次都没连上侬，检查接线后点“连接侬”"]; return; }
    int i = FindAdapterIndex(nil);
    if (i > 0) [self attach:i];
    else if (_asked) [self chooseAdapter:nil];
    else [self stop:i < 0 ? @"有不止一个输出像侬的转接器，要手动选" : @"没有看到侬的转接器"];
}

- (void)attach:(int)index {
    _attachIndex = index;
    _writes++;
    if (!SetEDID(index, _edid)) { [self stop:@"EDID 写不进去，拔插一次转接器再试"]; return; }
    _attachUntil = Now() + 20;
    [self soon:1];
}

// ---------------------------------------------------------------- the picture

// Settings only: cheap enough for every move of a slider.
- (void)redraw:(CGDirectDisplayID)pvm {
    Adjust a = self.adjust;
    CGSize signal = self.wantedSignal;
    if (_desk) [_overlay setUniforms:MakeUniforms(a, signal, _desk.size, self.aspect)];
    else [_mask cover:pvm perRow:LinesPerRow((int)signal.height, a.look) dark:a.dark];
    ApplyTransfer(pvm, a);
}

- (BOOL)present:(CGDirectDisplayID)pvm {
    if (_desk) {
        [_mask close];
        if (!_overlay) {
            NSString *why = nil;
            _overlay = [[Overlay alloc] initWithError:&why];
            if (!_overlay) { [self takeDown]; [self stop:why ?: @"显卡初始化失败"]; return NO; }
            __weak App *me = self;
            _overlay.failed = ^(NSString *reason) { [me overlayFailed:reason]; };
        }
        [_overlay cover:pvm];
        [self redraw:pvm];
        if (!_overlay.running || _shownDesk != _desk.displayID || !CGSizeEqualToSize(_shownSize, _desk.size)) {
            _shownDesk = _desk.displayID;
            _shownSize = _desk.size;
            [_overlay show:_shownDesk size:_shownSize];
        }
        [_guard keepOut:pvm toward:_desk.displayID];
    } else {
        [_overlay close];
        [_guard stop];
        [self redraw:pvm];
    }
    return YES;
}

- (void)overlayFailed:(NSString *)why {
    NSLog(@"capture stopped: %@", why);
    _shownDesk = 0;
    if (_asleep) return;          // waking up starts it again
    if (Now() - _brokeAt > 60) _breaks = 0;
    _brokeAt = Now();
    if (++_breaks > 5) {
        [self takeDown];
        [self stop:[@"抓屏总是中断：" stringByAppendingString:why ?: @""]];
        return;
    }
    [self performSelector:@selector(begin) withObject:nil afterDelay:1.5];
}

- (void)changed:(Adjust)a {      // from the panel, many times a second
    [self setAdjust:a];
    CGDirectDisplayID pvm = PVMOnline();
    if (pvm && _phase != Stopped) [self redraw:pvm];
}

// ---------------------------------------------------------------- when displays change by themselves

- (void)displaysChanged {
    if (_phase == Working || _asleep) return;    // step is looking anyway, or will be
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkDisplays) object:nil];
    [self performSelector:@selector(checkDisplays) withObject:nil afterDelay:1 inModes:@[NSRunLoopCommonModes]];
}

- (void)checkDisplays {
    if (_phase == Working || _asleep) return;
    NSArray *online = [OnlineDisplays() sortedArrayUsingSelector:@selector(compare:)];
    CGDirectDisplayID pvm = PVMOnline();
    if (_phase == Stopped) {
        // Something was plugged in or came back.
        if (![online isEqual:_known]) { _known = online; [self begin]; }
        return;
    }
    if (!pvm || ![online isEqual:_known]) { [self begin]; return; }

    CGSize now = CGDisplayBounds(pvm).size;
    if (CGSizeEqualToSize(now, self.wantedSignal)) { [self present:pvm]; return; }   // only moved
    if (Now() - _readyAt < 8) {                  // too soon to be a person: macOS snapped back
        if (++_reverts > 3) { [self stop:@"macOS 一直把分辨率改回去"]; return; }
        [self begin];
        return;
    }
    // Someone picked another resolution elsewhere. Follow if it is one of ours, else step aside.
    for (NSNumber *f in @[@720, @480]) {
        if (![Signals(f.intValue) containsObject:Key(now)]) continue;
        [_store setInteger:f.intValue forKey:@"family"];
        [_store setObject:Key(now) forKey:[self key:@"signal"]];
        [self begin];
        return;
    }
    [self takeDown];
    [self stop:[NSString stringWithFormat:@"侬被切到了 %@，点“连接侬”可以切回来", Text(now)]];
}

// ---------------------------------------------------------------- menu

- (NSString *)summary {
    CGSize desk = _desk ? _desk.size : CGSizeZero, signal = self.wantedSignal;
    NSString *s = self.family == 480 ? [NSString stringWithFormat:@"480p（%@）", Text(signal)]
                                     : [NSString stringWithFormat:@"720p（%@）", Text(signal)];
    if (desk.width == 0) return [s stringByAppendingString:@"，直通"];
    s = [s stringByAppendingFormat:@"，桌面 %@", Text(desk)];
    return _overlay.delay > 0 ? [s stringByAppendingFormat:@"，延迟 %.0f 毫秒", _overlay.delay * 1000] : s;
}

- (NSMenuItem *)add:(NSString *)title to:(NSMenu *)menu action:(SEL)action {
    NSMenuItem *i = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    i.target = self;
    i.enabled = action != NULL;
    return i;
}

- (NSMenu *)submenu:(NSString *)title in:(NSMenu *)menu {
    NSMenu *m = [[NSMenu alloc] initWithTitle:title];
    m.autoenablesItems = NO;
    NSMenuItem *i = [menu addItemWithTitle:title action:NULL keyEquivalent:@""];
    i.submenu = m;
    i.enabled = YES;
    return m;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != _item.menu) return;
    [menu removeAllItems];
    CGDirectDisplayID pvm = PVMOnline();
    int family = self.family;
    CGSize desk = self.wantedDesk;

    [self add:_problem ?: (_phase == Working ? @"正在切换……" : self.summary) to:menu action:NULL];
    if (desk.width > 0 && !self.mayCapture) [self add:@"打开“录屏”权限……" to:menu action:@selector(askCapture:)];
    [menu addItem:NSMenuItem.separatorItem];
    [self add:pvm ? @"重新连接侬" : @"连接侬" to:menu action:@selector(connect:)];
    [menu addItem:NSMenuItem.separatorItem];

    NSMenu *m = [self submenu:@"信号" in:menu];
    NSString *signal = Key(self.wantedSignal);
    NSDictionary *names = @{@"960x720": @"720p　960×720", @"1280x720": @"720p　1280×720",
                            @"1920x480": @"480p　1920×480", @"1440x480": @"480p　1440×480", @"1360x480": @"480p　1360×480"};
    for (NSString *s in Signals(720)) {
        NSMenuItem *i = [self add:names[s] to:m action:@selector(pickSignal:)];
        i.representedObject = s;
        i.state = family == 720 && [signal isEqual:s];
    }
    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *autoItem = [self add:@"480p　按桌面自动选" to:m action:@selector(pickSignal:)];
    autoItem.representedObject = @"auto";
    autoItem.state = self.automaticSignal;
    for (NSString *s in Signals(480)) {
        NSMenuItem *i = [self add:names[s] to:m action:@selector(pickSignal:)];
        i.representedObject = s;
        i.state = family == 480 && !self.automaticSignal && [signal isEqual:s];
    }

    m = [self submenu:@"桌面" in:menu];
    NSMenuItem *direct = [self add:family == 480 ? @"直通（画面会被压扁）" : @"直通" to:m action:@selector(pickDesk:)];
    direct.representedObject = @"direct";
    direct.state = desk.width == 0;
    for (NSArray<NSValue *> *group in @[Desk.sizes43, Desk.sizes169]) {
        [m addItem:NSMenuItem.separatorItem];
        [self add:group == Desk.sizes43 || [group isEqual:Desk.sizes43] ? @"LoDPI　4:3" : @"LoDPI　16:9" to:m action:NULL];
        for (NSValue *v in group) {
            CGSize s = v.sizeValue;
            int lines = family == 480 ? 480 : 720;
            NSString *note = s.height == lines ? @"　一行对一行" : s.height == 2 * lines ? @"　两行合一行" : @"";
            NSMenuItem *i = [self add:[Text(s) stringByAppendingString:note] to:m action:@selector(pickDesk:)];
            i.representedObject = Key(s);
            i.state = CGSizeEqualToSize(s, desk);
        }
    }

    m = [self submenu:@"侬的画面形状" in:menu];
    BOOL wide = self.aspect > 1.5;
    NSMenuItem *four = [self add:@"4:3" to:m action:@selector(pickShape:)], *sixteen = [self add:family == 480 ? @"16:9（侬的 16:9 键亮着）" : @"16:9" to:m action:@selector(pickShape:)];
    sixteen.tag = 1;
    four.state = !wide;
    sixteen.state = wide;

    m = [self submenu:@"扫描线" in:menu];
    Adjust a = self.adjust;
    for (NSNumber *n in @[@0, @240, @360]) {
        BOOL fits = n.intValue == 0 || LinesPerRow((int)self.wantedSignal.height, n.intValue) > 0;
        NSMenuItem *i = [self add:n.intValue ? [NSString stringWithFormat:@"%@ 线", n] : @"关" to:m action:fits ? @selector(pickLook:) : NULL];
        i.tag = n.intValue;
        i.state = a.look == n.intValue;
    }
    [menu addItem:NSMenuItem.separatorItem];

    [self add:@"画面调节……" to:menu action:@selector(showPanel:)];
    m = [self submenu:@"预设" in:menu];
    NSDictionary *presets = [_store dictionaryForKey:@"presets"];
    [self add:@"原样" to:m action:@selector(usePreset:)];
    for (NSString *name in [presets.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        [self add:name to:m action:@selector(usePreset:)].representedObject = name;
    }
    [m addItem:NSMenuItem.separatorItem];
    [self add:@"把现在的调节存为预设……" to:m action:@selector(savePreset:)];
    if (presets.count) {
        NSMenu *del = [self submenu:@"删除预设" in:m];
        for (NSString *name in [presets.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
            [self add:name to:del action:@selector(deletePreset:)].representedObject = name;
        }
    }
    m = [self submenu:@"测试图" in:menu];
    for (NSArray *t in PatternWindow.patterns) [self add:t[0] to:m action:pvm ? @selector(showPattern:) : NULL].representedObject = t[1];
    [m addItem:NSMenuItem.separatorItem];
    [self add:@"关掉测试图" to:m action:@selector(hidePattern:)];

    int stray = _desk && pvm && _phase == Ready ? CountWindowsOn(pvm) : 0;
    if (stray) [self add:[NSString stringWithFormat:@"搬出被盖住的窗口（%d 个）", stray] to:menu action:@selector(rescue:)];
    [menu addItem:NSMenuItem.separatorItem];

    [self add:@"自动连接（拔插、唤醒之后）" to:menu action:@selector(toggleAuto:)].state = [_store boolForKey:@"autoConnect"];
    [self add:@"登录时打开" to:menu action:@selector(toggleLogin:)].state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
    [self add:@"手动选转接器……" to:menu action:@selector(chooseAdapter:)];
    [self add:@"还原转接器自己的 EDID" to:menu action:@selector(restoreAdapter:)];
    [menu addItem:NSMenuItem.separatorItem];
    [self add:@"退出" to:menu action:@selector(quit:)];
}

// ---------------------------------------------------------------- menu actions

- (void)connect:(id)sender {
    _paused = _asleep = NO;
    _asked = YES;
    _reverts = _breaks = _writes = 0;
    [self begin];
}

- (void)pickSignal:(NSMenuItem *)i {
    NSString *s = i.representedObject;
    int family = [s isEqual:@"auto"] || [s hasSuffix:@"x480"] ? 480 : 720;
    [_store setInteger:family forKey:@"family"];
    [_store setObject:s forKey:[self key:@"signal"]];
    [self settingsChanged];
}

- (void)pickDesk:(NSMenuItem *)i { [_store setObject:i.representedObject forKey:[self key:@"desk"]]; [self settingsChanged]; }
- (void)pickShape:(NSMenuItem *)i { [_store setBool:i.tag == 1 forKey:[self key:@"wide"]]; [self settingsChanged]; }

- (void)pickLook:(NSMenuItem *)i {
    Adjust a = self.adjust;
    a.look = (int)i.tag;
    [self changed:a];
    [self refreshPanel];
}

- (void)settingsChanged {
    _reverts = 0;
    if (self.wantedDesk.width > 0 && !self.mayCapture) [self askCapture:nil];
    [self refreshPanel];
    [self begin];
}

- (void)askCapture:(id)sender {
    if (self.mayCapture) { [self begin]; return; }
    NSAlert *a = [NSAlert new];
    a.messageText = @"LoDPI 桌面要用“录屏”权限";
    a.informativeText = @"软件要先读到虚拟屏的画面，才能拉伸后画到侬上。画面只在这台 Mac 里处理，不保存，也不上传。\n\n"
                        @"到“系统设置 → 隐私与安全性 → 录屏与系统录音”里打开 Non，再重新打开 Non。列表里已经有 Non 而且开着的话，先用减号删掉它，再重新打开一次：重新编译过的程序，系统会当成另一个程序。";
    [a addButtonWithTitle:@"打开系统设置"];
    [a addButtonWithTitle:@"以后再说"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    CGRequestScreenCaptureAccess();   // puts us on the list in Settings
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
}

- (void)showPanel:(id)sender {
    if (!_panel) {
        _panel = [AdjustPanel new];
        __weak App *me = self;
        _panel.changed = ^(Adjust a) { [me changed:a]; };
        _panel.pattern = ^(NSString *key) { [me patternNamed:key]; };
    }
    [self refreshPanel];
    [_panel show];
}

- (void)refreshPanel {
    [_panel setAdjust:self.adjust desk:self.wantedDesk.width > 0 && self.mayCapture lines:(int)self.wantedSignal.height];
}

- (void)usePreset:(NSMenuItem *)i {
    NSString *name = i.representedObject;
    [self changed:AdjustFromDictionary(name ? [_store dictionaryForKey:@"presets"][name] : nil)];
    [self refreshPanel];
}

- (void)savePreset:(id)sender {
    NSAlert *a = [NSAlert new];
    a.messageText = @"预设叫什么名字？";
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    f.placeholderString = @"例如：看片";
    a.accessoryView = f;
    [a addButtonWithTitle:@"保存"];
    [a addButtonWithTitle:@"取消"];
    a.window.initialFirstResponder = f;
    [NSApp activateIgnoringOtherApps:YES];
    NSString *name = [a runModal] == NSAlertFirstButtonReturn ? [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : @"";
    if (!name.length) return;
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[_store dictionaryForKey:@"presets"] ?: @{}];
    all[name] = AdjustToDictionary(self.adjust);
    [_store setObject:all forKey:@"presets"];
}

- (void)deletePreset:(NSMenuItem *)i {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[_store dictionaryForKey:@"presets"] ?: @{}];
    [all removeObjectForKey:i.representedObject];
    [_store setObject:all forKey:@"presets"];
}

- (void)patternNamed:(NSString *)key {
    CGDirectDisplayID d = _desk ? _desk.displayID : PVMOnline();
    if (!d) return;
    if (!_pattern) _pattern = [PatternWindow new];
    [_pattern show:key on:d];
}
- (void)showPattern:(NSMenuItem *)i { [self patternNamed:i.representedObject]; }
- (void)hidePattern:(id)sender { [_pattern close]; }

- (void)rescue:(id)sender {
    CGDirectDisplayID pvm = PVMOnline();
    if (pvm && _desk) MoveWindows(pvm, _desk.displayID);
}

- (void)toggleAuto:(id)sender { [_store setBool:![_store boolForKey:@"autoConnect"] forKey:@"autoConnect"]; }

- (void)toggleLogin:(id)sender {
    NSError *err = nil;
    SMAppService *me = SMAppService.mainAppService;
    BOOL ok = me.status == SMAppServiceStatusEnabled ? [me unregisterAndReturnError:&err] : [me registerAndReturnError:&err];
    if (!ok && err) { [NSApp activateIgnoringOtherApps:YES]; [[NSAlert alertWithError:err] runModal]; }
}

- (void)chooseAdapter:(id)sender {
    NSArray<NSString *> *names = OutputNames();
    NSAlert *a = [NSAlert new];
    if (!names.count) {
        a.messageText = @"Mac 没有看到任何外接输出";
        a.informativeText = @"检查转接器有没有插好。";
        [NSApp activateIgnoringOtherApps:YES];
        [a runModal];
        if (_phase != Ready) [self stop:@"没有外接输出"];
        return;
    }
    a.messageText = @"哪一路接着侬？";
    a.informativeText = @"选 USB-C 转 VGA 的那个转接器，不要选普通显示器：写错的那块屏会按侬的分辨率输出。选对之后会记住。";
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 300, 26) pullsDown:NO];
    for (NSUInteger i = 0; i < names.count; i++) {
        NSString *n = names[i].length ? names[i] : @"（没有名字）";
        [p.menu addItemWithTitle:[NSString stringWithFormat:@"%lu　%@", i + 1, n] action:NULL keyEquivalent:@""];
    }
    a.accessoryView = p;
    [a addButtonWithTitle:@"用这一路"];
    [a addButtonWithTitle:@"取消"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([a runModal] != NSAlertFirstButtonReturn) { if (_phase != Ready) [self stop:@"没有连接"]; return; }
    int index = (int)p.indexOfSelectedItem + 1;
    _newAdapter = AdapterIDs(index);     // read before writing: afterwards it is the PVM's
    _paused = NO;
    _phase = Working;
    _problem = nil;
    [self takeDown];
    [self attach:index];
}

- (void)restoreAdapter:(id)sender {
    int i = FindAdapterIndex(nil);
    [self takeDown];
    _paused = YES;
    if (i > 0) SetEDID(i, nil);
    ForgetAdapters();             // in case the wrong output had been picked by hand
    [self stop:i > 0 ? @"转接器已还原，点“连接侬”重新接管" : @"没有看到侬的转接器"];
}

// A squeezed 480-line desktop is no use without the overlay, so leave the PVM on 960×720.
- (void)quit:(id)sender {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    BOOL squeezed = self.family == 480 && _phase != Stopped;
    _phase = Working;
    [self takeDown];
    CGDirectDisplayID pvm = PVMOnline();
    if (squeezed && pvm) {
        Pause(1.2);
        int mode = FindMode(pvm, 960, 720);
        CGDisplayConfigRef cfg;
        if (mode >= 0 && CGBeginDisplayConfiguration(&cfg) == kCGErrorSuccess) {
            ConfigureMode(cfg, pvm, mode);
            CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
        }
    }
    [NSApp terminate:nil];
}
@end

int RunApp(void) {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    gAdaptersPath = [support stringByAppendingPathComponent:@"Non/adapters.txt"];
    NSApplication *app = NSApplication.sharedApplication;
    static App *delegate;
    delegate = [App new];
    app.delegate = delegate;
    app.activationPolicy = NSApplicationActivationPolicyAccessory;
    [app run];
    return 0;
}
