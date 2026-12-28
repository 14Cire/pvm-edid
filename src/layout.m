#import <Foundation/Foundation.h>
#import "layout.h"

static CGFloat Common(CGFloat a0, CGFloat a1, CGFloat b0, CGFloat b1) { return MIN(a1, b1) - MAX(a0, b0); }

BOOL Overlaps(CGRect a, CGRect b) {
    return Common(CGRectGetMinX(a), CGRectGetMaxX(a), CGRectGetMinX(b), CGRectGetMaxX(b)) > 0 &&
           Common(CGRectGetMinY(a), CGRectGetMaxY(a), CGRectGetMinY(b), CGRectGetMaxY(b)) > 0;
}

CGFloat SharedBorder(CGRect a, CGRect b) {
    CGFloat x = Common(CGRectGetMinX(a), CGRectGetMaxX(a), CGRectGetMinX(b), CGRectGetMaxX(b));
    CGFloat y = Common(CGRectGetMinY(a), CGRectGetMaxY(a), CGRectGetMinY(b), CGRectGetMaxY(b));
    if (x == 0 && y > 0) return y;
    if (y == 0 && x > 0) return x;
    return 0;
}

static BOOL IsFree(CGRect c, const CGRect *r, int n) {
    for (int i = 0; i < n; i++) if (Overlaps(c, r[i])) return NO;
    return YES;
}

typedef enum { Right, Below, Left, Above } Side;

// A rectangle of size `s` against one side of `r`; `along` is its start on the other axis.
static CGRect Beside(CGRect r, Side side, CGFloat along, CGSize s) {
    switch (side) {
        case Right: return CGRectMake(CGRectGetMaxX(r), along, s.width, s.height);
        case Left:  return CGRectMake(CGRectGetMinX(r) - s.width, along, s.width, s.height);
        case Below: return CGRectMake(along, CGRectGetMaxY(r), s.width, s.height);
        case Above: return CGRectMake(along, CGRectGetMinY(r) - s.height, s.width, s.height);
    }
}

static CGRect PlaceDesk(const CGRect *others, int n, CGRect home, CGSize s) {
    if (n == 0) return CGRectMake(0, 0, s.width, s.height);

    // The PVM was the main display: the desktop takes over, macOS moves the rest up to it.
    CGRect first = CGRectMake(0, 0, s.width, s.height);
    BOOL taken = NO;
    for (int i = 0; i < n; i++) taken = taken || CGRectContainsPoint(others[i], CGPointZero);
    if (!taken && CGPointEqualToPoint(home.origin, CGPointZero)) return first;

    int best = -1;
    CGFloat longest = 0;
    for (int i = 0; i < n; i++) {
        CGFloat b = SharedBorder(home, others[i]);
        if (b > longest) { longest = b; best = i; }
    }
    if (best >= 0) {
        CGRect r = others[best];
        Side side = CGRectGetMinX(home) == CGRectGetMaxX(r) ? Right
                  : CGRectGetMaxX(home) == CGRectGetMinX(r) ? Left
                  : CGRectGetMinY(home) == CGRectGetMaxY(r) ? Below : Above;
        BOOL upright = side == Right || side == Left;
        CGFloat start = upright ? CGRectGetMinY(home) : CGRectGetMinX(home);
        CGFloat end = (upright ? CGRectGetMaxY(home) : CGRectGetMaxX(home)) - (upright ? s.height : s.width);
        CGFloat rStart = upright ? CGRectGetMinY(r) : CGRectGetMinX(r);
        CGFloat rEnd = (upright ? CGRectGetMaxY(r) : CGRectGetMaxX(r)) - (upright ? s.height : s.width);
        // Keep whichever edge the PVM had lined up with its neighbour.
        BOOL byEnd = end == rEnd && start != rStart;
        CGFloat tries[4] = {byEnd ? end : start, byEnd ? start : end, rStart, rEnd};
        for (int k = 0; k < 4; k++) {
            CGRect c = Beside(r, side, tries[k], s);
            if (SharedBorder(c, r) > 0 && IsFree(c, others, n)) return c;
        }
    }
    for (int i = 0; i < n; i++) {
        for (Side side = Right; side <= Above; side++) {
            BOOL upright = side == Right || side == Left;
            CGFloat a = upright ? CGRectGetMinY(others[i]) : CGRectGetMinX(others[i]);
            CGFloat b = (upright ? CGRectGetMaxY(others[i]) : CGRectGetMaxX(others[i])) - (upright ? s.height : s.width);
            CGRect c = Beside(others[i], side, a, s);
            if (IsFree(c, others, n)) return c;
            c = Beside(others[i], side, b, s);
            if (IsFree(c, others, n)) return c;
        }
    }
    CGRect all = others[0];
    for (int i = 1; i < n; i++) all = CGRectUnion(all, others[i]);
    return Beside(all, Right, CGRectGetMinY(all), s);
}

// Better above or to the left of the desktop (all[0]) than below and to the right of it, where a
// capture that is still set to a larger size would show it.
static CGRect ParkPVM(const CGRect *all, int n, CGSize s) {
    for (int pass = 0; pass < 2; pass++) {
        for (int i = 0; i < n; i++) {
            CGFloat x0 = CGRectGetMinX(all[i]) - s.width, x1 = CGRectGetMaxX(all[i]);
            CGFloat y0 = CGRectGetMinY(all[i]) - s.height, y1 = CGRectGetMaxY(all[i]);
            CGPoint corners[4] = {{x1, y0}, {x0, y0}, {x0, y1}, {x1, y1}};
            for (int k = 0; k < 4; k++) {
                CGRect c = {corners[k], s};
                BOOL ok = IsFree(c, all, n) && (pass || CGRectGetMaxX(c) <= CGRectGetMinX(all[0]) || CGRectGetMaxY(c) <= CGRectGetMinY(all[0]));
                for (int j = 0; ok && j < n; j++) ok = SharedBorder(c, all[j]) == 0;
                if (ok) return c;
            }
        }
    }
    for (int i = 0; i < n; i++) {
        for (Side side = Right; side <= Above; side++) {
            BOOL upright = side == Right || side == Left;
            CGRect c = Beside(all[i], side, upright ? CGRectGetMinY(all[i]) : CGRectGetMinX(all[i]), s);
            if (IsFree(c, all, n)) return c;
        }
    }
    CGRect u = all[0];
    for (int i = 1; i < n; i++) u = CGRectUnion(u, all[i]);
    return Beside(u, Below, CGRectGetMinX(u), s);
}

Layout PlanLayout(const CGRect *others, int n, CGRect home, CGSize desk, CGSize pvm) {
    CGRect all[17];
    n = MIN(n, 16);
    all[0] = PlaceDesk(others, n, home, desk);
    for (int i = 0; i < n; i++) all[i + 1] = others[i];
    return (Layout){all[0].origin, ParkPVM(all, n + 1, pvm).origin};
}
