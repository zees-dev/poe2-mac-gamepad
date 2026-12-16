// Pad tests. Built with -DPAD_TESTING they drive Pad through Apple writable
// controllers (+[GCController controllerWithExtendedGamepad]) and real
// GCControllerDid*Notification posts on a private notification center, so
// physical pads and their notifications cannot affect the results. Built
// without it they run a hardware-independent smoke test of the production
// source.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#include <math.h>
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

static NSNotificationCenter *center;

static GCController *NewPad(void) {
    return [GCController controllerWithExtendedGamepad];
}

static void Connect(id controller) {
    [center postNotificationName:GCControllerDidConnectNotification object:controller];
}

static void Disconnect(id controller) {
    [center postNotificationName:GCControllerDidDisconnectNotification object:controller];
}

// Fresh private source with the given already-connected pads, then PadStart.
static void Begin(NSArray *existing) {
    PadStop();
    center = [[NSNotificationCenter alloc] init];
    PadTestUseSource(center, existing);
    PadStart();
}

static void Release(GCController *c) {
    GCExtendedGamepad *g = c.extendedGamepad;
    [g setStateFromExtendedGamepad:NewPad().extendedGamepad];
}

static void TestNoPad(void) {
    Begin(@[]);
    PadState s = PadPoll(true);
    CHECK(!s.connected);
    CHECK(s.family == PadFamilyGeneric);
    CHECK(Neutral(s));
    s = PadPoll(false);
    CHECK(!s.connected && Neutral(s));
}

static void TestExistingPadAndIndependentAnalog(void) {
    GCController *c = NewPad();
    Begin(@[ c ]);
    PadState s = PadPoll(true);
    CHECK(s.connected);
    CHECK(s.family == PadFamilyGeneric);
    CHECK(Neutral(s));

    GCExtendedGamepad *g = c.extendedGamepad;
    [g.leftThumbstick setValueForXAxis:0.5f yAxis:-0.25f];
    [g.rightThumbstick setValueForXAxis:-0.75f yAxis:1.0f];
    [g.leftTrigger setValue:0.125f];
    [g.rightTrigger setValue:0.875f];
    s = PadPoll(true);
    CHECK(s.lx == 0.5f && s.ly == -0.25f);
    CHECK(s.rx == -0.75f && s.ry == 1.0f);
    CHECK(s.lt == 0.125f && s.rt == 0.875f);

    // No added deadzone: small deflections pass through unchanged.
    [g.leftThumbstick setValueForXAxis:0.05f yAxis:0];
    [g.rightThumbstick setValueForXAxis:0 yAxis:-0.03f];
    [g.leftTrigger setValue:0];
    [g.rightTrigger setValue:0.02f];
    s = PadPoll(true);
    CHECK(s.lx == 0.05f && s.ly == 0 && s.rx == 0 && s.ry == -0.03f);
    CHECK(s.lt == 0 && s.rt == 0.02f);
}

static void TestEachButtonSetsOnlyItsBit(void) {
    GCController *c = NewPad();
    Begin(@[ c ]);
    GCExtendedGamepad *g = c.extendedGamepad;
    CHECK(PadPoll(true).buttons == 0);

    struct {
        GCControllerButtonInput *input;
        uint32_t bit;
    } cases[] = {
        {g.buttonA, PadButtonA},
        {g.buttonB, PadButtonB},
        {g.buttonX, PadButtonX},
        {g.buttonY, PadButtonY},
        {g.leftShoulder, PadButtonLeftShoulder},
        {g.rightShoulder, PadButtonRightShoulder},
        {g.leftThumbstickButton, PadButtonLeftStick},
        {g.rightThumbstickButton, PadButtonRightStick},
        {g.buttonMenu, PadButtonMenu},
        {g.buttonOptions, PadButtonOptions},
        {g.leftTrigger, PadButtonLeftTrigger},
        {g.rightTrigger, PadButtonRightTrigger},
        {g.buttonHome, 0}, // reserved by the system, never reported
    };
    uint32_t all = 0;
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        CHECK(cases[i].input != nil);
        [cases[i].input setValue:1];
        PadState s = PadPoll(true);
        if (s.buttons != cases[i].bit)
            fprintf(stderr, "  case %zu: buttons 0x%x want 0x%x\n", i, s.buttons, cases[i].bit);
        CHECK(s.buttons == cases[i].bit);
        [cases[i].input setValue:0];
        CHECK(PadPoll(true).buttons == 0);
        all |= cases[i].bit;
    }

    struct {
        float x, y;
        uint32_t bits;
    } dpad[] = {
        {0, 1, PadButtonDpadUp},
        {0, -1, PadButtonDpadDown},
        {-1, 0, PadButtonDpadLeft},
        {1, 0, PadButtonDpadRight},
        {1, 1, PadButtonDpadUp | PadButtonDpadRight},
        {-1, -1, PadButtonDpadDown | PadButtonDpadLeft},
    };
    for (size_t i = 0; i < sizeof dpad / sizeof dpad[0]; i++) {
        [g.dpad setValueForXAxis:dpad[i].x yAxis:dpad[i].y];
        PadState s = PadPoll(true);
        CHECK(s.buttons == dpad[i].bits);
        CHECK(s.lx == 0 && s.ly == 0 && s.rx == 0 && s.ry == 0 && s.lt == 0 && s.rt == 0);
        [g.dpad setValueForXAxis:0 yAxis:0];
        CHECK(PadPoll(true).buttons == 0);
        all |= dpad[i].bits;
    }

    // Everything at once; the generic profile has no touchpad.
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++)
        [cases[i].input setValue:1];
    [g.dpad setValueForXAxis:1 yAxis:1];
    uint32_t want = (all & ~(uint32_t)(PadButtonDpadDown | PadButtonDpadLeft));
    CHECK(PadPoll(true).buttons == want);
    CHECK(!(all & PadButtonTouchpad));
}

