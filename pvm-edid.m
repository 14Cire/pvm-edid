// pvm-edid: helper for a Sony PVM-D14L5J behind a USB-C→VGA adapter on Apple Silicon.
// The EDID override follows the approach of danii1's force-edid
// (gist.github.com/danii1/99fa5f849a4d42807418259abfbf03d5).
//
//   list / apply / reset   custom EDID on one external output (private IOAVService API).
//                          force-edid writes every external display; this one
//                          touches only the output you pick (or the adapter it finds).
//   attach                 find the adapter by its own EDID and apply ours to it.
//   find / ids             index of the adapter; an output's EDID vendor/product/name.
//                          pvm-auto.command saves the latter to adapters.txt (next to
//                          this program) so that a new adapter is recognised next time.
//   present                exit 0 if the PVM (our EDID) is online, 1 if not. Silent.
//   extend                 switch the PVM to one resolution as an extended desktop.
//   modes / setmode        list and switch the PVM's modes, including ones macOS hides,
//                          via the private CGS calls that displayplacer also uses.
//
// The EDID override is not persistent: run it again after a reboot or replug.

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <unistd.h>

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceCopyEDID(IOAVServiceRef service, CFDataRef *edidData);
extern IOReturn IOAVServiceSetVirtualEDIDMode(IOAVServiceRef service, uint32_t mode, CFDataRef edidData);

// The first adapter's own EDID ("SYN", product 0x3000) and the one we write ("SNY", 0xD145).
enum { kAdapterVendor = 0x4F2E, kAdapterModel = 0x3000, kPVMVendor = 0x4DD9, kPVMModel = 0xD145 };

// ---------------------------------------------------------------- EDID helpers

// Monitor name from the 0xFC descriptor of an EDID base block, or nil.
static NSString *EDIDName(NSData *d) {
    if (d.length < 128) return nil;
    const uint8_t *b = (const uint8_t *)d.bytes;
    for (int i = 0; i < 4; i++) {
        const uint8_t *x = b + 54 + 18 * i;
        if (x[0] == 0 && x[1] == 0 && x[3] == 0xFC) {
            NSUInteger len = 0;
            while (len < 13 && x[5 + len] != '\n') len++;
            NSString *s = [[NSString alloc] initWithBytes:x + 5 length:len encoding:NSISOLatin1StringEncoding];
            return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
    }
    return nil;
}

// Manufacturer and product code, numbered the way CGDisplayVendorNumber/ModelNumber do.
static BOOL EDIDIDs(NSData *d, uint16_t *vendor, uint16_t *model) {
    static const uint8_t header[8] = {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    if (d.length < 128) return NO;
    const uint8_t *b = (const uint8_t *)d.bytes;
    if (memcmp(b, header, 8) != 0) return NO;
    *vendor = (uint16_t)((b[8] << 8) | b[9]);
    *model = (uint16_t)(b[10] | (b[11] << 8));
    return YES;
}

static NSData *LoadEDID(const char *path) {
    NSData *edid = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
    if (!edid || edid.length == 0 || edid.length % 128 != 0) {
        fprintf(stderr, "Cannot read a valid EDID file: %s\n", path);
        return nil;
    }
    return edid;
}

// Adapters added by the user, one per line: "0xVVVV 0xMMMM name".
static NSString *gAdaptersPath;

static BOOL IsSavedAdapter(uint16_t vendor, uint16_t model) {
    FILE *f = gAdaptersPath ? fopen(gAdaptersPath.UTF8String, "r") : NULL;
    if (!f) return NO;
    char line[256];
    BOOL hit = NO;
    while (!hit && fgets(line, sizeof line, f)) {
        unsigned v = 0, m = 0;
        hit = sscanf(line, "%x %x", &v, &m) == 2 && v == vendor && m == model;
    }
    fclose(f);
    return hit;
}

// ---------------------------------------------------------------- IOAVService side

typedef void (^ServiceBlock)(int index, NSString *loc, IOAVServiceRef av, NSData *edid);

// Calls `block` once per external output, numbered from 1 in IORegistry order
// (av is NULL if the output cannot be opened). Returns the count, or -1 on error.
static int ForEachExternalService(ServiceBlock block) {
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) != KERN_SUCCESS) {
        fprintf(stderr, "Cannot find DCPAVServiceProxy services.\n");
        return -1;
    }
    io_service_t svc;
    int index = 0;
    while ((svc = IOIteratorNext(it)) != IO_OBJECT_NULL) {
        CFTypeRef locRef = IORegistryEntrySearchCFProperty(svc, kIOServicePlane, CFSTR("Location"),
                                                           kCFAllocatorDefault, kIORegistryIterateRecursively);
        id locObj = CFBridgingRelease(locRef);
        NSString *loc = [locObj isKindOfClass:[NSString class]] ? (NSString *)locObj : nil;
        if (loc && [loc isEqualToString:@"Embedded"]) { IOObjectRelease(svc); continue; }
        index++;

        IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, svc);
        NSData *cur = nil;
        if (av) {
            CFDataRef curRef = NULL;
            if (IOAVServiceCopyEDID(av, &curRef) == kIOReturnSuccess && curRef) cur = CFBridgingRelease(curRef);
        }
        block(index, loc, av, cur);
        if (av) CFRelease(av);
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
    return index;
}

