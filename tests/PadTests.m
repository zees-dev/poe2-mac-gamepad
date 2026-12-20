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

// Stand-ins for hardware-only controller state: a family profile, model
// strings and a lightbar.
@interface FakeLight : NSObject
@property(nonatomic, copy) GCColor *color;
@end
@implementation FakeLight
@end

@interface TestController : GCController
@property(nonatomic, strong) GCExtendedGamepad *profile;
@property(nonatomic, copy) NSString *testVendor, *testCategory;
@property(nonatomic, strong) FakeLight *testLight;
@end
@implementation TestController
- (GCExtendedGamepad *)extendedGamepad { return self.profile; }
- (NSString *)vendorName { return self.testVendor; }
- (NSString *)productCategory { return self.testCategory; }
- (GCDeviceLight *)light { return (GCDeviceLight *)self.testLight; }
@end

static TestController *Make(GCExtendedGamepad *profile, NSString *vendor, NSString *category) {
    TestController *c = [[TestController alloc] init];
    c.profile = profile;
    c.testVendor = vendor;
    c.testCategory = category;
    return c;
}

// What GameController does for a real pad after each change; simulated
// controllers never call the handler themselves.
static void Deliver(GCController *c, GCControllerElement *element) {
    GCExtendedGamepad *g = c.extendedGamepad;
    if (g.valueChangedHandler) g.valueChangedHandler(g, element);
}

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
    CHECK(PadPoll(true).buttons == PadButtonB); // current, focus guard already cleared
    Post(GCControllerDidBecomeCurrentNotification, weak);
    CHECK(PadPoll(true).buttons == 0); // A still held since focus loss stays guarded
    [weak.extendedGamepad.buttonA setValue:0];
    PadPoll(true);
    [weak.extendedGamepad.buttonA setValue:1];
    CHECK(PadPoll(true).buttons == PadButtonA);
    @autoreleasepool {
        Post(GCControllerDidDisconnectNotification, weak);
    }
    CHECK(weak == nil); // released once forgotten
    CHECK(PadPoll(true).buttons == PadButtonB); // backup's held input survives disconnect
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

// Mixed families stay listed together, each read on its own, with one model
// key per model.
static void TestMultiplePads(void) {
    TestController *sense = Make([[GCDualSenseGamepad alloc] init], @"DualSense Wireless Controller", @"DualSense");
    TestController *sense2 = Make([[GCDualSenseGamepad alloc] init], @"DualSense Wireless Controller", @"DualSense");
    TestController *xbox = Make([[GCXboxGamepad alloc] init], @"Xbox Wireless Controller", @"Xbox One");
    TestController *shock = Make([[GCDualShockGamepad alloc] init], @"DUALSHOCK 4 Wireless Controller", @"DualShock 4");
    Begin(@[ sense ]);
    Post(GCControllerDidConnectNotification, xbox);
    Post(GCControllerDidConnectNotification, shock);
    Post(GCControllerDidConnectNotification, sense2);

    const void *s = (__bridge const void *)sense, *s2 = (__bridge const void *)sense2;
    const void *x = (__bridge const void *)xbox, *d = (__bridge const void *)shock;
    uint64_t key = PadModelKey(s);
    CHECK(key != 0 && PadModelKey(s2) == key);
    CHECK(PadModelKey(x) != 0 && PadModelKey(x) != key);
    CHECK(PadModelKey(d) != 0 && PadModelKey(d) != key && PadModelKey(d) != PadModelKey(x));
    CHECK(PadModelKey(NULL) == 0);
    CHECK(PadModelKey((__bridge const void *)[GCController controllerWithExtendedGamepad]) == 0);

    [shock.profile.buttonA setValue:1];
    Deliver(shock, shock.profile.buttonA);
    PadState out[4];
    const void *pads[] = {s, x, d, s2};
    const uint32_t families[] = {PadFamilyDualSense, PadFamilyXbox, PadFamilyDualShock4, PadFamilyDualSense};
    for (int i = 0; i < 4; i++) {
        CHECK(PadRead(pads[i], &out[i]) && out[i].connected && out[i].family == families[i]);
        CHECK(out[i].buttons == (pads[i] == d ? PadButtonA : 0u));
    }

    Post(GCControllerDidDisconnectNotification, xbox);
    CHECK(PadModelKey(x) == 0 && PadModelKey(s) == key && PadModelKey(s2) == key);
    PadStop();
    CHECK(PadModelKey(s) == 0);
}

