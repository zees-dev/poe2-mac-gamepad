#include "Settings.h"
#include "Build.h"
#include <stddef.h>
#include <string.h>

// The client owns its picker, localization, textures, and controls. Nontrivial
// return values use arm64's x8 indirect result buffer, including shared handles.
typedef struct { uintptr_t type; uint8_t value, space[23]; } TaggedMode;
typedef struct { uintptr_t words[3]; } Result;
typedef struct { uintptr_t methods; void *owner; } Listener;
static uintptr_t base;
static bool available;
static uintptr_t changeMethods[5];

static void *field(const void *object, size_t offset) {
    void *value;
    memcpy(&value, (const char *)object + offset, sizeof value);
    return value;
}

static bool hasType(const void *p, uintptr_t table) {
    return p && (uintptr_t)field(p, 0) == base + table;
}

// The world has a second, pinned layout. Its preference reader only returns
// keyboard modes on Mac. Keep the controller HUD alive under overlays too:
// the pause menu still refers to the underlying HUD while it is open.
static void syncHud(uint8_t *state, uint32_t wanted, bool (*top)(void *),
                    bool (*canSwitch)(void *), Result (*build)(void *, int)) {
    static uint32_t current;
    if (!hasType(state, InGame) || !state[0x318] || !field(state, 0x310)) {
        current = 0;
        return;
    }
    uint8_t *ui = field(state, 0x2e8);
    if (!ui || ui[0x5b1] != 1 || ui[0x5b0] > 1) return;
    bool gamepad = ui[0x5b0] == 1;
    if (!hasType(field(state, 0x2f0), gamepad ? ControllerHandler : KeyboardHandler)) return;
    const float delay = 4.0f;
    if (gamepad) memcpy(state + 0x4f8, &delay, sizeof delay);
    if (field(state, 0x4b8)) return;
    if (!gamepad) current = 0;
    if (gamepad && !current) current = wanted;
    if (gamepad == (wanted != 0) && current == wanted) return;
    if (!top(state) || !canSwitch(state)) return;

    // Queue one native build. The client consumes the returned future and
    // swaps both handlers and the HUD together. No saved setting is written here.
    Result job = build(state, wanted != 0);
    if (!job.words[0]) return;
    memcpy(state + 0x4b8, &job.words[0], sizeof(uintptr_t));
    memcpy(state + 0x4f8, &delay, sizeof delay);
    current = wanted;
}

static int chosen(void *picker) {
    TaggedMode *entry = ((TaggedMode *(*)(void *))(base + Selected))(picker);
    return entry && entry->type == base + MethodTag ? entry->value : 0;
}

static void change(Listener *self) {
    int selected = chosen(field(self->owner, 0x290));
    // Saving "gamepad" would fall through to the Mac parser's mouse default.
    if (selected == Controller) {
        if (available) ChooseInput(Controller);
    } else {
        ((void (*)(Listener *))(base + ChangeMethod))(self);
        if (selected == Mouse || selected == WASD) ChooseInput(selected);
    }
}

static bool observeChoice(void *tab, void *picker) {
    Result signal = ((Result (*)(void *, int))(base + GetSignal))((char *)picker + 0x348, 0);
    Listener *listener = signal.words[0] ? field((void *)signal.words[0], 8) : NULL;
    bool valid = hasType(listener, MethodListener) && listener->owner == tab;
    if (valid) {
        if (!changeMethods[0]) {
            memcpy(changeMethods, (void *)(base + MethodListener), sizeof changeMethods);
            changeMethods[4] = (uintptr_t)change;
        }
        listener->methods = (uintptr_t)changeMethods;
    }
    ((void (*)(Result *))(base + ReleaseSignal))(&signal);
    return valid;
}

