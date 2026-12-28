// The main window: signal and desktop, test patterns, every adjustment. It opens on the Mac's own
// screen, away from the picture it changes.
#import <Cocoa/Cocoa.h>
#import "picture.h"
#import "pvm.h"

// Menus the app fills in; the window shows most of them as pop-up buttons.
enum { SignalMenu, DeskMenu, ShapeMenu, PresetMenu, LookMenu };

typedef struct {
    BOOL online, ready;        // the PVM is there; and nothing is being switched
    BOOL desk;                 // a virtual desktop is in use, so its picture can be reshaped
    CGSize size;               // the desktop as it is cut now
    int lines;                 // of the signal
    double left, right;        // microseconds of black at the two ends of a line
    LineTiming standard, now;  // the signal's timing as the EDID file has it, and as it goes out; clock 0: unknown
    int question;              // seconds left to say whether a new timing is all right, 0: nothing to ask
} PageState;

@interface MainWindow : NSObject
@property (copy) void (^connect)(void);
@property (copy) void (^fill)(NSMenu *menu, int which);
@property (copy) void (^changed)(Adjust a);
@property (copy) void (^pattern)(NSString *key);              // nil: off
@property (copy) void (^timing)(double later, double sync);   // see Retime
@property (copy) void (^answer)(BOOL keep);
@property (copy) void (^wantsDesk)(void);
- (void)showAwayFrom:(NSArray<NSNumber *> *)displays;
- (void)setAdjust:(Adjust)a state:(PageState)s pattern:(NSString *)key status:(NSString *)status;
- (void)refreshMenus;
@end
