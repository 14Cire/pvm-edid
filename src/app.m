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
- (void)displaysChanged:(CGDisplayChangeSummaryFlags)flags;
@end

static void DisplaysChanged(CGDirectDisplayID d, CGDisplayChangeSummaryFlags flags, void *ctx) {
    if (!(flags & kCGDisplayBeginConfigurationFlag)) [(__bridge App *)ctx displaysChanged:flags];
}

@implementation App {
    NSStatusItem *_item;
    NSMenu *_menu;                // the same commands in the menu bar on the left
    dispatch_source_t _killed;
    NSUserDefaults *_store;
    NSData *_edid;

    Phase _phase;
    NSString *_problem;           // why we stopped, or what the user has to do
    BOOL _asked;                  // the user clicked: pick the adapter by hand if we cannot
    BOOL _paused;                 // the user restored the adapter's EDID: leave it alone
    BOOL _asleep;                 // displays are off: whatever is missing will be back

    double _attachUntil;          // EDID written, PVM expected by then; 0 = not waiting
    double _wroteAt;
    int _attachIndex;
    NSString *_newAdapter;        // to remember once it works
    int _writes;                  // EDIDs written since things last worked
    BOOL _rewrote;
    BOOL _wentAway;               // some display disconnected since the last EDID was written
    double _lostAt;

    NSData *_active;              // the EDID in use, as far as we can tell
    BOOL _blind;                  // the output does not report the timing we wrote: do not compare
    int _trial;                   // family whose new timing the user has not approved yet, 0 = none
    double _trialLater, _trialSync;
    int _question;                // seconds left to approve it

    int _tries, _steady, _placeTries, _reverts, _breaks;
    double _readyAt, _brokeAt;
    NSArray<NSNumber *> *_known;  // displays that were online when we settled

    Desk *_desk;
    BOOL _deskChanged;            // new or resized since the last display configuration
    BOOL _remade;
    double _deskUntil;
    CGRect _home;                 // the PVM's place when there is no virtual desktop
    Overlay *_overlay;
    CGDirectDisplayID _shownDesk;
    CGSize _shownSize;
    Mask *_mask;
    PointerGuard *_guard;
    MainWindow *_page;
    NSString *_pattern;           // key of the test pattern on the PVM, nil = none
}

// ---------------------------------------------------------------- settings

- (int)family { return [_store integerForKey:@"family"] == 480 ? 480 : 720; }
- (NSString *)key:(NSString *)name { return [NSString stringWithFormat:@"%@.%d", name, self.family]; }

// The virtual desktop picked in the menu, zero for none.
- (CGSize)wantedBase {
    CGSize s = ParseSize([_store stringForKey:[self key:@"desk"]]);
    return [Desk allows:s] ? s : CGSizeZero;
}

// What is left of it where the tube shows it.
- (CGSize)wantedDesk {
    CGSize base = self.wantedBase, s = base.width > 0 ? VisibleSize(base, self.aspect, self.adjust) : base;
    return [Desk allows:s] ? s : base;
}

- (BOOL)automaticSignal { return self.family == 480 && ![Signals(480) containsObject:[_store stringForKey:@"signal.480"] ?: @""]; }

- (CGSize)wantedSignal {
    if (self.automaticSignal) return BestSignal480(self.wantedBase);
    NSString *s = [_store stringForKey:[self key:@"signal"]];
    return ParseSize([Signals(self.family) containsObject:s ?: @""] ? s : @"960x720");
}

// Shape of the raster on the tube.
- (double)aspect { return [_store boolForKey:[self key:@"wide"]] ? 16.0 / 9 : 4.0 / 3; }

- (Adjust)adjust { return AdjustFromDictionary([_store dictionaryForKey:[self key:@"adjust"]]); }
- (void)setAdjust:(Adjust)a { [_store setObject:AdjustToDictionary(a) forKey:[self key:@"adjust"]]; }

- (BOOL)mayCapture { return CGPreflightScreenCaptureAccess(); }

