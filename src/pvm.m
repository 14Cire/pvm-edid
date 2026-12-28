// The EDID override follows the approach of danii1's force-edid
// (gist.github.com/danii1/99fa5f849a4d42807418259abfbf03d5). force-edid writes every external
// display; this touches only the output you pick, or the adapter it finds.
#import "pvm.h"
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <unistd.h>

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceCopyEDID(IOAVServiceRef service, CFDataRef *edidData);
extern IOReturn IOAVServiceSetVirtualEDIDMode(IOAVServiceRef service, uint32_t mode, CFDataRef edidData);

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

NSData *LoadEDID(NSString *path) {
    NSData *edid = [NSData dataWithContentsOfFile:path];
    if (edid.length == 0 || edid.length % 128 != 0) {
        fprintf(stderr, "Cannot read a valid EDID file: %s\n", path.UTF8String);
        return nil;
    }
    return edid;
}

NSString *gAdaptersPath;

static BOOL IsSavedAdapter(uint16_t vendor, uint16_t model) {
    FILE *f = gAdaptersPath ? fopen(gAdaptersPath.fileSystemRepresentation, "r") : NULL;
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

void RememberAdapter(NSString *ids) {
    unsigned v = 0, m = 0;
    if (!ids || sscanf(ids.UTF8String, "%x %x", &v, &m) != 2 || IsSavedAdapter((uint16_t)v, (uint16_t)m)) return;
    [[NSFileManager defaultManager] createDirectoryAtPath:gAdaptersPath.stringByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    FILE *f = fopen(gAdaptersPath.fileSystemRepresentation, "a");
    if (!f) return;
    fprintf(f, "%s\n", ids.UTF8String);
    fclose(f);
}

void ForgetAdapters(void) { if (gAdaptersPath) unlink(gAdaptersPath.fileSystemRepresentation); }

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
int FindAdapterIndex(NSMutableArray<NSString *> *report) {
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

NSArray<NSString *> *OutputNames(void) {
    NSMutableArray<NSString *> *a = [NSMutableArray array];
    ForEachExternalService(^(int index, NSString *loc, IOAVServiceRef av, NSData *cur) { [a addObject:EDIDName(cur) ?: @""]; });
    return a;
}

NSString *AdapterIDs(int target) {
    __block NSString *ids = nil;
    ForEachExternalService(^(int index, NSString *loc, IOAVServiceRef av, NSData *cur) {
        uint16_t v = 0, m = 0;
        if (index != target || !EDIDIDs(cur, &v, &m)) return;
        if ((v == 0 && m == 0) || (v == kPVMVendor && m == kPVMModel)) return;
        NSString *name = EDIDName(cur);
        ids = [NSString stringWithFormat:@"0x%04x 0x%04x %@", v, m, name.length ? name : @"(none)"];
    });
    return ids;
}

BOOL SetEDID(int target, NSData *edid) {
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

// ---------------------------------------------------------------- display modes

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

BOOL LoadCGS(void) {
    if (pGetCurrent && pGetCount && pGetDesc && pConfigure) return YES;
    void *lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    pGetCurrent = (CGSGetCurrentDisplayModeFn)FindSymbol(lib, "CGSGetCurrentDisplayMode");
    pGetCount = (CGSGetNumberOfDisplayModesFn)FindSymbol(lib, "CGSGetNumberOfDisplayModes");
    pGetDesc = (CGSGetDisplayModeDescriptionOfLengthFn)FindSymbol(lib, "CGSGetDisplayModeDescriptionOfLength");
    pConfigure = (CGSConfigureDisplayModeFn)FindSymbol(lib, "CGSConfigureDisplayMode");
    if (pGetCurrent && pGetCount && pGetDesc && pConfigure) return YES;
    fprintf(stderr, "Cannot load the private display-mode functions from SkyLight.\n");
    return NO;
}

int ModeCount(CGDirectDisplayID d) {
    int n = 0;
    pGetCount(d, &n);
    return n;
}

int CurrentMode(CGDirectDisplayID d) {
    int i = -1;
    pGetCurrent(d, &i);
    return i;
}

ModeDesc GetMode(CGDirectDisplayID d, int i) {
    ModeDesc m;
    memset(&m, 0, sizeof m);
    pGetDesc(d, i, &m, 0xD4);
    return m;
}

NSString *DescribeMode(CGDirectDisplayID d, int i) {
    ModeDesc m = GetMode(d, i);
    uint32_t f = m.derived.flags;
    return [NSString stringWithFormat:@"%4ux%-4u %3uHz depth %-2u%s  flags 0x%08x%s%s%s",
            m.derived.width, m.derived.height, m.derived.freq, m.derived.depth,
            m.derived.density == 2.0f ? " HiDPI" : "      ", f,
            (f & 0x1) ? " valid" : "", (f & 0x2) ? " safe" : "", (f & 0x40) ? " interlaced" : ""];
}

void ConfigureMode(CGDisplayConfigRef cfg, CGDirectDisplayID d, int i) { pConfigure(cfg, d, i); }

static BOOL IsSize(const ModeDesc *m, uint32_t w, uint32_t h) {
    return m->derived.width == w && m->derived.height == h && m->derived.density < 1.5f;
}

int FindMode(CGDirectDisplayID d, uint32_t w, uint32_t h) {
    int count = ModeCount(d), cur = CurrentMode(d);
    if (cur >= 0 && cur < count) {
        ModeDesc m = GetMode(d, cur);
        if (IsSize(&m, w, h)) return cur;
    }
    int idx = -1;
    uint32_t bestFreq = 0, bestDepth = 0;
    for (int i = 0; i < count; i++) {
        ModeDesc m = GetMode(d, i);
        if (!IsSize(&m, w, h) || !(m.derived.flags & 0x1)) continue;
        if (idx < 0 || m.derived.freq > bestFreq || (m.derived.freq == bestFreq && m.derived.depth > bestDepth)) {
            idx = i;
            bestFreq = m.derived.freq;
            bestDepth = m.derived.depth;
        }
    }
    return idx;
}

void Unmirror(CGDisplayConfigRef cfg, CGDirectDisplayID d) {
    for (NSNumber *n in OnlineDisplays()) {
        CGDirectDisplayID x = n.unsignedIntValue;
        BOOL involved = x == d ? CGDisplayMirrorsDisplay(d) != kCGNullDirectDisplay
                               : CGDisplayMirrorsDisplay(x) == d;
        if (involved) CGConfigureDisplayMirrorOfDisplay(cfg, x, kCGNullDirectDisplay);
    }
}

// ---------------------------------------------------------------- online displays

NSArray<NSNumber *> *OnlineDisplays(void) {
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetOnlineDisplayList(16, ids, &n) != kCGErrorSuccess) return @[];
    NSMutableArray<NSNumber *> *a = [NSMutableArray array];
    for (uint32_t i = 0; i < n; i++) [a addObject:@(ids[i])];
    return a;
}

BOOL IsOnline(CGDirectDisplayID d) { return d && [OnlineDisplays() containsObject:@(d)]; }

CGDirectDisplayID PVMOnline(void) {
    for (NSNumber *n in OnlineDisplays()) {
        CGDirectDisplayID d = n.unsignedIntValue;
        if (CGDisplayVendorNumber(d) == kPVMVendor && CGDisplayModelNumber(d) == kPVMModel) return d;
    }
    return 0;
}

void Pause(double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    double left;
    while ((left = [end timeIntervalSinceNow]) > 0) {
        if (CFRunLoopRunInMode(kCFRunLoopDefaultMode, left, false) == kCFRunLoopRunFinished) usleep(100000);
    }
}
