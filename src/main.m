#import "app.h"
#import "cli.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // `pvm-edid <command>` is this program too. Arguments that start with "-" are user defaults.
        if (argc > 1 && argv[1][0] != '-') return RunCommand(argc, argv);
        return RunApp();
    }
}