// The EDID file with the line timing set by the user.
- (NSData *)wantedEDID {
    NSData *d = _edid;
    for (NSNumber *f in @[@480, @720]) {
        BOOL trial = _trial == f.intValue;
        d = Retime(d, f.intValue, trial ? _trialLater : [_store doubleForKey:[NSString stringWithFormat:@"later.%@", f]],
                   trial ? _trialSync : [_store doubleForKey:[NSString stringWithFormat:@"sync.%@", f]]);
    }
    return d;
}

// ---------------------------------------------------------------- start and stop

// Two of us would fight over the PVM. The one just opened wins, it may be a newer build.
static void ReplaceOtherInstances(void) {
    NSString *me = NSBundle.mainBundle.bundleIdentifier;
    if (!me) return;
    for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:me]) {
        if (a.processIdentifier == getpid()) continue;
        [a terminate];
        for (int i = 0; i < 50 && !a.terminated; i++) Pause(0.1);
        if (!a.terminated) [a forceTerminate];
        Pause(1);
    }
}

// Opened by “登录时打开”: stay out of the way.
static BOOL OpenedAtLogin(void) {
    NSAppleEventDescriptor *e = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    return e.eventID == kAEOpenApplication && [e paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    ReplaceOtherInstances();
    _store = NSUserDefaults.standardUserDefaults;
    [_store registerDefaults:@{@"family": @720, @"signal.720": @"960x720", @"signal.480": @"auto",
                               @"desk.720": @"direct", @"desk.480": @"640x480", @"autoConnect": @YES}];
    _mask = [Mask new];
    _guard = [PointerGuard new];

    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _item.button.image = Glyph();
    _item.menu = [NSMenu new];
    _item.menu.delegate = self;
    _item.menu.autoenablesItems = NO;
    [self buildMenuBar];

    _edid = LoadCGS() ? LoadEDID([NSBundle.mainBundle pathForResource:@"PVM-D14L5J_v3" ofType:@"bin"]) : nil;
    if (!_edid) { [self stop:@"程序文件不完整，或者这个版本的 macOS 换了接口"]; return; }

    CGDisplayRegisterReconfigurationCallback(DisplaysChanged, (__bridge void *)self);
    NSNotificationCenter *c = NSWorkspace.sharedWorkspace.notificationCenter;
    [c addObserver:self selector:@selector(woke) name:NSWorkspaceDidWakeNotification object:nil];
    [c addObserver:self selector:@selector(woke) name:NSWorkspaceScreensDidWakeNotification object:nil];
    [c addObserver:self selector:@selector(slept) name:NSWorkspaceScreensDidSleepNotification object:nil];
    [c addObserver:self selector:@selector(slept) name:NSWorkspaceWillSleepNotification object:nil];
    signal(SIGTERM, SIG_IGN);     // quit properly, whoever asks
    _killed = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_killed, ^{ [NSApp terminate:nil]; });
    dispatch_resume(_killed);
    [self begin];
    if (!OpenedAtLogin()) [self showPage:nil];
    // A rebuilt app counts as a new one for macOS and has to be let in again.
    if (self.wantedBase.width > 0 && !self.mayCapture) [self performSelector:@selector(askCapture:) withObject:nil afterDelay:1];
}

// Keep the virtual desktop through sleep, or every window on it would move to another screen.
- (void)slept {
    _asleep = YES;
    _pattern = nil;               // not something to leave on a tube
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

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)a { return YES; }

// A click on the icon in the Dock.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)v {
    if (_phase == Stopped) [self begin];     // perhaps it is there by now
    [self showPage:nil];
    return NO;
}

// A squeezed 480-line desktop is no use without the overlay, so leave the PVM on 960×720.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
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
    return NSTerminateNow;
}

- (void)soon:(double)delay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(step) object:nil];
    [self performSelector:@selector(step) withObject:nil afterDelay:delay inModes:@[NSRunLoopCommonModes]];
}