// The external output that drives the PVM: the one whose EDID is a known adapter's (built in
// or listed in adapters.txt), is already ours, or is named "Non…" or "DP2…". Failing that,
// an output with no EDID, but only if it is the sole external output: next to a normal
// monitor it could just as well be an idle port.
// Returns its index, 0 if there is none, -1 if more than one fits.
// `report` receives one line per external output.
static int FindAdapterIndex(NSMutableArray<NSString *> *report) {
    __block int strong = 0, strongIdx = 0, emptyIdx = 0;
    int total = ForEachExternalService(^(int index, NSString *loc, IOAVServiceRef av, NSData *cur) {
        uint16_t v = 0, m = 0;
        BOOL hasIDs = EDIDIDs(cur, &v, &m);
        NSString *name = EDIDName(cur);
        NSString *lower = name.lowercaseString;
        BOOL pvm = hasIDs && v == kPVMVendor && m == kPVMModel;
        BOOL adapter = hasIDs && v == kAdapterVendor && m == kAdapterModel;
        BOOL saved = hasIDs && IsSavedAdapter(v, m);
        BOOL named = lower != nil && ([lower hasPrefix:@"non"] || [lower hasPrefix:@"dp2"]);
        if (av && (pvm || adapter || saved || named)) { strong++; strongIdx = index; }
        else if (av && cur.length == 0) emptyIdx = index;

        NSString *tag = !av                 ? @"  (cannot open)"
                      : pvm                 ? @"  <- PVM EDID active"
                      : (adapter || saved)  ? @"  <- known VGA adapter"
                      : named               ? @"  <- VGA adapter (by name)"
                                            : @"";
        [report addObject:[NSString stringWithFormat:@"[%d] %@  EDID %lu bytes  vendor 0x%04x model 0x%04x  name: %@%@",
                           index, loc ?: @"?", (unsigned long)cur.length, v, m,
                           name.length ? name : @"(none)", tag]];
    });
    if (total <= 0) return 0;
    if (strong > 0) return strong == 1 ? strongIdx : -1;
    return total == 1 ? emptyIdx : 0;
}

// Prints "0xVVVV 0xMMMM name" for one external output, in the adapters.txt format.
// Fails if it has no EDID of its own to recognise it by.
static int PrintIDs(int target) {
    __block int rc = 1;
    ForEachExternalService(^(int index, NSString *loc, IOAVServiceRef av, NSData *cur) {
        uint16_t v = 0, m = 0;
        if (index != target || !EDIDIDs(cur, &v, &m)) return;
        if ((v == 0 && m == 0) || (v == kPVMVendor && m == kPVMModel)) return;
        NSString *name = EDIDName(cur);
        printf("0x%04x 0x%04x %s\n", v, m, name.length ? name.UTF8String : "(none)");
        rc = 0;
    });
    return rc;
}