static bool addController(void *tab, void *picker) {
    TaggedMode *(*item)(void *, size_t) = (void *)(base + Item);
    TaggedMode *first = item(picker, 0), *second = item(picker, 1);
    if (!hasType(first, MethodTag) || !hasType(second, MethodTag) ||
        first->value != Mouse || second->value != WASD || !observeChoice(tab, picker)) return false;
    Result title = ((Result (*)(unsigned))(base + Localize))(*(unsigned *)(base + ControllerLabel));
    TaggedMode value = {base + MethodTag, Controller, {0}};
    size_t row = ((size_t (*)(void *, Result *, TaggedMode *, bool, int))(base + AddMethod))(
        picker, &title, &value, true, 0);
    if (((int8_t *)&title)[23] < 0)
        ((void (*)(void *))(base + ReleaseLabel))((void *)title.words[0]);
    if (row != 2) return false;

    const uintptr_t *path = (void *)(base + ControllerIcon);
    Result image = ((Result (*)(uintptr_t, uintptr_t, int))(base + LoadImage))(path[0], path[1], 0);
    ((void (*)(void *, size_t, Result *))(base + SetImage))(picker, row, &image);
    if (image.words[1]) ((void (*)(void *))(base + ReleaseImage))((void *)image.words[1]);
    return true;
}

// The tab has already built both sets of controls. Its refresh function reads
// the saved two-mode setting. Update visibility for the live controller mode.
static void controllerControls(void *tab) {
    void (*show)(void *, bool) = (void *)(base + ShowControl);
    void (*hideRow)(void *, uintptr_t) = (void *)(base + HideKeyboardRow);
    void **start = field(tab, 0x338), **end = field(tab, 0x340);
    size_t bytes = (uintptr_t)end - (uintptr_t)start;
    if (bytes > 128 * sizeof(void *) || bytes % sizeof(void *) || (!start && bytes)) return;
    if (field(tab, 0x310)) show(field(tab, 0x310), false);
    if (field(tab, 0x2a0)) show(field(tab, 0x2a0), false);
    for (void **p = start; p != end; p++) if (*p) show(*p, true);
    if (field(tab, 0x318)) show(field(tab, 0x318), true);
    if (field(tab, 0x330)) show(field(tab, 0x330), true);
    const size_t rows[] = {0x2a8, 0x2c0, 0x2e0, 0x2f8};
    for (size_t i = 0; i < sizeof rows / sizeof *rows; i++)
        if (((uint8_t *)tab)[rows[i] + 8])
            hideRow(field(tab, 0x2d0), (uintptr_t)field(tab, rows[i]));
}

void SyncInputMethod(uintptr_t image, int mode, uint32_t device) {
    static int lastMode;
    static uint32_t lastDevice;
    base = image;
    available = device != 0;
    void *states = field((void *)base, States);
    if (states && (mode == Controller || mode == WASD || mode == Mouse))
        syncHud(field(states, 0xc8), mode == Controller ? device : 0,
                (void *)(base + IsTopState), (void *)(base + CanSwitchScheme), (void *)(base + BuildScheme));
    // Follow the manager's current subscription. A scene change destroys the tab.
    Listener *listener = field((void *)(base + Manager), 0x90);
    if (!hasType(listener, TabListener) || !hasType(listener->owner, InputTab)) {
        lastMode = 0;
        return;
    }
    void *tab = listener->owner, *picker = field(tab, 0x290);
    if (!hasType(picker, MethodPicker)) return;
    size_t bytes = (uintptr_t)field(picker, 0x5a8) - (uintptr_t)field(picker, 0x5a0);
    if (bytes == 32) {
        // Observe keyboard choices even before hotplug. The native picker
        // disables its Controller row while the provider has no devices.
        if (!addController(tab, picker)) return;
        lastMode = 0;
    } else if (bytes != 48) return;
    if (mode == lastMode && device == lastDevice) return;
    lastMode = mode;
    lastDevice = device;
    bool (*selectRow)(void *, size_t) = (void *)(base + SelectRow);
    if (available && mode == Controller) {
        ((void (*)(void *))(base + RefreshDevices))(tab);
        selectRow(picker, 2);
        controllerControls(tab);
    } else if (mode == Mouse || mode == WASD) {
        selectRow(picker, mode == WASD);
        ((void (*)(void *))(base + RefreshInput))(tab);
    }
}