- (void)begin {
    if (_asleep || !_edid) return;
    _phase = Working;
    _problem = nil;
    _tries = _steady = _placeTries = 0;
    _rewrote = _remade = NO;
    [self refresh];
    [self soon:0.1];
}

- (void)stop:(NSString *)why {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(step) object:nil];
    _phase = Stopped;
    _problem = why;
    _asked = NO;
    _attachUntil = 0;
    NSLog(@"stopped: %@", why);
    if (_pattern) [self patternNamed:_pattern];   // it can do without the rest
    [self refresh];
    if (_trial) [self endTrial:NO];               // never leave the PVM on a timing nobody has seen working
}

- (NSString *)status { return _problem ?: _phase == Working ? @"正在切换……" : self.summary; }

- (void)refresh {
    _item.button.appearsDisabled = _phase != Ready;
    _item.button.toolTip = self.status;
    [self refreshPage];
    [_page refreshMenus];
}

- (void)takeDown {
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
    if (_attachUntil > 0 && !_wentAway) {        // a new EDID makes the display reconnect
        if (Now() - _wroteAt < 3) { [self soon:0.5]; return; }
        NSLog(@"the output did not react to the new EDID, taking the old one away first");
        _wentAway = YES;                         // once is enough
        SetEDID(_attachIndex, nil);
        Pause(2);
        SetEDID(_attachIndex, self.wantedEDID);
        _attachUntil = Now() + 20;
        [self soon:3];
        return;
    }
    _lostAt = 0;
    _asked = NO;
    if (_newAdapter) { RememberAdapter(_newAdapter); _newAdapter = nil; }

    CGSize signal = self.wantedSignal, size = self.wantedDesk;
    if (![self timingFits:signal]) {
        if (_rewrote) _blind = YES;
        else if ([self rewriteEDID]) return;
    }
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
        _deskChanged = YES;
        _deskUntil = Now() + 10;
        [self soon:0.8];
        return;
    }
    if (size.width > 0 && !CGSizeEqualToSize(_desk.size, size)) {
        [_overlay stop];                        // or it would show whatever lies around the new size
        if (![_desk resize:size]) { [self stop:[NSString stringWithFormat:@"macOS 不接受 %@ 的虚拟屏", Text(size)]]; return; }
        _deskChanged = YES;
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
    // macOS remembers a mode for each screen. Given a new size it may bring back an older one, such
    // as 800×600, inside of it: the desktop then fills only part of the screen, and the PVM's own
    // desktop shows up in the corner. So choose the mode, too, and have that remembered.
    int deskMode = _desk ? FindMode(desk, (uint32_t)size.width, (uint32_t)size.height) : -1;
    if (_desk && deskMode < 0) {
        if (_tries++ >= 5) { [self takeDown]; [self stop:[NSString stringWithFormat:@"macOS 不让虚拟屏用 %@", Text(size)]]; return; }
        if (_tries > 2) [_desk resize:size];
        [self soon:0.8];
        return;
    }
    BOOL deskOK = !_desk || (CurrentMode(desk) == deskMode && CGSizeEqualToSize(CGDisplayBounds(desk).size, size));

    // Signal, mirroring and places, changed together.
    int mode = FindMode(pvm, (uint32_t)signal.width, (uint32_t)signal.height);
    if (mode < 0) {
        if ([self rewriteEDID]) return;             // an older one was active
        [self stop:[NSString stringWithFormat:@"侬的模式列表里没有 %@", Text(signal)]];
        return;
    }
    Layout plan = [self planFor:pvm signal:signal desk:size];
    BOOL modeOK = CurrentMode(pvm) == mode;
    BOOL mirrored = CGDisplayIsInMirrorSet(pvm) || (_desk && CGDisplayIsInMirrorSet(desk));
    BOOL placed = !_desk || _placeTries >= 2 ||     // macOS may insist on its own idea; the pointer guard copes
                  (CGPointEqualToPoint(CGDisplayBounds(desk).origin, plan.desk) && CGPointEqualToPoint(CGDisplayBounds(pvm).origin, plan.pvm));
    if (modeOK && deskOK && !_deskChanged && !mirrored && placed) {
        if (_desk && !_remade && Overlaps(CGDisplayBounds(desk), CGDisplayBounds(pvm))) {
            NSLog(@"the displays overlap, making a new desktop");
            _remade = YES;
            [self takeDown];
            [self soon:1.2];
            return;
        }
        if (![self present:pvm]) return;
        if (++_steady < 3) { [self soon:0.8]; return; }   // macOS sometimes snaps back
        _phase = Ready;
        _problem = nil;
        _writes = 0;
        _attachUntil = 0;
        _readyAt = Now();
        _known = [OnlineDisplays() sortedArrayUsingSelector:@selector(compare:)];
        NSData *now = _blind ? nil : PVMEDID();
        LineTiming t = TimingOf(now, (int)signal.width, (int)signal.height);
        _active = t.clock > 0 ? now : self.wantedEDID;
        if (t.clock == 0) t = TimingOf(_active, (int)signal.width, (int)signal.height);
        NSLog(@"ready: %@; front porch %.2f, sync %.2f, back porch %.2f µs%s", self.summary, t.front, t.sync, t.back, _active == now ? "" : " (assumed)");
        if (_trial && !_question) {
            _question = 16;
            [self countDown];
        }
        [self refresh];
        return;
    }
    _steady = 0;
    if (_tries++ >= 5) { [self stop:@"macOS 一直把设置改回去，没能切过去"]; return; }
    if (modeOK && deskOK && !_deskChanged && !mirrored) _placeTries++;

    CGDisplayConfigRef cfg;
    if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) { [self soon:1]; return; }
    Unmirror(cfg, pvm);
    if (_desk) Unmirror(cfg, desk);
    if (!modeOK) ConfigureMode(cfg, pvm, mode);
    if (_desk) {
        if (!deskOK) ConfigureMode(cfg, desk, deskMode);
        CGConfigureDisplayOrigin(cfg, desk, (int32_t)plan.desk.x, (int32_t)plan.desk.y);
        CGConfigureDisplayOrigin(cfg, pvm, (int32_t)plan.pvm.x, (int32_t)plan.pvm.y);
    }
    CGError err = CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
    _deskChanged = NO;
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
    _wentAway = YES;
    [self parkWindows];
    if (now < _attachUntil) { [self soon:0.5]; return; }   // keep the desktop, its windows would scatter
    if (_attachUntil == 0 && (_desk || _overlay.running)) {
        if (_lostAt == 0) _lostAt = now;
        if (now - _lostAt < 4) { [self soon:0.5]; return; }   // one that only switches modes comes straight back
    }
    [self takeDown];
    if (!_trial) _pattern = nil;
    if (_attachUntil > 0) {
        _attachUntil = 0;
        _newAdapter = nil;
        if (_trial) { [self endTrial:NO]; return; }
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
    if (!SetEDID(index, self.wantedEDID)) { [self stop:@"EDID 写不进去，拔插一次转接器再试"]; return; }
    _wentAway = YES;              // it was not there to begin with
    _attachUntil = Now() + 20;
    [self soon:1];
}

