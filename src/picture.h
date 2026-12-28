// What is drawn on the PVM: the picture settings, the shader and the window that covers it.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#include <simd/simd.h>

// Lengths are in "points" of 1/960 of the picture width and 1/720 of its height, about 0.28 mm
// each on a 14-inch tube, whatever the signal. Zero (or one, for sizes) leaves things alone.
typedef struct {
    float height, width;          // 1 fills the raster
    float x, y;                   // right, down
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
BOOL AdjustNeedsDesk(Adjust a);                    // geometry or convergence in use

typedef struct {
    simd_float2 signal, desk, extent, centre;
    float top, bottom, trapezoid, pin, angle, bow;
    float firstLine, rows, perRow, lit;
    float converge, unused;
    simd_float2 offset[18];
} Uniforms;

// Output lines per picture row for a scanline look, 0 if it does not divide the signal evenly.
int LinesPerRow(int signalLines, int look);

// `aspect` is the shape of the raster on the tube, 4/3 or 16/9. A desktop of another shape
// gets black borders, so its pixels always come out square.
Uniforms MakeUniforms(Adjust a, CGSize signal, CGSize desk, double aspect);

// Gamma, black level and gains go into the display's own table; no redrawing involved.
void ApplyTransfer(CGDirectDisplayID d, Adjust a);

@interface Renderer : NSObject
@property (readonly) id<MTLDevice> device;
- (instancetype)initWithError:(NSString **)why;
- (void)encode:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)desk to:(id<MTLTexture>)out uniforms:(Uniforms)u;
@end

// A window over the whole PVM that shows another display's picture through the shader.
@interface Overlay : NSObject
@property (copy) void (^failed)(NSString *why);    // called on the main queue
@property (readonly) double delay;                 // capture to light, in seconds; 0 = not known yet
@property (readonly) BOOL running;
- (instancetype)initWithError:(NSString **)why;
- (void)cover:(CGDirectDisplayID)pvm;              // opens the window, or moves it
- (void)show:(CGDirectDisplayID)desk size:(CGSize)size;
- (void)setUniforms:(Uniforms)u;
- (void)close;
@end

// Dark lines over a PVM that shows its own desktop. No capture, no delay.
@interface LineMask : NSObject
- (void)cover:(CGDirectDisplayID)pvm perRow:(int)perRow dark:(float)dark;
- (void)close;
@end

NSRect WindowFrameForDisplay(CGDirectDisplayID d);