static void TestFamiliesAndTouchpad(void) {
    GCDualShockGamepad *ds4 = [[GCDualShockGamepad alloc] init];
    GCDualSenseGamepad *dse = [[GCDualSenseGamepad alloc] init];
    GCXboxGamepad *xbox = [[GCXboxGamepad alloc] init];
    GCExtendedGamepad *generic = NewPad().extendedGamepad;

    CHECK(PadTestSampleProfile(ds4).family == PadFamilyDualShock4);
    CHECK(PadTestSampleProfile(dse).family == PadFamilyDualSense);
    CHECK(PadTestSampleProfile(xbox).family == PadFamilyXbox);
    CHECK(PadTestSampleProfile(generic).family == PadFamilyGeneric);

    [ds4.touchpadButton setValue:1];
    [dse.touchpadButton setValue:1];
    CHECK(PadTestSampleProfile(ds4).buttons == PadButtonTouchpad);
    CHECK(PadTestSampleProfile(dse).buttons == PadButtonTouchpad);
    [ds4.touchpadButton setValue:0];
    CHECK(PadTestSampleProfile(ds4).buttons == 0);

    [dse.buttonA setValue:1];
    [dse.leftThumbstick setValueForXAxis:-0.5f yAxis:0.25f];
    PadState s = PadTestSampleProfile(dse);
    CHECK(s.buttons == (PadButtonA | PadButtonTouchpad));
    CHECK(s.lx == -0.5f && s.ly == 0.25f);
}

static void TestMicroAndForeignObjectsIgnored(void) {
    Begin(@[ [GCController controllerWithMicroGamepad] ]);
    CHECK(!PadPoll(true).connected);
    Connect([GCController controllerWithMicroGamepad]);
    Connect(nil);
    Connect(@"not a controller");
    CHECK(!PadPoll(true).connected);

    GCController *c = NewPad();
    Connect(c);
    CHECK(PadPoll(true).connected);
    Disconnect([GCController controllerWithMicroGamepad]);
    Disconnect(NewPad()); // never connected
    Disconnect(@"not a controller");
    CHECK(PadPoll(true).connected);
}

static void TestConnectDisconnectReconnect(void) {
    Begin(@[]);
    GCController *c = NewPad();
    // A first pad arriving with a button held reads neutral until released.
    PadPoll(true);
    GCController *held = NewPad();
    [held.extendedGamepad.buttonY setValue:1];
    Connect(held);
    CHECK(PadPoll(true).connected && PadPoll(true).buttons == 0);
    Disconnect(held);
    Connect(c);
    Connect(c); // duplicate notification
    CHECK(PadPoll(true).connected);
    [c.extendedGamepad.buttonA setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonA);

    Disconnect(c);
    PadState s = PadPoll(true);
    CHECK(!s.connected && s.family == PadFamilyGeneric && Neutral(s));

    // Reconnecting with A still held must not report it until released.
    Connect(c);
    s = PadPoll(true);
    CHECK(s.connected && s.buttons == 0);
    [c.extendedGamepad.buttonA setValue:0];
    CHECK(PadPoll(true).buttons == 0);
    [c.extendedGamepad.buttonA setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonA);

    // A fresh object for the same physical pad also works.
    Disconnect(c);
    GCController *again = NewPad();
    Connect(again);
    [again.extendedGamepad.buttonB setValue:1];
    CHECK(PadPoll(true).buttons == 0); // held across adoption
    [again.extendedGamepad.buttonB setValue:0];
    PadPoll(true);
    [again.extendedGamepad.buttonB setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonB);
}