// Writes ours over what the PVM has now. It goes away for a moment. NO if that was tried already.
- (BOOL)rewriteEDID {
    int i = _rewrote || _writes++ >= 3 ? 0 : FindAdapterIndex(nil);
    _rewrote = YES;
    if (i <= 0) return NO;
    [self parkWindows];
    _wentAway = NO;
    if (!SetEDID(i, self.wantedEDID)) return NO;
    _attachIndex = i;
    _wroteAt = Now();
    _attachUntil = _wroteAt + 20;
    [self soon:1];
    return YES;
}

// ---------------------------------------------------------------- line timing

- (BOOL)timingFits:(CGSize)signal {
    if (_blind) return YES;
    LineTiming is = TimingOf(PVMEDID(), (int)signal.width, (int)signal.height), want = TimingOf(self.wantedEDID, (int)signal.width, (int)signal.height);
    return is.clock == 0 || (is.front == want.front && is.sync == want.sync);
}

// Nobody can tell in advance whether the PVM locks to a new timing, so it has to be approved.
- (void)tryLater:(double)later sync:(double)sync {
    if (_phase != Ready || _trial) return;
    _blind = NO;
    _writes = 0;
    if (later == 0 && sync == 0) {               // as in the file: known to work
        [_store removeObjectForKey:[self key:@"later"]];
        [_store removeObjectForKey:[self key:@"sync"]];
    } else {
        _trial = self.family;
        _trialLater = later;
        _trialSync = sync;
    }
    [self begin];
}