// A press and release between two reads still reads pressed exactly once.
// Only the changed control latches: other held controls never do.
static void TestTapLatching(void) {
    GCController *c = [GCController controllerWithExtendedGamepad];
    GCExtendedGamepad *g = c.extendedGamepad;
    __block int forwarded = 0;
    g.valueChangedHandler = ^(GCExtendedGamepad *p, GCControllerElement *e) {
        (void)p; (void)e;
        forwarded++;
    };
    GCExtendedGamepadValueChangedHandler original = g.valueChangedHandler;
    Begin(@[]);
    Post(GCControllerDidConnectNotification, c);
    CHECK(PadPoll(true).buttons == 0);

    [g.buttonA setValue:1];
    Deliver(c, g.buttonA);
    [g.buttonA setValue:0];
    Deliver(c, g.buttonA);
    CHECK(forwarded == 2); // an existing handler still runs
    CHECK(PadPoll(true).buttons == PadButtonA);
    CHECK(PadPoll(true).buttons == 0); // latched once only

    [g.buttonB setValue:1];
    Deliver(c, g.buttonB);
    CHECK(PadPoll(true).buttons == PadButtonB);
    [g.leftThumbstick setValueForXAxis:0.5f yAxis:0];
    Deliver(c, g.leftThumbstick);
    [g.buttonB setValue:0];
    Deliver(c, g.buttonB);
    [g.leftThumbstick setValueForXAxis:0 yAxis:0];
    Deliver(c, g.leftThumbstick);
    CHECK(PadPoll(true).buttons == 0); // stick moves never re-latch a held B

    [g.dpad setValueForXAxis:0 yAxis:1];
    Deliver(c, g.dpad);
    CHECK(PadPoll(true).buttons == PadButtonDpadUp);
    [g.dpad setValueForXAxis:1 yAxis:1];
    Deliver(c, g.dpad);
    [g.dpad setValueForXAxis:0 yAxis:0];
    Deliver(c, g.dpad);
    CHECK(PadPoll(true).buttons == PadButtonDpadRight); // up was already held

    [g.leftTrigger setValue:0.5f];
    Deliver(c, g.leftTrigger);
    [g.leftTrigger setValue:0.8f];
    Deliver(c, g.leftTrigger);
    [g.leftTrigger setValue:0];
    Deliver(c, g.leftTrigger);
    CHECK(PadPoll(true).buttons == PadButtonLeftTrigger);
    CHECK(PadPoll(true).buttons == 0);

    [g.buttonA setValue:1];
    Deliver(c, g.buttonA);
    [g.buttonA setValue:0];
    Deliver(c, g.buttonA);
    CHECK(Neutral(PadPoll(false))); // a tap while unfocused is dropped
    CHECK(PadPoll(true).buttons == 0);

    Post(GCControllerDidDisconnectNotification, c);
    CHECK(g.valueChangedHandler == original); // restored on release
    PadStop();
}

// Only a listed controller's lightbar changes, and only from the main thread.
static void TestLight(void) {
    TestController *lit = Make([[GCDualSenseGamepad alloc] init], @"DualSense Wireless Controller", @"DualSense");
    lit.testLight = [FakeLight new];
    lit.testLight.color = [[GCColor alloc] initWithRed:0.25f green:0.5f blue:0.75f];
    TestController *dark = Make([[GCDualShockGamepad alloc] init], @"DUALSHOCK 4 Wireless Controller", @"DualShock 4");
    dark.testLight = [FakeLight new]; // no initial color
    TestController *plain = Make([[GCXboxGamepad alloc] init], @"Xbox Wireless Controller", @"Xbox One");
    TestController *stranger = Make([[GCDualSenseGamepad alloc] init], @"DualSense Wireless Controller", @"DualSense");
    stranger.testLight = [FakeLight new];
    Begin(@[ lit, dark, plain ]);
    const void *l = (__bridge const void *)lit;

    PadSetLight(NULL, true, 1, 0, 0);
    PadSetLight((__bridge const void *)plain, true, 1, 0, 0); // no lightbar
    PadSetLight((__bridge const void *)stranger, true, 1, 0, 0);
    CHECK(stranger.testLight.color == nil);

    PadSetLight(l, true, 2, -1, NAN);
    GCColor *color = lit.testLight.color;
    CHECK(color.red == 1 && color.green == 0 && color.blue == 0);
    PadSetLight(l, false, 1, 1, 1);
    color = lit.testLight.color;
    CHECK(color.red == 0.25f && color.green == 0.5f && color.blue == 0.75f);

    PadSetLight((__bridge const void *)dark, true, 0, 1, 0);
    CHECK(dark.testLight.color.green == 1);
    PadSetLight((__bridge const void *)dark, false, 0, 0, 0);
    color = dark.testLight.color;
    CHECK(color && color.red == 0 && color.green == 0 && color.blue == 0);

    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{
        PadSetLight(l, true, 0, 0, 1);
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    CHECK(lit.testLight.color.red == 0.25f); // ignored off the main thread

    Post(GCControllerDidDisconnectNotification, lit);
    PadSetLight(l, true, 0, 0, 1);
    CHECK(lit.testLight.color.blue == 0.75f); // no longer listed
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
        TestMultiplePads();
        TestTapLatching();
        TestLight();
        PadTestUseSource(nil, nil);
#endif
        TestProductionSmoke();
    }
    printf("%s: %d checks, %d failures\n", failures ? "FAIL" : "PASS", checks, failures);
    return failures ? 1 : 0;
}