static void TestStableFirstPadAndPromotion(void) {
    GCController *first = NewPad();
    GCController *second = NewPad();
    GCController *third = NewPad();
    Begin(@[ first, second ]);
    Connect(third);
    PadPoll(true);

    [second.extendedGamepad.buttonX setValue:1];
    [third.extendedGamepad.leftThumbstick setValueForXAxis:1 yAxis:0];
    PadState s = PadPoll(true);
    CHECK(s.connected && Neutral(s)); // backups never take over by input
    [first.extendedGamepad.buttonY setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonY);

    // Oldest backup is promoted; its held X stays suppressed until released.
    Disconnect(first);
    s = PadPoll(true);
    CHECK(s.connected && s.buttons == 0);
    Release(second);
    PadPoll(true);
    [second.extendedGamepad.buttonX setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonX);

    // The old first pad returns as a backup, behind third.
    Release(first);
    Connect(first);
    [first.extendedGamepad.buttonA setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonX);

    Disconnect(second);
    s = PadPoll(true);
    CHECK(s.connected && s.lx == 0); // third promoted, stick held
    Release(third);
    PadPoll(true);
    [third.extendedGamepad.buttonB setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonB);

    Disconnect(third);
    s = PadPoll(true);
    CHECK(s.connected && s.buttons == 0); // first promoted, A held
    [first.extendedGamepad.buttonA setValue:0];
    PadPoll(true);
    [first.extendedGamepad.buttonA setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonA);

    Disconnect(first);
    s = PadPoll(true);
    CHECK(!s.connected && Neutral(s));
}

static void TestCurrentNotification(void) {
    GCController *first = NewPad(), *next = NewPad();
    [first.extendedGamepad.buttonY setValue:1];
    [first.extendedGamepad.leftThumbstick setValueForXAxis:0.7f yAxis:0];
    Begin(@[first, next]);
    CHECK(Neutral(PadPoll(true)));
    [next.extendedGamepad.buttonY setValue:1];
    [next.extendedGamepad.leftThumbstick setValueForXAxis:0.7f yAxis:0];
    [center postNotificationName:GCControllerDidBecomeCurrentNotification object:next];
    CHECK(PadPoll(true).buttons == PadButtonY);
    CHECK(PadPoll(true).lx == 0.7f);
    [center postNotificationName:GCControllerDidBecomeCurrentNotification object:NewPad()];
    CHECK(PadPoll(true).buttons == PadButtonY);
    Disconnect(next);
    CHECK(PadPoll(true).connected && Neutral(PadPoll(true)));
    [first.extendedGamepad.buttonX setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonX);
    [center postNotificationName:GCControllerDidBecomeCurrentNotification object:next];
    CHECK(PadPoll(true).buttons == PadButtonX);
}

