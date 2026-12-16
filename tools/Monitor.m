#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#include "Pad.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 2) return 2;
        NSTimeInterval duration = argc == 2 ? atof(argv[1]) : 3;
        if (!(duration > 0 && duration <= 300)) return 2;
        // This standalone terminal process has no foreground window.
        GCController.shouldMonitorBackgroundEvents = YES;
        PadStart();
        const char *families[] = {"extended", "DualShock 4", "DualSense", "Xbox"};
        PadState last = {0};
        bool found = false;
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:duration];
        while (end.timeIntervalSinceNow > 0) {
            @autoreleasepool {
                [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0/60]];
                PadState p = PadPoll(true);
                if (p.connected != last.connected || p.family != last.family)
                    printf("%s\n", p.connected ? families[p.family] : "disconnected");
                if (p.connected && (p.buttons != last.buttons ||
                    p.lx != last.lx || p.ly != last.ly || p.rx != last.rx ||
                    p.ry != last.ry || p.lt != last.lt || p.rt != last.rt))
                    printf("buttons=%05x  L(%+.2f,%+.2f) R(%+.2f,%+.2f)  L2=%.2f R2=%.2f\n",
                           p.buttons, p.lx, p.ly, p.rx, p.ry, p.lt, p.rt);
                fflush(stdout);
                found |= p.connected;
                last = p;
            }
        }
        PadStop();
        if (!found) puts("No extended controller detected.");
        return found ? 0 : 1;
    }
}
