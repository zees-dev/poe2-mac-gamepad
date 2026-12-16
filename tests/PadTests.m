// Pad adapter tests. Built with -DPAD_TESTING they drive Pad.m through Apple
// writable profiles and controllers and GCControllerDid*Notification posts on a
// private notification center, so physical pads cannot affect the results.
// Built without it they smoke-test the production source. Guard and promotion
// rules are unit-tested in src/pad.rs.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#include <stdio.h>
#include "../src/Pad.h"

static int failures;
static int checks;

#define CHECK(cond)                                                           \
    do {                                                                      \
        checks++;                                                             \
        if (!(cond)) {                                                        \
            failures++;                                                       \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, \
                    #cond);                                                   \
        }                                                                     \
    } while (0)

static bool Neutral(PadState s) {
    return s.lx == 0 && s.ly == 0 && s.rx == 0 && s.ry == 0 && s.lt == 0 &&
           s.rt == 0 && s.buttons == 0;
}

#ifdef PAD_TESTING

enum {
    PadButtonA = 1 << 0, PadButtonB = 1 << 1,
    PadButtonDpadUp = 1 << 4, PadButtonDpadDown = 1 << 5,
    PadButtonDpadLeft = 1 << 6, PadButtonDpadRight = 1 << 7,
    PadButtonLeftTrigger = 1 << 15, PadButtonRightTrigger = 1 << 16,
};

static NSNotificationCenter *center;

static void Post(NSNotificationName name, id object) {
    [center postNotificationName:name object:object];
}

static void Begin(NSArray *existing) {
    PadStop();
    center = [[NSNotificationCenter alloc] init];
    PadTestUseSource(center, existing);
    PadStart();
}

// Every mapped control of one simulated profile sets only its own bit or axis.
static void TestProfile(GCExtendedGamepad *g, uint32_t family) {
    PadState s = PadTestSampleProfile(g);
    CHECK(s.connected && s.family == family && Neutral(s));

    GCControllerButtonInput *touchpad = nil;
    if (family == PadFamilyDualShock4) touchpad = ((GCDualShockGamepad *)g).touchpadButton;
    if (family == PadFamilyDualSense) touchpad = ((GCDualSenseGamepad *)g).touchpadButton;
    GCControllerButtonInput *buttons[] = {
        g.buttonA, g.buttonB, g.buttonX, g.buttonY, nil, nil, nil, nil,
        g.leftShoulder, g.rightShoulder, g.leftThumbstickButton, g.rightThumbstickButton,
        g.buttonMenu, g.buttonOptions, touchpad, g.leftTrigger, g.rightTrigger,
    };
    for (uint32_t i = 0; i < sizeof buttons / sizeof buttons[0]; i++) {
        if (!buttons[i]) continue;
        [buttons[i] setValue:1];
        s = PadTestSampleProfile(g);
        if (s.buttons != 1u << i)
            fprintf(stderr, "  family %u bit %u: buttons 0x%x\n", family, i, s.buttons);
        CHECK(s.buttons == 1u << i);
        [buttons[i] setValue:0];
    }
    CHECK((touchpad != nil) == (family == PadFamilyDualShock4 || family == PadFamilyDualSense));

    const struct { float x, y; uint32_t bits; } dpad[] = {
        {0, 1, PadButtonDpadUp}, {0, -1, PadButtonDpadDown},
        {-1, 0, PadButtonDpadLeft}, {1, 0, PadButtonDpadRight},
        {1, 1, PadButtonDpadUp | PadButtonDpadRight},
    };
    for (size_t i = 0; i < sizeof dpad / sizeof dpad[0]; i++) {
        [g.dpad setValueForXAxis:dpad[i].x yAxis:dpad[i].y];
        s = PadTestSampleProfile(g);
        CHECK(s.buttons == dpad[i].bits && s.lx == 0 && s.ly == 0);
    }
    [g.dpad setValueForXAxis:0 yAxis:0];

    [g.buttonHome setValue:1]; // reserved by the system, never reported
    CHECK(PadTestSampleProfile(g).buttons == 0);
    [g.buttonHome setValue:0];

    // Raw and independent axes, no deadzone. Simulated triggers press at any value.
    [g.leftThumbstick setValueForXAxis:0.05f yAxis:-0.25f];
    [g.rightThumbstick setValueForXAxis:-0.75f yAxis:1.0f];
    [g.leftTrigger setValue:0.02f];
    [g.rightTrigger setValue:0.875f];
    s = PadTestSampleProfile(g);
    CHECK(s.lx == 0.05f && s.ly == -0.25f && s.rx == -0.75f && s.ry == 1.0f);
    CHECK(s.lt == 0.02f && s.rt == 0.875f);
    CHECK(s.buttons == (PadButtonLeftTrigger | PadButtonRightTrigger));
}