// Writes `edid` to external output `target`, or restores its own EDID when `edid` is nil.
static BOOL SetEDID(int target, NSData *edid) {
    __block BOOL found = NO, ok = NO;
    ForEachExternalService(^(int index, NSString *loc, IOAVServiceRef av, NSData *cur) {
        if (index != target || !av) return;
        found = YES;
        IOReturn r = edid ? IOAVServiceSetVirtualEDIDMode(av, 1, (__bridge CFDataRef)edid)
                          : IOAVServiceSetVirtualEDIDMode(av, 0, NULL);
        if (r == kIOReturnSuccess) ok = YES;
        else fprintf(stderr, "[%d] Failed, IOReturn 0x%x\n", index, r);
    });
    if (!found) fprintf(stderr, "No external display with index %d that can be opened.\n", target);
    return ok;
}

// ---------------------------------------------------------------- CoreGraphics side

// Mode description layout from displayplacer (github.com/jakehilborn/displayplacer, src/Header.h,
// credited there to Phoenix Dev). MIT License, Copyright (c) 2015 jakehilborn.
typedef union {
    uint8_t rawData[0xDC];
    struct {
        uint32_t mode;
        uint32_t flags;
        uint32_t width;
        uint32_t height;
        uint32_t depth;
        uint32_t dc2[42];
        uint16_t dc3;
        uint16_t freq;
        uint32_t dc4[4];
        float density;
    } derived;
} ModeDesc;

typedef void (*CGSGetCurrentDisplayModeFn)(CGDirectDisplayID, int *);
typedef void (*CGSGetNumberOfDisplayModesFn)(CGDirectDisplayID, int *);
typedef void (*CGSGetDisplayModeDescriptionOfLengthFn)(CGDirectDisplayID, int, ModeDesc *, int);
typedef void (*CGSConfigureDisplayModeFn)(CGDisplayConfigRef, CGDirectDisplayID, int);

static CGSGetCurrentDisplayModeFn pGetCurrent;
static CGSGetNumberOfDisplayModesFn pGetCount;
static CGSGetDisplayModeDescriptionOfLengthFn pGetDesc;
static CGSConfigureDisplayModeFn pConfigure;

static void *FindSymbol(void *lib, const char *name) {
    void *f = lib ? dlsym(lib, name) : NULL;
    return f ? f : dlsym(RTLD_DEFAULT, name);
}

static BOOL LoadCGS(void) {
    void *lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    pGetCurrent = (CGSGetCurrentDisplayModeFn)FindSymbol(lib, "CGSGetCurrentDisplayMode");
    pGetCount = (CGSGetNumberOfDisplayModesFn)FindSymbol(lib, "CGSGetNumberOfDisplayModes");
    pGetDesc = (CGSGetDisplayModeDescriptionOfLengthFn)FindSymbol(lib, "CGSGetDisplayModeDescriptionOfLength");
    pConfigure = (CGSConfigureDisplayModeFn)FindSymbol(lib, "CGSConfigureDisplayMode");
    if (pGetCurrent && pGetCount && pGetDesc && pConfigure) return YES;
    fprintf(stderr, "Cannot load the private display-mode functions from SkyLight.\n");
    return NO;
}

// Waits while letting CoreGraphics process display-change notifications.
static void Pause(double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    double left;
    while ((left = [end timeIntervalSinceNow]) > 0) {
        if (CFRunLoopRunInMode(kCFRunLoopDefaultMode, left, false) == kCFRunLoopRunFinished) usleep(100000);
    }
}

static CGDirectDisplayID PVMOnline(void) {
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetOnlineDisplayList(16, ids, &n) != kCGErrorSuccess) return 0;
    for (uint32_t i = 0; i < n; i++) {
        if (CGDisplayVendorNumber(ids[i]) == kPVMVendor && CGDisplayModelNumber(ids[i]) == kPVMModel) return ids[i];
    }
    return 0;
}

// After an EDID change the display drops out for a few seconds, so keep looking.
static CGDirectDisplayID WaitForPVM(int seconds) {
    for (int t = 0; t < seconds; t++) {
        CGDirectDisplayID d = PVMOnline();
        if (d) return d;
        if (t == 0) fprintf(stderr, "Waiting for the PVM display to come back...\n");
        Pause(1.0);
    }
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetOnlineDisplayList(16, ids, &n) != kCGErrorSuccess) n = 0;
    fprintf(stderr, "PVM display not found (EDID override not active?). Online displays:\n");
    for (uint32_t i = 0; i < n; i++) {
        fprintf(stderr, "  id %u  vendor 0x%04x  model 0x%04x%s\n", ids[i], CGDisplayVendorNumber(ids[i]),
                CGDisplayModelNumber(ids[i]), CGDisplayIsBuiltin(ids[i]) ? "  (built-in)" : "");
    }
    return 0;
}

