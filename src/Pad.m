// Apple adapter for pad.rs: controller ownership, notifications, raw reads.
#import "Pad.h"

#import <Foundation/Foundation.h>
#import <GameController/GameController.h>

#if !__has_feature(objc_arc)
#error "Pad.m requires ARC (-fobjc-arc)"
#endif

static NSMutableArray<GCController *> *gRetained; // every pad pad.rs lists
static NSNotificationCenter *gCenter;
static NSArray *gObservers;

#ifdef PAD_TESTING
static NSNotificationCenter *gTestCenter;
static NSArray *gTestExisting;

void PadTestUseSource(NSNotificationCenter *center, NSArray *existing) {
    gTestCenter = center;
    gTestExisting = existing;
}
#endif

static NSNotificationCenter *SourceCenter(void) {
#ifdef PAD_TESTING
    if (gTestCenter) return gTestCenter;
#endif
    return NSNotificationCenter.defaultCenter;
}

static NSArray *SourceExisting(void) {
#ifdef PAD_TESTING
    if (gTestCenter) return gTestExisting;
#endif
    return GCController.controllers;
}

static void Connected(id object) {
    if (![object isKindOfClass:GCController.class] || !((GCController *)object).extendedGamepad) return;
    if (PadAdopt((__bridge const void *)object)) [gRetained addObject:object];
}

static void Disconnected(id object) {
    if (PadForget((__bridge const void *)object)) [gRetained removeObjectIdenticalTo:object];
}

static uint32_t FamilyOf(GCExtendedGamepad *g) {
    if ([g isKindOfClass:GCDualSenseGamepad.class]) return PadFamilyDualSense;
    if ([g isKindOfClass:GCDualShockGamepad.class]) return PadFamilyDualShock4;
    if ([g isKindOfClass:GCXboxGamepad.class]) return PadFamilyXbox;
    return PadFamilyGeneric;
}

static PadState Sample(GCExtendedGamepad *g) {
    PadState s = {
        .connected = true,
        .family = FamilyOf(g),
        .lx = g.leftThumbstick.xAxis.value,
        .ly = g.leftThumbstick.yAxis.value,
        .rx = g.rightThumbstick.xAxis.value,
        .ry = g.rightThumbstick.yAxis.value,
        .lt = g.leftTrigger.value,
        .rt = g.rightTrigger.value,
    };
    GCControllerButtonInput *touchpad = nil;
    if (s.family == PadFamilyDualSense) touchpad = ((GCDualSenseGamepad *)g).touchpadButton;
    if (s.family == PadFamilyDualShock4) touchpad = ((GCDualShockGamepad *)g).touchpadButton;
    // Bit order consumed by BUTTONS in patch.rs. Missing controls are nil.
    __unsafe_unretained GCControllerButtonInput *const inputs[] = {
        g.buttonA, g.buttonB, g.buttonX, g.buttonY,
        g.dpad.up, g.dpad.down, g.dpad.left, g.dpad.right,
        g.leftShoulder, g.rightShoulder, g.leftThumbstickButton, g.rightThumbstickButton,
        g.buttonMenu, g.buttonOptions, touchpad, g.leftTrigger, g.rightTrigger,
    };
    for (uint32_t i = 0; i < sizeof inputs / sizeof inputs[0]; i++)
        if (inputs[i].isPressed) s.buttons |= 1u << i;
    return s;
}

bool PadRead(const void *controller, PadState *out) {
    GCExtendedGamepad *g = ((__bridge GCController *)controller).extendedGamepad;
    if (!g) return false;
    *out = Sample(g);
    return true;
}

void PadStart(void) {
    if (gObservers) return;
    gRetained = [NSMutableArray array];
    gCenter = SourceCenter();
    // GameController posts these on the main thread; run the blocks inline.
    gObservers = @[
        [gCenter addObserverForName:GCControllerDidConnectNotification
                             object:nil
                              queue:nil
                         usingBlock:^(NSNotification *note) { Connected(note.object); }],
        [gCenter addObserverForName:GCControllerDidBecomeCurrentNotification
                             object:nil
                              queue:nil
                         usingBlock:^(NSNotification *note) {
                             PadPromote((__bridge const void *)note.object);
                         }],
        [gCenter addObserverForName:GCControllerDidDisconnectNotification
                             object:nil
                              queue:nil
                         usingBlock:^(NSNotification *note) { Disconnected(note.object); }],
    ];
    for (id pad in SourceExisting()) Connected(pad);
    if (gCenter == NSNotificationCenter.defaultCenter)
        PadPromote((__bridge const void *)GCController.current);
}

void PadStop(void) {
    for (id observer in gObservers) [gCenter removeObserver:observer];
    gObservers = nil;
    gCenter = nil;
    PadReset(); // before the release below
    gRetained = nil;
}

#ifdef PAD_TESTING
PadState PadTestSampleProfile(GCExtendedGamepad *profile) {
    return profile ? Sample(profile) : (PadState){0};
}
#endif
