// What is drawn on the PVM: the picture settings, the shader and the window that covers it.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#include <simd/simd.h>

// Lengths are in "points" of 1/960 of the picture width and 1/720 of its height, about 0.28 mm
// each on a 14-inch tube, whatever the signal. Zero (or one, for sizes) leaves things alone.
typedef struct {
    // How the picture sits on this monitor. Not part of a preset.
    float visW, visH;             // share of the picture the tube shows; the desktop is cut to it
    float x, y;                   // right, down
    float left, right;            // black kept at the sides, as a share of the active line

    float height, width;          // 1 fills the raster
    float top, bottom;            // how much narrower the very top / bottom gets (U.PIN, L.PIN)
    float trapezoid, pin;
    float angle, bow;
    float conv[2][9][2];          // red, blue; 3×3 points from the top left; {right, down}
    int   look;                   // scanlines: 0, 240 or 360
    float dark;                   // how dark the gaps are, 0…1
    float gamma, black, gain[3];  // for the display's transfer table
} Adjust;

extern const Adjust kNeutral;
NSDictionary *AdjustToDictionary(Adjust a);
Adjust AdjustFromDictionary(NSDictionary *d);      // missing keys stay neutral
Adjust WithPlacementOf(Adjust a, Adjust placement); // `a` as a preset: everything but the first group

typedef struct {
    simd_float2 signal, desk, extent, centre, black;
    float top, bottom, trapezoid, pin, angle, bow;
    float firstLine, rows, perRow, lit;
    float converge, outside;      // outside: blue around the picture, 0…1, for a test pattern
    simd_float2 offset[18];
} Uniforms;

// Output lines per picture row for a scanline look, 0 if it does not divide the signal evenly.
int LinesPerRow(int signalLines, int look);

// `base` is the desktop size the user picked: it would fill the raster edge to edge, or up to
// black borders if its shape is not `aspect`, the shape of the raster on the tube (4/3 or 16/9).
// This is the part of it that is visible. Its pixels are as large as those of the full size,
// so a row that covered one line still covers exactly one.
CGSize VisibleSize(CGSize base, double aspect, Adjust a);

Uniforms MakeUniforms(Adjust a, CGSize signal, CGSize base, double aspect);

// Where the picture ends up, in pixels of the signal.
CGRect PictureFrame(Uniforms u);

// Gamma, black level and gains go into the display's own table; no redrawing involved.
void ApplyTransfer(CGDirectDisplayID d, Adjust a);

@interface Renderer : NSObject
@property (readonly) id<MTLDevice> device;
- (instancetype)initWithError:(NSString **)why;
- (void)encode:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)desk to:(id<MTLTexture>)out uniforms:(Uniforms)u;
@end

// A window over the whole PVM that shows another display's picture, or a still one, through the shader.
@interface Overlay : NSObject
@property (copy) void (^failed)(NSString *why);    // called on the main queue
@property (readonly) double delay;                 // capture to light, in seconds; 0 = not known yet
@property (readonly) BOOL running;
- (instancetype)initWithError:(NSString **)why;
- (void)cover:(CGDirectDisplayID)pvm;              // opens the window, or moves it
- (void)park;                                      // off the screen for now: the PVM is away
- (void)show:(CGDirectDisplayID)desk size:(CGSize)size;
- (void)stop;                                      // no more capture; the last picture stays
- (void)setUniforms:(Uniforms)u;
- (void)setStill:(CVPixelBufferRef)still uniforms:(Uniforms)u;   // shown instead; NULL: back to the desktop
- (void)close;
@end

// Dark lines and black sides over a PVM that shows its own desktop. No capture, no delay.
@interface Mask : NSObject
- (void)cover:(CGDirectDisplayID)pvm perRow:(int)perRow adjust:(Adjust)a;
- (void)close;
@end

NSRect WindowFrameForDisplay(CGDirectDisplayID d);