- (void)countDown {
    if (!_trial || !_question) return;
    if (--_question == 0) { [self endTrial:NO]; return; }
    [self performSelector:@selector(countDown) withObject:nil afterDelay:1 inModes:@[NSRunLoopCommonModes]];
    [self refreshPage];
}

- (void)endTrial:(BOOL)keep {
    if (!_trial) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(countDown) object:nil];
    if (keep) {
        [_store setDouble:_trialLater forKey:[NSString stringWithFormat:@"later.%d", _trial]];
        [_store setDouble:_trialSync forKey:[NSString stringWithFormat:@"sync.%d", _trial]];
    }
    NSLog(@"new timing %s", keep ? "kept" : "undone");
    _trial = _question = 0;
    if (keep) { [self refreshPage]; return; }
    _blind = NO;
    _writes = 0;
    _asked = ![_store boolForKey:@"autoConnect"];   // or nothing would bring it back
    [self begin];
}

// ---------------------------------------------------------------- the picture

// Straight through, macOS draws the PVM's picture and only what can be laid over it counts.
- (Adjust)effective {
    Adjust a = self.adjust, b = kNeutral;
    if (_desk) return a;
    b.left = a.left;
    b.right = a.right;
    b.look = a.look;
    b.dark = a.dark;
    return b;
}

// Settings only: cheap enough for every move of a slider.
- (void)redraw:(CGDirectDisplayID)pvm {
    Adjust a = self.effective;
    CGSize signal = CGDisplayBounds(pvm).size;
    CGSize base = self.wantedBase;
    if (_desk && base.width > 0) [_overlay setUniforms:MakeUniforms(a, signal, base, self.aspect)];
    if (_pattern) [self drawPattern:signal adjust:a];
    else [_overlay setStill:NULL uniforms:(Uniforms){0}];
    if (_desk || _pattern) [_mask close];
    else [_mask cover:pvm perRow:LinesPerRow((int)signal.height, a.look) adjust:a];
    ApplyTransfer(pvm, self.adjust);
}

// A test pattern goes out in place of the desktop, through the same shader and settings.
- (void)drawPattern:(CGSize)signal adjust:(Adjust)a {
    if (PatternIsClamp(_pattern)) a = kNeutral;
    CGSize full = {2 * round(signal.height * self.aspect / 2), signal.height};
    PatternSpace s = {.size = VisibleSize(full, self.aspect, a), .visW = a.visW, .visH = a.visH, .desk = _desk ? self.wantedDesk : CGSizeZero};
    s.lineTime = TimingOf(_edid, (int)signal.width, (int)signal.height).active;
    Uniforms u = MakeUniforms(a, signal, full, self.aspect);
    if (PatternIsFrame(_pattern)) u.outside = 0.6f;
    CVPixelBufferRef picture = CreatePattern(_pattern, s);
    if (!picture) return;
    [_overlay setStill:picture uniforms:u];
    CVPixelBufferRelease(picture);
}

