#import <AppKit/AppKit.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#include <uuid/uuid.h>
#include "Pad.h"
#include "Patch.h"

// Rust owns the session. Its only entry point runs on the main thread
// with the base of the verified, process-lifetime image.
extern void pg_frame(uintptr_t base, bool focused, bool keyPressed);

#define LOG(...) do { fprintf(stderr, "[poe2-gamepad] " __VA_ARGS__); fputc('\n', stderr); } while (0)
static uintptr_t base;
static void (*updateClient)(id, SEL);
static bool keyPressed;

static bool matchesExecutable(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    if (![bundle.bundleIdentifier isEqualToString:@POE_BUNDLE] ||
        ![[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqualToString:@POE_BUILD])
        return false;

    // dyld can enumerate a launch library before the executable.
    const struct mach_header_64 *image = NULL;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        if (header && header->filetype == MH_EXECUTE) {
            image = (const void *)header;
            break;
        }
    }
    if (!image || image->magic != MH_MAGIC_64 || image->cputype != CPU_TYPE_ARM64) return false;
    uuid_t wanted;
    if (uuid_parse(POE_UUID, wanted)) return false;
    const struct load_command *command = (const void *)(image + 1);
    for (uint32_t i = 0; i < image->ncmds; i++) {
        if (command->cmd == LC_UUID) {
            const struct uuid_command *idCommand = (const void *)command;
            if (uuid_compare(idCommand->uuid, wanted)) return false;
            base = (uintptr_t)image;
            return true;
        }
        command = (const void *)((const char *)command + command->cmdsize);
    }
    return false;
}

static void frame(id object, SEL selector) {
    if (NSThread.isMainThread) {
        bool pressed = keyPressed;
        keyPressed = false;
        pg_frame(base, NSApp.active, pressed);
    }
    updateClient(object, selector);
}

__attribute__((constructor))
static void start(void) {
    @autoreleasepool {
        if (!matchesExecutable()) {
            LOG("unsupported executable, no integration loaded");
            return;
        }
        unsetenv("DYLD_INSERT_LIBRARIES");
        dispatch_async(dispatch_get_main_queue(), ^{
            Class bridge = NSClassFromString(@POE_BRIDGE);
            Method tick = class_getInstanceMethod(bridge, NSSelectorFromString(@POE_TICK));
            if (!tick || (uintptr_t)method_getImplementation(tick) != base + UPDATE_CLIENT ||
                strcmp(method_getTypeEncoding(tick), POE_ENCODING)) {
                LOG("unsupported frame entry, leaving client alone");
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
            LOG("native Mac client build " POE_BUILD " frame entry verified");
        });
    }
}
