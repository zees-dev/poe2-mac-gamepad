#import <AppKit/AppKit.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#include <uuid/uuid.h>
#include "Backend.h"
#include "Build.h"
#include "Settings.h"
#include <stdatomic.h>

#define LOG(...) do { fprintf(stderr, "[poe2-gamepad] " __VA_ARGS__); fputc('\n', stderr); } while (0)
static uintptr_t base;
static void (*updateClient)(id, SEL);
static bool installed, stopped;
static _Atomic int pendingChoice;

static bool matchesExecutable(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    if (![bundle.bundleIdentifier isEqualToString:@"com.GGG.PathOfExile2"] ||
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

static bool ready(uintptr_t guard) {
    return __atomic_load_n((const uint8_t *)(base + guard), __ATOMIC_ACQUIRE) & 1;
}

static bool installDevice(void) {
    _Static_assert(sizeof ProviderStubs == sizeof(PadMethods), "all methods must match");
    const uintptr_t *methods = (const uintptr_t *)(base + EmptyMethods);
    for (size_t i = 0; i < sizeof ProviderStubs / sizeof *ProviderStubs; i++)
        if (methods[i] != base + ProviderStubs[i]) return false;
    PadDevice *device = *(PadDevice **)(base + Manager + DeviceOffset);
    return BackendInstall(device, (const PadMethods *)methods, (void *(*)(size_t))(base + Allocate));
}

static int inputMode(void) {
    return ((int (*)(void))(base + CurrentMode))();
}

void ChooseInput(int mode) {
    atomic_store(&pendingChoice, mode);
}

static bool autoDetection(void) {
    void *(*settings)(void) = (void *)(base + Settings);
    bool (*enabled)(void *) = (void *)(base + AutoSwitch);
    return enabled(settings());
}

static void setMode(int mode) {
    ((void (*)(int))(base + SetMode))(mode);
    LOG("input mode=%d", inputMode());
}

static void selectController(PadFamily family, int mode, int fallback) {
    void *players = (void *)(base + Players);
    uint64_t (*assigned)(void *, size_t) = (void *)(base + Assigned);
    bool (*assign)(void *, size_t, uint64_t) = (void *)(base + Assign);
    if (mode != Mouse && mode != WASD && mode != Controller) return;
    uint64_t slot = assigned(players, 0);
    DeviceId id = DeviceForPad(family);
    // SetMode ignores repeats. Release the previous device through the game's
    // normal input transition so listeners rebuild for the new assignment.
    if (!(slot & PRESENT) || (DeviceId)slot != id) {
        if (mode == Controller && (slot & PRESENT) && fallback) {
            if (!assign(players, 0, 0)) return;
            setMode(fallback);
            mode = inputMode();
        }
        if (!assign(players, 0, PRESENT | id)) return;
    }
    if (mode != Controller) setMode(Controller);
}

static void pollInput(void) {
    static bool keyboardOnly;
    static int lastKeyboard;
    static PadFamily previousFamily;
    static GameSample previous;
    int choice = atomic_exchange(&pendingChoice, 0);
    if (choice) keyboardOnly = choice != Controller;
    int mode = inputMode();
    if (mode == Mouse || mode == WASD) lastKeyboard = mode;
    PadState pad = PadPoll(NSApp.active && !keyboardOnly);
    GameSample now = BackendPublish(pad);
    bool changed = pad.family != previousFamily || now.valid != previous.valid;
    if (changed) LOG("%s, family=%d", now.valid ? "connected" : "disconnected", pad.family);
    if (ready(PlayersReady)) {
        if (choice && keyboardOnly) {
            ((bool (*)(void *, size_t, uint64_t))(base + Assign))((void *)(base + Players), 0, 0);
            setMode(choice);
        } else if (now.valid && !keyboardOnly &&
                   (choice == Controller || (changed && mode == Controller) ||
                    (ClientWantsPad(previous, now) && autoDetection()))) {
            selectController(pad.family, mode, lastKeyboard);
        }
        SyncInputMethod(base, inputMode(), now.valid ? DeviceForPad(pad.family) : 0);
    }
    previous = now;
    previousFamily = pad.family;
}

static void frame(id object, SEL selector) {
    if (!stopped && NSThread.isMainThread && ready(ManagerReady)) {
        if (!installed) {
            installed = installDevice();
            if (installed) LOG("native input provider ready");
            else {
                stopped = true;
                LOG("unexpected gamepad provider, leaving client alone");
            }
        }
        if (installed) pollInput();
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
            Class bridge = NSClassFromString(@"ApplicationBridge");
            Method tick = class_getInstanceMethod(bridge, NSSelectorFromString(@"updateClient"));
            if (!tick || (uintptr_t)method_getImplementation(tick) != base + UpdateClient ||
                strcmp(method_getTypeEncoding(tick), "v16@0:8")) {
                LOG("unsupported frame entry, leaving client alone");
                return;
            }
            PadStart();
            updateClient = (void *)method_getImplementation(tick);
            method_setImplementation(tick, (IMP)frame);
            LOG("standalone " POE_BUILD " frame entry verified");
        });
    }
}