static void TestFamilies(void) {
    TestProfile([GCController controllerWithExtendedGamepad].extendedGamepad, PadFamilyGeneric);
    TestProfile([[GCXboxGamepad alloc] init], PadFamilyXbox);
    TestProfile([[GCDualShockGamepad alloc] init], PadFamilyDualShock4);
    TestProfile([[GCDualSenseGamepad alloc] init], PadFamilyDualSense);
    CHECK(Neutral(PadTestSampleProfile(nil)) && !PadTestSampleProfile(nil).connected);
}

static void TestNotificationsAndOwnership(void) {
    Begin(@[ [GCController controllerWithMicroGamepad] ]);
    Post(GCControllerDidConnectNotification, [GCController controllerWithMicroGamepad]);
    Post(GCControllerDidConnectNotification, nil);
    Post(GCControllerDidConnectNotification, @"not a controller");
    CHECK(!PadPoll(true).connected);

    __weak GCController *weak;
    GCController *backup = [GCController controllerWithExtendedGamepad];
    @autoreleasepool {
        GCController *first = [GCController controllerWithExtendedGamepad];
        [first.extendedGamepad.buttonA setValue:1];
        weak = first;
        Post(GCControllerDidConnectNotification, first);
        Post(GCControllerDidConnectNotification, backup);
    }
    CHECK(weak != nil); // retained while listed
    PadState s = PadPoll(true);
    CHECK(s.connected && s.buttons == 0); // held on adoption
    [weak.extendedGamepad.buttonA setValue:0];
    PadPoll(true);
    [weak.extendedGamepad.buttonA setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonA);
    CHECK(PadPoll(false).connected && Neutral(PadPoll(false)));
    CHECK(PadPoll(true).buttons == 0); // A held since focus loss

    [backup.extendedGamepad.buttonB setValue:1];
    Post(GCControllerDidBecomeCurrentNotification, backup);
    CHECK(PadPoll(true).buttons == PadButtonB); // current, no guard
    Post(GCControllerDidBecomeCurrentNotification, weak);
    CHECK(PadPoll(true).buttons == PadButtonA);
    @autoreleasepool {
        Post(GCControllerDidDisconnectNotification, weak);
    }
    CHECK(weak == nil); // released once forgotten
    CHECK(PadPoll(true).connected);
    Post(GCControllerDidDisconnectNotification, backup);
    CHECK(!PadPoll(true).connected);
}

static void TestStopAndRestart(void) {
    GCController *c = [GCController controllerWithExtendedGamepad];
    Begin(@[]);
    Post(GCControllerDidConnectNotification, c);
    PadStart(); // idempotent: keeps pads and observers
    CHECK(PadPoll(true).connected);
    PadStop();
    CHECK(!PadPoll(true).connected);
    Post(GCControllerDidConnectNotification, c); // no longer observed
    CHECK(!PadPoll(true).connected);
    PadStop(); // idempotent

    PadTestUseSource(center, @[ c ]); // restart reads the existing list again
    PadStart();
    CHECK(PadPoll(true).connected);

    NSNotificationCenter *old = center;
    Begin(@[]); // the old source's observers are gone
    [old postNotificationName:GCControllerDidConnectNotification object:c];
    CHECK(!PadPoll(true).connected);
    PadStop();
}

#endif // PAD_TESTING

// Production source: whatever hardware is attached, unfocused input is neutral
// and the lifecycle is safe to repeat.
static void TestProductionSmoke(void) {
    PadState s = PadPoll(true);
    CHECK(!s.connected && Neutral(s)); // not started
    PadStart();
    PadStart();
    CHECK(Neutral(PadPoll(false)));
    PadStop();
    PadStop();
    s = PadPoll(true);
    CHECK(!s.connected && Neutral(s));
}

int main(void) {
    @autoreleasepool {
        CHECK(sizeof(PadState) == 36);
#ifdef PAD_TESTING
        TestFamilies();
        TestNotificationsAndOwnership();
        TestStopAndRestart();
        PadTestUseSource(nil, nil);
#endif
        TestProductionSmoke();
    }
    printf("%s: %d checks, %d failures\n", failures ? "FAIL" : "PASS", checks, failures);
    return failures ? 1 : 0;
}
