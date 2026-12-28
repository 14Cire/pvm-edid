// Test patterns, drawn by the app and sent to the PVM through the same shader as the desktop.
#import <Cocoa/Cocoa.h>
#import <CoreVideo/CoreVideo.h>

typedef struct {
    CGSize size;          // square pixels, one row per line of the signal
    double lineTime;      // microseconds the width stands for, for the clamp pattern
    double visW, visH;    // for the caption of the frame, as is the size of the desktop
    CGSize desk;          // zero without a virtual one
} PatternSpace;

NSArray<NSArray<NSString *> *> *PatternList(void);    // {title, key}

BOOL PatternIsFrame(NSString *key);      // shows where the picture ends: wants blue around it
BOOL PatternIsClamp(NSString *key);      // is about the signal: covers all of it, whatever is set

CVPixelBufferRef CreatePattern(NSString *key, PatternSpace s) CF_RETURNS_RETAINED;
NSImage *PatternThumbnail(NSString *key, NSSize size);
