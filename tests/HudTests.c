// Drive the in-game layout boundary without loading or starting the client.
#include "../src/Settings.c"
#include <assert.h>
#include <stdio.h>

void ChooseInput(int mode) { (void)mode; }
static uint8_t state[0x500], ui[0x5b2];
static uintptr_t handler;
static int requests, lastScheme;
static bool active, allowed, failed;

static void put(size_t offset, void *value) { memcpy(state + offset, &value, sizeof value); }
static bool top(void *s) { assert(s == state); return active; }
static bool canSwitch(void *s) { assert(s == state && active); return allowed; }
static Result build(void *s, int scheme) {
    assert(s == state && allowed && !field(state, 0x4b8));
    requests++;
    lastScheme = scheme;
    return (Result){{failed ? 0 : (uintptr_t)ui}};
}

static void install(bool controller) {
    ui[0x5b0] = controller;
    ui[0x5b1] = 1;
    handler = controller ? ControllerHandler : KeyboardHandler;
    put(0x4b8, NULL);
}

static float tick(uint32_t device) {
    float delay = 0;
    memcpy(state + 0x4f8, &delay, sizeof delay);
    syncHud(state, device, top, canSwitch, build);
    memcpy(&delay, state + 0x4f8, sizeof delay);
    return delay;
}

int main(void) {
    active = allowed = true;
    put(0x2e8, ui);
    put(0x2f0, &handler);
    put(0x310, ui);
    state[0x318] = 1;
    install(false);
    assert(!tick(2) && !requests); // wrong state
    put(0, (void *)(uintptr_t)InGame);
    assert(!tick(0) && !requests);
    allowed = false;
    assert(!tick(2) && !requests);
    allowed = true;
    assert(tick(2) > 0 && requests == 1 && lastScheme == 1);
    assert(field(state, 0x4b8) == ui);
    tick(2);
    assert(requests == 1); // outstanding future
    install(true);
    assert(tick(2) > 0 && requests == 1);
    active = false;
    assert(tick(4) > 0 && tick(0) > 0 && requests == 1); // overlay owns the foreground
    active = true;
    assert(tick(4) > 0 && requests == 2 && lastScheme == 1);
    install(true);
    assert(tick(4) > 0 && requests == 2);
    handler = 0;
    assert(!tick(0) && requests == 2);
    install(true);
    assert(tick(0) > 0 && requests == 3 && lastScheme == 0);
    install(false);
    assert(!tick(0) && requests == 3);
    failed = true;
    assert(!tick(2) && !field(state, 0x4b8));
    puts("PASS: HUD layout, overlay lifetime, pending builds, profile changes and keyboard return");
}