- (BOOL)present:(CGDirectDisplayID)pvm {
    if (_desk || _pattern) {
        if (!_overlay) {
            NSString *why = nil;
            _overlay = [[Overlay alloc] initWithError:&why];
            if (!_overlay) { _pattern = nil; [self takeDown]; [self stop:why ?: @"显卡初始化失败"]; return NO; }
            __weak App *me = self;
            _overlay.failed = ^(NSString *reason) { [me overlayFailed:reason]; };
        }
        [_overlay cover:pvm];
    } else {
        [_overlay close];
    }
    [self redraw:pvm];
    if (!_desk) {
        [_overlay stop];
        [_guard stop];
        return YES;
    }
    if (!_overlay.running || _shownDesk != _desk.displayID || !CGSizeEqualToSize(_shownSize, _desk.size)) {
        _shownDesk = _desk.displayID;
        _shownSize = _desk.size;
        [_overlay show:_shownDesk size:_shownSize];
    }
    [_guard keepOut:pvm toward:_desk.displayID];
    return YES;
}

// Without their display macOS would move them to another one.
- (void)parkWindows {
    [_overlay park];
    [_mask close];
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

- (void)changed:(Adjust)a {      // from the page, many times a second
    [self setAdjust:a];
    CGDirectDisplayID pvm = PVMOnline();
    if (pvm && (_phase != Stopped || _pattern)) [self redraw:pvm];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fitDesk) object:nil];
    [self performSelector:@selector(fitDesk) withObject:nil afterDelay:0.7 inModes:@[NSRunLoopCommonModes]];
    [self refreshPage];
}

// The picture follows a slider at once. The desktop itself is cut when the slider rests, and
// not under a test pattern: every new size makes macOS rearrange the windows.
- (void)fitDesk {
    if (_desk && !_pattern && _phase == Ready && !CGSizeEqualToSize(_desk.size, self.wantedDesk)) [self begin];
}

- (void)patternNamed:(NSString *)key {
    _pattern = key;
    CGDirectDisplayID pvm = PVMOnline();
    if (!pvm) _pattern = nil;
    else if (key || _phase != Stopped) [self present:pvm];
    else [_overlay close];
    [self fitDesk];
    [self refreshPage];
}

// ---------------------------------------------------------------- when displays change by themselves

