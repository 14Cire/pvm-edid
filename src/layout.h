// Where the virtual desktop and the PVM's own, covered desktop go in macOS's arrangement.
#import <CoreGraphics/CoreGraphics.h>

typedef struct { CGPoint desk, pvm; } Layout;

// Rectangles are in global display coordinates (y points down). `home` is where the PVM sits
// when there is no virtual desktop, `others` are all remaining displays.
// The desktop takes the PVM's place, so the pointer leaves the Mac's screen where it always did.
// The PVM's own desktop goes where only a corner touches: nothing on it can be seen.
Layout PlanLayout(const CGRect *others, int n, CGRect home, CGSize desk, CGSize pvm);

BOOL Overlaps(CGRect a, CGRect b);
CGFloat SharedBorder(CGRect a, CGRect b);   // length of the edge two rectangles have in common
