#import "Pad.h"

#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#include <math.h>

#if !__has_feature(objc_arc)
#error "Pad.m requires ARC (-fobjc-arc)"
#endif

// A latched control is released once each of its axes is within this band.
static const float kReleasedBand = 0.2f;

static NSMutableArray<GCController *> *gPads; // connection order; [0] is active
static NSNotificationCenter *gCenter;
static NSArray *gObservers;

// Latches: set gArm when input resumes after a gap; the next focused poll then
// holds every pressed control neutral until it is seen released.
static bool gArm;
static uint32_t gHeldButtons;
static bool gHeldLeftStick, gHeldRightStick, gHeldLeftTrigger, gHeldRightTrigger;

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

static void AddPad(id object) {
    if (![object isKindOfClass:GCController.class]) return;
    GCController *pad = object;
    if (!pad.extendedGamepad || [gPads indexOfObjectIdenticalTo:pad] != NSNotFound) return;
    if (gPads.count == 0) gArm = true;
    [gPads addObject:pad];
}

static void CurrentPad(id object) {
    NSUInteger index = [gPads indexOfObjectIdenticalTo:object];
    if (index == NSNotFound || !index) return;
    [gPads removeObjectAtIndex:index];
    [gPads insertObject:object atIndex:0];
    // Held controls belong to the previous pad. Keep any pending focus guard.
    gHeldButtons = 0;
    gHeldLeftStick = gHeldRightStick = gHeldLeftTrigger = gHeldRightTrigger = false;
}

static void RemovePad(id object) {
    NSUInteger index = [gPads indexOfObjectIdenticalTo:object];
    if (index == NSNotFound) return;
    if (index == 0) gArm = true;
    [gPads removeObjectAtIndex:index];
}

static PadFamily FamilyOf(GCExtendedGamepad *g) {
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
    const struct {
        __unsafe_unretained GCControllerButtonInput *input; // nil when absent
        uint32_t bit;
    } map[] = {
        {g.buttonA, PadButtonA},
        {g.buttonB, PadButtonB},
        {g.buttonX, PadButtonX},
        {g.buttonY, PadButtonY},
        {g.dpad.up, PadButtonDpadUp},
        {g.dpad.down, PadButtonDpadDown},
        {g.dpad.left, PadButtonDpadLeft},
        {g.dpad.right, PadButtonDpadRight},
        {g.leftShoulder, PadButtonLeftShoulder},
        {g.rightShoulder, PadButtonRightShoulder},
        {g.leftThumbstickButton, PadButtonLeftStick},
        {g.rightThumbstickButton, PadButtonRightStick},
        {g.buttonMenu, PadButtonMenu},
        {g.buttonOptions, PadButtonOptions},
        {touchpad, PadButtonTouchpad},
        {g.leftTrigger, PadButtonLeftTrigger},
        {g.rightTrigger, PadButtonRightTrigger},
    };
    for (size_t i = 0; i < sizeof map / sizeof map[0]; i++)
        if (map[i].input.isPressed) s.buttons |= map[i].bit;
    return s;
}

static bool Released(float x, float y) {
    return fabsf(x) <= kReleasedBand && fabsf(y) <= kReleasedBand;
}

void PadStart(void) {
    if (gObservers) return;
    gPads = [NSMutableArray array];
    gCenter = SourceCenter();
    // GameController posts these on the main thread; run the blocks inline.
    gObservers = @[
        [gCenter addObserverForName:GCControllerDidConnectNotification
                             object:nil
                              queue:nil
                         usingBlock:^(NSNotification *note) { AddPad(note.object); }],
        [gCenter addObserverForName:GCControllerDidBecomeCurrentNotification
                             object:nil
                              queue:nil
                         usingBlock:^(NSNotification *note) { CurrentPad(note.object); }],
        [gCenter addObserverForName:GCControllerDidDisconnectNotification
                             object:nil
                              queue:nil
                         usingBlock:^(NSNotification *note) { RemovePad(note.object); }],
    ];
    for (id pad in SourceExisting()) AddPad(pad);
    if (gCenter == NSNotificationCenter.defaultCenter) CurrentPad(GCController.current);
}

void PadStop(void) {
    for (id observer in gObservers) [gCenter removeObserver:observer];
    gObservers = nil;
    gCenter = nil;
    gPads = nil;
    gArm = false;
}

PadState PadPoll(bool focused) {
    PadState s = {0};
    GCExtendedGamepad *g = gPads.firstObject.extendedGamepad;
    if (!g) return s;
    if (!focused) {
        gArm = true;
        s.connected = true;
        s.family = FamilyOf(g);
        return s;
    }
    s = Sample(g);
    if (gArm) {
        gArm = false;
        gHeldButtons = UINT32_MAX;
        gHeldLeftStick = gHeldRightStick = gHeldLeftTrigger = gHeldRightTrigger = true;
    }
    gHeldButtons &= s.buttons;
    s.buttons &= ~gHeldButtons;
    gHeldLeftStick = gHeldLeftStick && !Released(s.lx, s.ly);
    gHeldRightStick = gHeldRightStick && !Released(s.rx, s.ry);
    gHeldLeftTrigger = gHeldLeftTrigger && !Released(s.lt, 0);
    gHeldRightTrigger = gHeldRightTrigger && !Released(s.rt, 0);
    if (gHeldLeftStick) s.lx = s.ly = 0;
    if (gHeldRightStick) s.rx = s.ry = 0;
    if (gHeldLeftTrigger) s.lt = 0;
    if (gHeldRightTrigger) s.rt = 0;
    return s;
}

#ifdef PAD_TESTING
PadState PadTestSampleProfile(GCExtendedGamepad *profile) {
    return profile ? Sample(profile) : (PadState){0};
}
#endif