static void GetMode(CGDirectDisplayID d, int i, ModeDesc *m) {
    memset(m, 0, sizeof *m);
    pGetDesc(d, i, m, 0xD4);
}

static void DescribeMode(CGDirectDisplayID d, int i, char *out, size_t len) {
    ModeDesc m;
    GetMode(d, i, &m);
    uint32_t f = m.derived.flags;
    snprintf(out, len, "%4ux%-4u %3uHz depth %-2u%s  flags 0x%08x%s%s%s",
             m.derived.width, m.derived.height, m.derived.freq, m.derived.depth,
             m.derived.density == 2.0f ? " HiDPI" : "      ", f,
             (f & 0x1) ? " valid" : "", (f & 0x2) ? " safe" : "", (f & 0x40) ? " interlaced" : "");
}

static BOOL IsSize(const ModeDesc *m, uint32_t w, uint32_t h) {
    return m->derived.width == w && m->derived.height == h && m->derived.density < 1.5f;
}

// Breaks any mirroring that involves the PVM, so it gets a desktop of its own.
static void UnmirrorPVM(CGDisplayConfigRef cfg, CGDirectDisplayID d) {
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetOnlineDisplayList(16, ids, &n) != kCGErrorSuccess) return;
    for (uint32_t i = 0; i < n; i++) {
        BOOL involved = ids[i] == d ? CGDisplayMirrorsDisplay(d) != kCGNullDirectDisplay
                                    : CGDisplayMirrorsDisplay(ids[i]) == d;
        if (involved) CGConfigureDisplayMirrorOfDisplay(cfg, ids[i], kCGNullDirectDisplay);
    }
}

static int ListModes(void) {
    if (!LoadCGS()) return 1;
    CGDirectDisplayID d = WaitForPVM(10);
    if (!d) return 1;
    int count = 0, cur = -1;
    pGetCount(d, &count);
    pGetCurrent(d, &cur);
    printf("PVM display id %u: %d modes\n", d, count);
    char line[160];
    for (int i = 0; i < count; i++) {
        DescribeMode(d, i, line, sizeof line);
        printf("  %3d: %s%s\n", i, line, i == cur ? "   <-- current" : "");
    }
    return 0;
}

static int SetMode(int idx) {
    if (!LoadCGS()) return 1;
    CGDirectDisplayID d = WaitForPVM(10);
    if (!d) return 1;
    int count = 0, before = -1;
    pGetCount(d, &count);
    pGetCurrent(d, &before);
    if (idx < 0 || idx >= count) { fprintf(stderr, "Mode %d does not exist (0..%d).\n", idx, count - 1); return 1; }
    char line[160];
    DescribeMode(d, idx, line, sizeof line);
    printf("Switching PVM to mode %d: %s\n", idx, line);

    CGDisplayConfigRef cfg;
    if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) { fprintf(stderr, "CGBeginDisplayConfiguration failed.\n"); return 1; }
    pConfigure(cfg, d, idx);
    CGError err = CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    printf("CGCompleteDisplayConfiguration returned %d\n", err);

    int now = -1;
    for (int t = 1; t <= 4; t++) {
        Pause(1.0);
        pGetCurrent(d, &now);
        printf("  after %ds: current mode %d\n", t, now);
    }
    if (now == idx) { printf("Mode %d is holding.\n", idx); return 0; }
    DescribeMode(d, now, line, sizeof line);
    printf("Mode did NOT hold; current is %d: %s (was %d before).\n", now, line, before);
    return 2;
}

// ---------------------------------------------------------------- one-step commands

