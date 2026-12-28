//   list / apply / reset   custom EDID on one external output.
//   attach                 find the adapter by its own EDID and apply ours to it.
//   find / ids             index of the adapter; an output's EDID vendor/product/name.
//   present                exit 0 if the PVM (our EDID) is online, 1 if not. Silent.
//   extend                 switch the PVM to one resolution as an extended desktop.
//   modes / setmode        list and switch the PVM's modes, including ones macOS hides.
#import "cli.h"
#import "pvm.h"

// After an EDID change the display drops out for a few seconds, so keep looking.
static CGDirectDisplayID WaitForPVM(int seconds) {
    for (int t = 0; t < seconds; t++) {
        CGDirectDisplayID d = PVMOnline();
        if (d) return d;
        if (t == 0) fprintf(stderr, "Waiting for the PVM display to come back...\n");
        Pause(1.0);
    }
    fprintf(stderr, "PVM display not found (EDID override not active?). Online displays:\n");
    for (NSNumber *n in OnlineDisplays()) {
        CGDirectDisplayID d = n.unsignedIntValue;
        fprintf(stderr, "  id %u  vendor 0x%04x  model 0x%04x%s\n", d, CGDisplayVendorNumber(d),
                CGDisplayModelNumber(d), CGDisplayIsBuiltin(d) ? "  (built-in)" : "");
    }
    return 0;
}

static int ListModes(void) {
    CGDirectDisplayID d = LoadCGS() ? WaitForPVM(10) : 0;
    if (!d) return 1;
    int count = ModeCount(d), cur = CurrentMode(d);
    printf("PVM display id %u: %d modes\n", d, count);
    for (int i = 0; i < count; i++) printf("  %3d: %s%s\n", i, DescribeMode(d, i).UTF8String, i == cur ? "   <-- current" : "");
    return 0;
}

static int SetMode(int idx) {
    CGDirectDisplayID d = LoadCGS() ? WaitForPVM(10) : 0;
    if (!d) return 1;
    int count = ModeCount(d), before = CurrentMode(d);
    if (idx < 0 || idx >= count) { fprintf(stderr, "Mode %d does not exist (0..%d).\n", idx, count - 1); return 1; }
    printf("Switching PVM to mode %d: %s\n", idx, DescribeMode(d, idx).UTF8String);

    CGDisplayConfigRef cfg;
    if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) { fprintf(stderr, "CGBeginDisplayConfiguration failed.\n"); return 1; }
    ConfigureMode(cfg, d, idx);
    CGError err = CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    printf("CGCompleteDisplayConfiguration returned %d\n", err);

    int now = -1;
    for (int t = 1; t <= 4; t++) {
        Pause(1.0);
        now = CurrentMode(d);
        printf("  after %ds: current mode %d\n", t, now);
    }
    if (now == idx) { printf("Mode %d is holding.\n", idx); return 0; }
    printf("Mode did NOT hold; current is %d: %s (was %d before).\n", now, DescribeMode(d, now).UTF8String, before);
    return 2;
}

// Applies the EDID to the adapter unless the PVM is already online (or `reapply`).
static int Attach(const char *path, BOOL reapply) {
    NSData *edid = LoadEDID(@(path));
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
    CGDirectDisplayID d = LoadCGS() ? WaitForPVM(5) : 0;
    if (!d) return 1;
    int idx = FindMode(d, w, h);
    if (idx < 0) {
        fprintf(stderr, "PVM 的模式列表里没有可用的 %ux%u（当前生效的 EDID 可能不是 v3）。\n", w, h);
        return 3;
    }
    BOOL mirrored = CGDisplayIsInMirrorSet(d);
    if (idx == CurrentMode(d) && !mirrored) {
        printf("PVM 已经是 %ux%u 扩展桌面，无需改动。\n  %s\n", w, h, DescribeMode(d, idx).UTF8String);
        return 0;
    }
    printf("切换 PVM 到模式 %d%s：\n  %s\n", idx, mirrored ? "，并取消镜像" : "", DescribeMode(d, idx).UTF8String);

    for (int attempt = 1; attempt <= 2; attempt++) {
        CGDisplayConfigRef cfg;
        if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) {
            fprintf(stderr, "CGBeginDisplayConfiguration failed.\n");
            return 2;
        }
        Unmirror(cfg, d);
        ConfigureMode(cfg, d, idx);  // also when only unmirroring: leaving a mirror can change the mode
        // Permanent: macOS remembers the mode for this display and picks it next time.
        CGError err = CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
        if (err != kCGErrorSuccess) {
            fprintf(stderr, "macOS 拒绝了这个设置，CGError %d%s\n", err, err == 1001 ? "（它认为这个模式无效）" : "");
            return 2;
        }
        // macOS sometimes snaps back after a moment, so check twice.
        Pause(3.0);
        BOOL held = CurrentMode(d) == idx && !CGDisplayIsInMirrorSet(d);
        Pause(1.0);
        held = held && CurrentMode(d) == idx && !CGDisplayIsInMirrorSet(d);
        if (held) {
            printf("完成：PVM 现在是 %ux%u 扩展桌面。\n", w, h);
            return 0;
        }
        if (attempt == 1) printf("macOS 把设置改回去了，再试一次……\n");
    }
    int now = CurrentMode(d);
    fprintf(stderr, "没能保持住。当前模式 %d：%s%s\n", now, DescribeMode(d, now).UTF8String, CGDisplayIsInMirrorSet(d) ? "（仍在镜像）" : "");
    return 2;
}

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
                    "  pvm-edid setmode <mode-number>\n"
                    "Without a command the menu-bar app starts.\n");
}

int RunCommand(int argc, const char *argv[]) {
    const char *cmd = argv[1];
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    gAdaptersPath = [support stringByAppendingPathComponent:@"Non/adapters.txt"];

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

    if (strcmp(cmd, "ids") == 0 && argc == 3) {
        NSString *ids = AdapterIDs(atoi(argv[2]));
        if (!ids) return 1;
        printf("%s\n", ids.UTF8String);
        return 0;
    }

    if (strcmp(cmd, "apply") == 0 && argc == 4) {
        int target = atoi(argv[2]);
        if (target < 1) { fprintf(stderr, "Index must be 1 or higher.\n"); return 1; }
        NSData *edid = LoadEDID(@(argv[3]));
        if (!edid || !SetEDID(target, edid)) return 1;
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