static void TestFocusLoss(void) {
    GCController *c = NewPad();
    Begin(@[ c ]);
    PadPoll(true);
    GCExtendedGamepad *g = c.extendedGamepad;
    [g.buttonA setValue:1];
    [g.leftShoulder setValue:1];
    [g.leftThumbstick setValueForXAxis:0.9f yAxis:0];
    [g.rightTrigger setValue:1];
    PadState s = PadPoll(true);
    CHECK(s.buttons == (PadButtonA | PadButtonLeftShoulder | PadButtonRightTrigger));
    CHECK(s.lx == 0.9f && s.rt == 1);

    s = PadPoll(false);
    CHECK(s.connected && s.family == PadFamilyGeneric && Neutral(s));

    // Back in focus with A, the left stick and the right trigger still held;
    // the shoulder was released while unfocused. Nothing held reads active.
    [g.leftShoulder setValue:0];
    [g.rightThumbstick setValueForXAxis:0 yAxis:0.6f]; // moved after focus loss
    s = PadPoll(true);
    CHECK(s.buttons == 0);
    CHECK(s.lx == 0 && s.ly == 0 && s.rt == 0);
    CHECK(s.rx == 0 && s.ry == 0);

    // Each control resumes independently once seen released.
    [g.leftShoulder setValue:1];
    [g.rightThumbstick setValueForXAxis:0 yAxis:0];
    s = PadPoll(true);
    CHECK(s.buttons == PadButtonLeftShoulder);
    [g.rightThumbstick setValueForXAxis:0 yAxis:0.6f];
    s = PadPoll(true);
    CHECK(s.ry == 0.6f && s.lx == 0 && s.rt == 0);

    [g.leftThumbstick setValueForXAxis:0.1f yAxis:0]; // inside the release band
    s = PadPoll(true);
    CHECK(s.lx == 0.1f);
    [g.leftThumbstick setValueForXAxis:0.9f yAxis:0];
    CHECK(PadPoll(true).lx == 0.9f);
    CHECK(PadPoll(true).rt == 0);
    [g.rightTrigger setValue:0];
    PadPoll(true);
    [g.rightTrigger setValue:0.7f];
    s = PadPoll(true);
    CHECK(s.rt == 0.7f && (s.buttons & PadButtonRightTrigger));
    CHECK(PadPoll(true).buttons & PadButtonLeftShoulder);
    CHECK(!(PadPoll(true).buttons & PadButtonA));
    [g.buttonA setValue:0];
    PadPoll(true);
    [g.buttonA setValue:1];
    CHECK(PadPoll(true).buttons & PadButtonA);

    // Unfocused with nothing held, then refocused: input resumes at once.
    Release(c);
    PadPoll(false);
    [g.buttonB setValue:1];
    PadPoll(false);
    [g.buttonB setValue:0];
    [g.leftTrigger setValue:0.4f];
    s = PadPoll(false);
    CHECK(Neutral(s));
    [g.leftTrigger setValue:0];
    PadPoll(true);
    [g.buttonB setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonB);
}

static void TestDirectSampling(void) {
    GCController *c = NewPad();
    Begin(@[ c ]);
    PadPoll(true);
    // Values change between polls with no notification or callback.
    for (int i = -4; i <= 4; i++) {
        float v = (float)i / 4.0f;
        [c.extendedGamepad.rightThumbstick setValueForXAxis:v yAxis:-v];
        PadState s = PadPoll(true);
        CHECK(s.rx == v && s.ry == -v && s.lx == 0 && s.ly == 0);
    }
    // A captured snapshot is an independent controller.
    [c.extendedGamepad.buttonA setValue:1];
    GCController *snap = [c capture];
    CHECK(snap.isSnapshot);
    [c.extendedGamepad.buttonA setValue:0];
    CHECK(PadPoll(true).buttons == 0);
}

static void TestStopAndRestart(void) {
    GCController *c = NewPad();
    Begin(@[]);
    Connect(c);
    PadStart(); // idempotent: keeps pads and observers
    CHECK(PadPoll(true).connected);
    Disconnect(c);
    CHECK(!PadPoll(true).connected);

    Connect(c);
    PadStop();
    CHECK(!PadPoll(true).connected);
    Connect(NewPad()); // no longer observed
    CHECK(!PadPoll(true).connected);
    PadStop(); // idempotent

    // Restart reads the already-connected list again.
    PadTestUseSource(center, @[ c ]);
    PadStart();
    CHECK(PadPoll(true).connected);

    // Stop removed the old observers: a restart on another source ignores the
    // old one.
    NSNotificationCenter *old = center;
    Begin(@[]);
    [old postNotificationName:GCControllerDidConnectNotification object:NewPad()];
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
    s = PadPoll(false);
    CHECK(Neutral(s));
    PadStop();
    PadStop();
    s = PadPoll(true);
    CHECK(!s.connected && Neutral(s));
}

int main(void) {
    @autoreleasepool {
        CHECK(sizeof(PadState) == 36);
#ifdef PAD_TESTING
        TestNoPad();
        TestExistingPadAndIndependentAnalog();
        TestEachButtonSetsOnlyItsBit();
        TestFamiliesAndTouchpad();
        TestMicroAndForeignObjectsIgnored();
        TestConnectDisconnectReconnect();
        TestStableFirstPadAndPromotion();
        TestCurrentNotification();
        TestFocusLoss();
        TestDirectSampling();
        TestStopAndRestart();
        PadTestUseSource(nil, nil);
#endif
        TestProductionSmoke();
    }
    printf("%s: %d checks, %d failures\n", failures ? "FAIL" : "PASS", checks, failures);
    return failures ? 1 : 0;
}
