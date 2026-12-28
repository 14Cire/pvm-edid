// The PVM behind a USB-C to VGA adapter: which output it is on, the EDID written to that
// output, and the display modes macOS then offers. Apple Silicon only; private macOS APIs.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// The first adapter's own EDID ("SYN", product 0x3000) and the one we write ("SNY", 0xD145).
enum { kAdapterVendor = 0x4F2E, kAdapterModel = 0x3000, kPVMVendor = 0x4DD9, kPVMModel = 0xD145 };

// ---------------------------------------------------------------- EDID, private IOAVService API

// Adapters added by the user, one per line: "0xVVVV 0xMMMM name". Set before the calls below.
extern NSString *gAdaptersPath;

// Contents of an EDID file, or nil if it does not look like one.
NSData *LoadEDID(NSString *path);

// Index (from 1) of the external output that drives the PVM, 0 if there is none, -1 if more
// than one fits. `report` receives one line per external output.
int FindAdapterIndex(NSMutableArray<NSString *> *report);

// Monitor names the external outputs report, in index order; @"" where there is none.
NSArray<NSString *> *OutputNames(void);

// "0xVVVV 0xMMMM name" of an external output, or nil if it has no EDID to recognise it by.
NSString *AdapterIDs(int target);
void RememberAdapter(NSString *ids);
void ForgetAdapters(void);

// Writes `edid` to external output `target`, or restores its own EDID when `edid` is nil.
// Not persistent: a restart or a replug undoes it.
BOOL SetEDID(int target, NSData *edid);

// What the output that carries our EDID reports now, nil if there is none.
NSData *PVMEDID(void);

// ---------------------------------------------------------------- line timing inside an EDID

typedef struct { double clock, front, sync, back, active; } LineTiming;   // MHz, then microseconds
LineTiming TimingOf(NSData *edid, int width, int lines);                  // clock 0: no such mode

// The same EDID with the timing of all its modes of `lines` lines changed. The length of a line
// stays, so the monitor still sees the same format. `later` moves the picture to the right of
// the sync pulse, `sync` is the new width of the pulse; both in microseconds, sync 0 keeps it.
// Out-of-range values are limited, see TimingLimits.
NSData *Retime(NSData *edid, int lines, double later, double sync);

typedef struct { double laterMin, laterMax, syncMin, syncMax; } Limits;
Limits TimingLimits(LineTiming t);

// ---------------------------------------------------------------- display modes, private CGS calls

// Mode description layout from displayplacer (github.com/jakehilborn/displayplacer, src/Header.h,
// credited there to Phoenix Dev). MIT License, Copyright (c) 2015 jakehilborn.
typedef union {
    uint8_t rawData[0xDC];
    struct {
        uint32_t mode;
        uint32_t flags;      // 0x1: macOS accepts it as a desktop
        uint32_t width;
        uint32_t height;
        uint32_t depth;
        uint32_t dc2[42];
        uint16_t dc3;
        uint16_t freq;
        uint32_t dc4[4];
        float density;       // 2 for HiDPI
    } derived;
} ModeDesc;

BOOL LoadCGS(void);                                      // call once before the rest
int ModeCount(CGDirectDisplayID d);
int CurrentMode(CGDirectDisplayID d);                    // -1 if unknown
ModeDesc GetMode(CGDirectDisplayID d, int i);
NSString *DescribeMode(CGDirectDisplayID d, int i);
void ConfigureMode(CGDisplayConfigRef cfg, CGDirectDisplayID d, int i);

// Mode number for a non-HiDPI size: the current one if it fits, otherwise the valid one with
// the highest refresh rate, then depth. -1 if there is none.
int FindMode(CGDirectDisplayID d, uint32_t w, uint32_t h);

// Breaks any mirroring that involves `d`, so it gets a desktop of its own.
void Unmirror(CGDisplayConfigRef cfg, CGDirectDisplayID d);

// ---------------------------------------------------------------- online displays

NSArray<NSNumber *> *OnlineDisplays(void);
BOOL IsOnline(CGDirectDisplayID d);
CGDirectDisplayID PVMOnline(void);                       // 0 if the PVM (our EDID) is not there

// Waits while letting CoreGraphics process display-change notifications.
void Pause(double seconds);