// Applies the EDID to the adapter unless the PVM is already online (or `reapply`).
static int Attach(const char *path, BOOL reapply) {
    NSData *edid = LoadEDID(path);
    if (!edid) return 1;
    if (!reapply && PVMOnline()) {
        printf("PVM 已在线，自定义 EDID 仍然生效，跳过写入。\n");
        return 0;
    }
    NSMutableArray<NSString *> *report = [NSMutableArray array];
    int target = FindAdapterIndex(report);
    if (target <= 0) {
        if (target == 0) fprintf(stderr, "没找到转换头。确认它插在 Mac 上、中间的接口盒和 PVM 都开着。\n");
        else fprintf(stderr, "有不止一个输出像是转换头，为免改错，没有自动写入。\n");
        fprintf(stderr, "外接输出：\n");
        for (NSString *s in report) fprintf(stderr, "  %s\n", s.UTF8String);
        if (report.count == 0) fprintf(stderr, "  （一个都没有）\n");
        fprintf(stderr, "可以手动指定：./pvm-edid apply <编号> %s\n", path);
        return 1;
    }
    if (!SetEDID(target, edid)) return 1;
    printf("已把输出 [%d] 的 EDID 换成 %s。\n", target, path);
    return 0;
}

// Exit codes: 0 done, 1 PVM not found, 2 macOS refused or reverted, 3 no such mode.
static int Extend(uint32_t w, uint32_t h) {
    if (!LoadCGS()) return 1;
    CGDirectDisplayID d = WaitForPVM(5);
    if (!d) return 1;

    int count = 0, cur = -1;
    pGetCount(d, &count);
    pGetCurrent(d, &cur);
    ModeDesc m;
    BOOL sizeOK = NO;
    if (cur >= 0 && cur < count) { GetMode(d, cur, &m); sizeOK = IsSize(&m, w, h); }

    // Pick the target mode: keep the current one if it is already the right size,
    // otherwise the valid, non-HiDPI one with the highest refresh, then depth.
    int idx = cur;
    if (!sizeOK) {
        idx = -1;
        uint32_t bestFreq = 0, bestDepth = 0;
        for (int i = 0; i < count; i++) {
            GetMode(d, i, &m);
            if (!IsSize(&m, w, h) || !(m.derived.flags & 0x1)) continue;
            if (idx < 0 || m.derived.freq > bestFreq || (m.derived.freq == bestFreq && m.derived.depth > bestDepth)) {
                idx = i;
                bestFreq = m.derived.freq;
                bestDepth = m.derived.depth;
            }
        }
        if (idx < 0) {
            fprintf(stderr, "PVM 的模式列表里没有可用的 %ux%u（当前生效的 EDID 可能不是 v3）。\n", w, h);
            return 3;
        }
    }

    char line[160];
    BOOL mirrored = CGDisplayIsInMirrorSet(d);
    if (sizeOK && !mirrored) {
        DescribeMode(d, cur, line, sizeof line);
        printf("PVM 已经是 %ux%u 扩展桌面，无需改动。\n  %s\n", w, h, line);
        return 0;
    }
    DescribeMode(d, idx, line, sizeof line);
    printf("切换 PVM 到模式 %d%s：\n  %s\n", idx, mirrored ? "，并取消镜像" : "", line);

    int now = -1;
    for (int attempt = 1; attempt <= 2; attempt++) {
        CGDisplayConfigRef cfg;
        if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) {
            fprintf(stderr, "CGBeginDisplayConfiguration failed.\n");
            return 2;
        }
        UnmirrorPVM(cfg, d);
        pConfigure(cfg, d, idx);  // also when only unmirroring: leaving a mirror can change the mode
        // Permanent: macOS remembers the mode for this display and picks it next time.
        CGError err = CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
        if (err != kCGErrorSuccess) {
            fprintf(stderr, "macOS 拒绝了这个设置，CGError %d%s\n", err,
                    err == 1001 ? "（它认为这个模式无效）" : "");
            return 2;
        }
        // macOS sometimes snaps back after a moment, so check twice.
        Pause(3.0);
        pGetCurrent(d, &now);
        BOOL held = now == idx && !CGDisplayIsInMirrorSet(d);
        Pause(1.0);
        pGetCurrent(d, &now);
        held = held && now == idx && !CGDisplayIsInMirrorSet(d);
        if (held) {
            printf("完成：PVM 现在是 %ux%u 扩展桌面。\n", w, h);
            return 0;
        }
        if (attempt == 1) printf("macOS 把设置改回去了，再试一次……\n");
    }
    DescribeMode(d, now, line, sizeof line);
    fprintf(stderr, "没能保持住。当前模式 %d：%s%s\n", now, line, CGDisplayIsInMirrorSet(d) ? "（仍在镜像）" : "");
    return 2;
}

