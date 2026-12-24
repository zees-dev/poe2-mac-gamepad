#import <AppKit/AppKit.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#include "Alloc.h"
#include "Pad.h"
#include "Patch.h"

extern bool pg_bind(const struct mach_header_64 *image, size_t headerLength, uintptr_t tick);
extern void pg_frame(bool focused, bool keyPressed);

#define LOG(...) do { fprintf(stderr, "[poe2-gamepad] " __VA_ARGS__); fputc('\n', stderr); } while (0)
static void (*updateClient)(id, SEL);
static bool keyPressed;

static bool bindClient(Method tick) {
    if (!tick || strcmp(method_getTypeEncoding(tick), POE_ENCODING)) return false;
    // dyld can enumerate a launch library before the executable.
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        if (header && header->filetype == MH_EXECUTE) {
            if (header->magic != MH_MAGIC_64 || header->cputype != CPU_TYPE_ARM64) return false;
            const struct mach_header_64 *image = (const void *)header;
            return pg_bind(image, sizeof(*image) + image->sizeofcmds,
                           (uintptr_t)method_getImplementation(tick));
        }
    }
    return false;
}

static void frame(id object, SEL selector) {
    if (NSThread.isMainThread) {
        bool pressed = keyPressed;
        keyPressed = false;
        pg_frame(NSApp.active, pressed);
        AllocReport();
    }
    updateClient(object, selector);
}

__attribute__((constructor))
static void start(void) {
    @autoreleasepool {
        unsetenv("DYLD_INSERT_LIBRARIES");
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@POE_BUNDLE]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            Class bridge = NSClassFromString(@POE_BRIDGE);
            Method tick = class_getInstanceMethod(bridge, NSSelectorFromString(@POE_TICK));
            if (!bindClient(tick)) {
                LOG("controller interfaces unavailable, leaving client alone");
                return;
            }
            PadStart();
            // Main-thread, app-local signal only. Leave the original event with the game.
            [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
                if (NSApp.active && !event.isARepeat && !(event.modifierFlags & NSEventModifierFlagCommand))
                    keyPressed = true;
                return event;
            }];
            updateClient = (void *)method_getImplementation(tick);
            method_setImplementation(tick, (IMP)frame);
            LOG("native controller interfaces verified");
        });
    }
}