- (void)displaysChanged:(CGDisplayChangeSummaryFlags)flags {
    if (flags & (kCGDisplayRemoveFlag | kCGDisplayAddFlag)) _wentAway = YES;
    if (!PVMOnline()) [self parkWindows];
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

static NSMenu *AddMenu(NSMenu *bar, NSString *title) {
    NSMenuItem *i = [bar addItemWithTitle:title action:NULL keyEquivalent:@""];
    return i.submenu = [[NSMenu alloc] initWithTitle:title];
}

- (void)buildMenuBar {
    NSMenu *bar = [NSMenu new], *m = AddMenu(bar, @"Non");
    [m addItemWithTitle:@"关于 Non" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:@"隐藏 Non" action:@selector(hide:) keyEquivalent:@"h"];
    [m addItemWithTitle:@"退出 Non" action:@selector(terminate:) keyEquivalent:@"q"];
    _menu = AddMenu(bar, @"侬");
    _menu.autoenablesItems = NO;
    _menu.delegate = self;
    m = AddMenu(bar, @"编辑");
    [m addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [m addItemWithTitle:@"拷贝" action:@selector(copy:) keyEquivalent:@"c"];
    [m addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [m addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    m = AddMenu(bar, @"窗口");
    [m addItemWithTitle:@"主窗口" action:@selector(showPage:) keyEquivalent:@"0"].target = self;
    [m addItemWithTitle:@"最小化" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [m addItemWithTitle:@"关闭" action:@selector(performClose:) keyEquivalent:@"w"];
    NSApp.windowsMenu = m;
    NSApp.mainMenu = bar;
}

// The choices, for a submenu here or a pop-up button in the window.
- (void)fill:(NSMenu *)m with:(int)which {
    int family = self.family;
    CGSize desk = self.wantedBase;
    if (which == SignalMenu) {
        NSString *signal = Key(self.wantedSignal);
        NSArray *rows = [Signals(720) arrayByAddingObjectsFromArray:@[@"", @"auto"]];
        for (NSString *s in [rows arrayByAddingObjectsFromArray:Signals(480)]) {
            if (!s.length) { [m addItem:NSMenuItem.separatorItem]; continue; }
            BOOL automatic = [s isEqual:@"auto"], small = automatic || [Signals(480) containsObject:s];
            NSMenuItem *i = [self add:automatic ? @"480p 自动" : [NSString stringWithFormat:@"%dp %@", small ? 480 : 720, Text(ParseSize(s))] to:m action:@selector(pickSignal:)];
            i.representedObject = s;
            i.state = automatic ? self.automaticSignal : family == (small ? 480 : 720) && !self.automaticSignal && [signal isEqual:s];
        }
    } else if (which == DeskMenu) {
        NSMenuItem *direct = [self add:family == 480 ? @"直通（画面会被压扁）" : @"直通" to:m action:@selector(pickDesk:)];
        direct.representedObject = @"direct";
        direct.state = desk.width == 0;
        NSArray<NSArray<NSValue *> *> *groups = @[Desk.sizes43, Desk.sizes169];
        for (int g = 0; g < 2; g++) {
            [m addItem:NSMenuItem.separatorItem];
            [self add:g ? @"LoDPI 16:9" : @"LoDPI 4:3" to:m action:NULL];
            for (NSValue *v in groups[g]) {
                CGSize s = v.sizeValue;
                NSString *note = s.height == family ? @" 一行对一行" : s.height == 2 * family ? @" 两行合一行" : @"";
                NSMenuItem *i = [self add:[Text(s) stringByAppendingString:note] to:m action:@selector(pickDesk:)];
                i.representedObject = Key(s);
                i.state = CGSizeEqualToSize(s, desk);
            }
        }
    } else if (which == ShapeMenu) {
        for (int wide = 0; wide < 2; wide++) {
            NSMenuItem *i = [self add:wide ? @"16:9" : @"4:3" to:m action:@selector(pickShape:)];
            i.tag = wide;
            i.state = wide == (self.aspect > 1.5);
        }
    } else if (which == LookMenu) {
        for (NSNumber *n in @[@0, @240, @360]) {
            BOOL fits = n.intValue == 0 || LinesPerRow((int)self.wantedSignal.height, n.intValue) > 0;
            NSMenuItem *i = [self add:n.intValue ? [NSString stringWithFormat:@"%@ 线", n] : @"关" to:m action:fits ? @selector(pickLook:) : NULL];
            i.tag = n.intValue;
            i.state = self.adjust.look == n.intValue;
        }
    } else if (which == PresetMenu) {
        NSArray *names = [[_store dictionaryForKey:@"presets"].allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        [self add:@"原样" to:m action:@selector(usePreset:)];
        for (NSString *name in names) [self add:name to:m action:@selector(usePreset:)].representedObject = name;
        [m addItem:NSMenuItem.separatorItem];
        [self add:@"把现在的调节存为预设……" to:m action:@selector(savePreset:)];
        if (names.count) {
            NSMenu *del = [self submenu:@"删除预设" in:m];
            for (NSString *name in names) [self add:name to:del action:@selector(deletePreset:)].representedObject = name;
        }
    }
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    CGDirectDisplayID pvm = PVMOnline();
    [self add:self.status to:menu action:NULL];
    if (self.wantedBase.width > 0 && !self.mayCapture) [self add:@"打开“录屏”权限……" to:menu action:@selector(askCapture:)];
    [menu addItem:NSMenuItem.separatorItem];
    if (menu != _menu) [self add:@"打开主窗口" to:menu action:@selector(showPage:)];
    [self add:pvm ? @"重新连接侬" : @"连接侬" to:menu action:@selector(connect:)];
    if (_pattern) [self add:@"关掉测试图" to:menu action:@selector(hidePattern:)];
    int stray = _desk && pvm && _phase == Ready ? CountWindowsOn(pvm) : 0;
    if (stray) [self add:[NSString stringWithFormat:@"搬出被盖住的窗口（%d 个）", stray] to:menu action:@selector(rescue:)];
    [menu addItem:NSMenuItem.separatorItem];

    [self fill:[self submenu:@"信号" in:menu] with:SignalMenu];
    [self fill:[self submenu:@"桌面" in:menu] with:DeskMenu];
    [self fill:[self submenu:@"侬的画面形状" in:menu] with:ShapeMenu];
    [self fill:[self submenu:@"扫描线" in:menu] with:LookMenu];
    [self fill:[self submenu:@"预设" in:menu] with:PresetMenu];
    [menu addItem:NSMenuItem.separatorItem];

    [self add:@"自动连接（拔插、唤醒之后）" to:menu action:@selector(toggleAuto:)].state = [_store boolForKey:@"autoConnect"];
    [self add:@"登录时打开" to:menu action:@selector(toggleLogin:)].state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
    [self add:@"手动选转接器……" to:menu action:@selector(chooseAdapter:)];
    [self add:@"还原转接器自己的 EDID" to:menu action:@selector(restoreAdapter:)];
    if (menu == _menu) return;
    [menu addItem:NSMenuItem.separatorItem];
    [self add:@"退出 Non" to:menu action:@selector(terminate:)].target = NSApp;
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
    [self endTrial:NO];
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
}

- (void)settingsChanged {
    _reverts = 0;
    if (self.wantedBase.width > 0 && !self.mayCapture) [self askCapture:nil];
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

- (void)showPage:(id)sender {
    if (!_page) {
        _page = [MainWindow new];
        __weak App *me = self;
        _page.connect = ^{ [me connect:nil]; };
        _page.fill = ^(NSMenu *m, int which) { [me fill:m with:which]; };
        _page.changed = ^(Adjust a) { [me changed:a]; };
        _page.pattern = ^(NSString *key) { [me patternNamed:key]; };
        _page.timing = ^(double later, double sync) { [me tryLater:later sync:sync]; };
        _page.answer = ^(BOOL keep) { [me endTrial:keep]; };
        _page.wantsDesk = ^{ [me useDesk]; };
    }
    [self refreshPage];
    [_page showAwayFrom:@[@(PVMOnline()), @(_desk.displayID)]];
}

- (void)refreshPage {
    if (!_page) return;
    CGSize signal = self.wantedSignal, base = self.wantedBase;
    int w = (int)signal.width, h = (int)signal.height;
    Adjust a = self.effective;
    CGRect picture = {CGPointZero, signal};
    if (_desk && base.width > 0) picture = PictureFrame(MakeUniforms(a, signal, base, self.aspect));
    PageState s = {
        .online = PVMOnline() != 0, .ready = _phase == Ready, .desk = base.width > 0 && (_desk || self.mayCapture), .size = self.wantedDesk, .lines = h,
        .standard = TimingOf(_edid, w, h), .now = TimingOf(_active ?: _edid, w, h), .question = _question,
    };
    s.left = MAX(CGRectGetMinX(picture) / w, a.left) * s.standard.active;
    s.right = MAX(1 - CGRectGetMaxX(picture) / w, a.right) * s.standard.active;
    [_page setAdjust:self.adjust state:s pattern:_pattern status:self.status];
}

// What the page offers when a setting needs a virtual desktop: the one closest to going straight through.
- (void)useDesk {
    [_store setObject:self.family == 480 ? @"640x480" : @"960x720" forKey:[self key:@"desk"]];
    [self settingsChanged];
}

// A preset is a look. How the picture sits on this tube stays as it is.
- (void)usePreset:(NSMenuItem *)i {
    NSString *name = i.representedObject;
    Adjust a = AdjustFromDictionary(name ? [_store dictionaryForKey:@"presets"][name] : nil);
    [self changed:WithPlacementOf(a, self.adjust)];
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

- (void)hidePattern:(id)sender { [self patternNamed:nil]; }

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

@end

int RunApp(void) {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    gAdaptersPath = [support stringByAppendingPathComponent:@"Non/adapters.txt"];
    NSApplication *app = NSApplication.sharedApplication;
    static App *delegate;
    delegate = [App new];
    app.delegate = delegate;
    app.activationPolicy = NSApplicationActivationPolicyRegular;
    [app run];
    return 0;
}