// ---------------------------------------------------------------- main

static void Usage(void) {
    fprintf(stderr, "Usage:\n"
                    "  pvm-edid attach <edid.bin> [--reapply]   find the adapter, apply the EDID\n"
                    "  pvm-edid extend <W>x<H>                  e.g. extend 960x720\n"
                    "  pvm-edid present                         exit 0 if the PVM is online\n"
                    "  pvm-edid list\n"
                    "  pvm-edid find                            print the adapter's index\n"
                    "  pvm-edid ids <index>                     print its EDID vendor, product, name\n"
                    "  pvm-edid apply <index> <edid.bin>\n"
                    "  pvm-edid reset [index]                   no index: the adapter it finds\n"
                    "  pvm-edid modes\n"
                    "  pvm-edid setmode <mode-number>\n");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { Usage(); return 1; }
        const char *cmd = argv[1];
        gAdaptersPath = [[[NSString stringWithUTF8String:argv[0]] stringByDeletingLastPathComponent]
                         stringByAppendingPathComponent:@"adapters.txt"];

        if (strcmp(cmd, "present") == 0 && argc == 2) return PVMOnline() ? 0 : 1;
        if (strcmp(cmd, "modes") == 0 && argc == 2) return ListModes();
        if (strcmp(cmd, "setmode") == 0 && argc == 3) return SetMode(atoi(argv[2]));

        if (strcmp(cmd, "attach") == 0 && (argc == 3 || argc == 4)) {
            BOOL reapply = argc == 4 && strcmp(argv[3], "--reapply") == 0;
            if (argc == 4 && !reapply) { Usage(); return 1; }
            return Attach(argv[2], reapply);
        }

        if (strcmp(cmd, "extend") == 0 && argc == 3) {
            unsigned w = 0, h = 0;
            if (sscanf(argv[2], "%ux%u", &w, &h) != 2 || w == 0 || h == 0) {
                fprintf(stderr, "Resolution must look like 960x720.\n");
                return 1;
            }
            return Extend(w, h);
        }

        if (strcmp(cmd, "list") == 0 && argc == 2) {
            NSMutableArray<NSString *> *report = [NSMutableArray array];
            int pick = FindAdapterIndex(report);
            if (report.count == 0) { fprintf(stderr, "No external displays found.\n"); return 1; }
            for (NSString *s in report) printf("%s\n", s.UTF8String);
            if (pick > 0) printf("attach / reset would use [%d].\n", pick);
            else printf("attach would not pick an output automatically (%s).\n", pick < 0 ? "more than one fits" : "none fits");
            return 0;
        }

        if (strcmp(cmd, "find") == 0 && argc == 2) {
            int pick = FindAdapterIndex(nil);
            if (pick <= 0) return 1;
            printf("%d\n", pick);
            return 0;
        }

        if (strcmp(cmd, "ids") == 0 && argc == 3) return PrintIDs(atoi(argv[2]));

        if (strcmp(cmd, "apply") == 0 && argc == 4) {
            int target = atoi(argv[2]);
            if (target < 1) { fprintf(stderr, "Index must be 1 or higher.\n"); return 1; }
            NSData *edid = LoadEDID(argv[3]);
            if (!edid) return 1;
            if (!SetEDID(target, edid)) return 1;
            printf("[%d] Custom EDID applied.\n", target);
            return 0;
        }

        if (strcmp(cmd, "reset") == 0 && (argc == 2 || argc == 3)) {
            int target;
            if (argc == 3) {
                target = atoi(argv[2]);
                if (target < 1) { fprintf(stderr, "Index must be 1 or higher.\n"); return 1; }
            } else {
                NSMutableArray<NSString *> *report = [NSMutableArray array];
                target = FindAdapterIndex(report);
                if (target <= 0) {
                    fprintf(stderr, "Cannot tell which output to reset; pass its index. External outputs:\n");
                    for (NSString *s in report) fprintf(stderr, "  %s\n", s.UTF8String);
                    return 1;
                }
            }
            if (!SetEDID(target, nil)) return 1;
            printf("[%d] Reset to original EDID.\n", target);
            return 0;
        }

        Usage();
        return 1;
    }
}
