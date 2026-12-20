// Apple adapter for pad.rs: controller ownership, notifications, raw reads.
#import "Pad.h"

#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#include <math.h>
#include <stdatomic.h>

#if !__has_feature(objc_arc)
#error "Pad.m requires ARC (-fobjc-arc)"
#endif

enum { kButtonCount = 17, kDpadButtons = 0xF0 };

// Adapter state for one retained controller.
@interface PGPadRecord : NSObject {
@public
    _Atomic uint32_t latchedButtons; // presses since the last PadRead
    uint32_t seen;                   // pressed bits as of the last handler call
}
@property(nonatomic, strong) GCController *controller;
@property(nonatomic, copy) GCColor *defaultLight;
@property(nonatomic) uint64_t modelKey;
@property(nonatomic, copy) GCExtendedGamepadValueChangedHandler previousHandler;
@property(nonatomic, strong) dispatch_queue_t previousQueue;
@property(nonatomic) bool movedQueue;
@end
@implementation PGPadRecord
@end

static NSMutableArray<PGPadRecord *> *gRetained; // every pad pad.rs lists
static PGPadRecord *gAdopting;                    // the pad inside PadAdopt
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

// Identity lookup only: an unlisted pointer is never dereferenced.
static PGPadRecord *Find(const void *controller) {
    if (!controller) return nil;
    for (PGPadRecord *r in gRetained)
        if ((__bridge const void *)r.controller == controller) return r;
    if ((__bridge const void *)gAdopting.controller == controller) return gAdopting;
    return nil;
}

static uint32_t FamilyOf(GCExtendedGamepad *g) {
    if ([g isKindOfClass:GCDualSenseGamepad.class]) return PadFamilyDualSense;
    if ([g isKindOfClass:GCDualShockGamepad.class]) return PadFamilyDualShock4;
    if ([g isKindOfClass:GCXboxGamepad.class]) return PadFamilyXbox;
    return PadFamilyGeneric;
}

// Bit order consumed by BUTTONS in patch.rs. Missing controls are nil.
static void Inputs(GCExtendedGamepad *g, GCControllerButtonInput *__unsafe_unretained out[kButtonCount]) {
    uint32_t family = FamilyOf(g);
    GCControllerButtonInput *touchpad = nil;
    if (family == PadFamilyDualSense) touchpad = ((GCDualSenseGamepad *)g).touchpadButton;
    if (family == PadFamilyDualShock4) touchpad = ((GCDualShockGamepad *)g).touchpadButton;
    GCControllerButtonInput *__unsafe_unretained const inputs[kButtonCount] = {
        g.buttonA, g.buttonB, g.buttonX, g.buttonY,
        g.dpad.up, g.dpad.down, g.dpad.left, g.dpad.right,
        g.leftShoulder, g.rightShoulder, g.leftThumbstickButton, g.rightThumbstickButton,
        g.buttonMenu, g.buttonOptions, touchpad, g.leftTrigger, g.rightTrigger,
    };
    for (uint32_t i = 0; i < kButtonCount; i++) out[i] = inputs[i];
}

static uint32_t Pressed(GCExtendedGamepad *g) {
    GCControllerButtonInput *__unsafe_unretained inputs[kButtonCount];
    Inputs(g, inputs);
    uint32_t bits = 0;
    for (uint32_t i = 0; i < kButtonCount; i++)
        if (inputs[i].isPressed) bits |= 1u << i;
    return bits;
}

// The button bits one changed element can affect; 0 for sticks and the rest.
static uint32_t BitsOf(GCExtendedGamepad *g, GCControllerElement *element) {
    GCControllerDirectionPad *dpad = g.dpad;
    if (dpad && (element == dpad || element.collection == dpad)) return kDpadButtons;
    GCControllerButtonInput *__unsafe_unretained inputs[kButtonCount];
    Inputs(g, inputs);
    for (uint32_t i = 0; i < kButtonCount; i++)
        if (element == inputs[i]) return 1u << i;
    return 0;
}

static PadState Sample(GCExtendedGamepad *g) {
    return (PadState){
        .connected = true,
        .family = FamilyOf(g),
        .lx = g.leftThumbstick.xAxis.value,
        .ly = g.leftThumbstick.yAxis.value,
        .rx = g.rightThumbstick.xAxis.value,
        .ry = g.rightThumbstick.yAxis.value,
        .lt = g.leftTrigger.value,
        .rt = g.rightTrigger.value,
        .buttons = Pressed(g),
    };
}

static uint64_t ModelKeyOf(GCController *c) {
    GCExtendedGamepad *g = c.extendedGamepad;
    if (!g) return 0;
    uint64_t hash = 0xcbf29ce484222325ull; // FNV-1a 64
    uint32_t family = FamilyOf(g);
    const char *fields[] = {c.vendorName.UTF8String ?: "", c.productCategory.UTF8String ?: ""};
    for (size_t i = 0; i < sizeof family; i++)
        hash = (hash ^ (uint8_t)(family >> (8 * i))) * 0x100000001b3ull;
    for (size_t f = 0; f < sizeof fields / sizeof fields[0]; f++) {
        const char *p = fields[f];
        do hash = (hash ^ (uint8_t)*p) * 0x100000001b3ull; // the NUL separates fields
        while (*p++);
    }
    return hash ? hash : 1;
}

// Latch each newly pressed control of the changed element so a tap between two
// reads is still seen once. Sticks and held controls never latch.
static void Latch(PGPadRecord *r, GCExtendedGamepad *g, GCControllerElement *element) {
    uint32_t bits = BitsOf(g, element);
    if (!bits) return;
    uint32_t now = Pressed(g) & bits;
    uint32_t pressed = now & ~r->seen;
    r->seen = (r->seen & ~bits) | now;
    if (pressed) atomic_fetch_or_explicit(&r->latchedButtons, pressed, memory_order_release);
}

// Real pads deliver off the main thread so taps land during frame hitches.
static dispatch_queue_t InputQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create(
            "poe2-gamepad.input",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    });
    return queue;
}

static void Listen(PGPadRecord *r, GCExtendedGamepad *g) {
    GCController *c = r.controller;
    r->seen = Pressed(g);
    GCExtendedGamepadValueChangedHandler previous = g.valueChangedHandler;
    r.previousHandler = previous;
    // Test sources deliver inline. Another owner's handler keeps the queue it expects.
    if (!previous && gCenter == NSNotificationCenter.defaultCenter) {
        r.previousQueue = c.handlerQueue;
        r.movedQueue = true;
        c.handlerQueue = InputQueue();
    }
    __weak PGPadRecord *weak = r; // the record retains the controller
    g.valueChangedHandler = ^(GCExtendedGamepad *gamepad, GCControllerElement *element) {
        PGPadRecord *record = weak;
        if (record) Latch(record, gamepad, element);
        if (previous) previous(gamepad, element);
    };
}

static void Release(PGPadRecord *r) {
    GCController *c = r.controller;
    c.extendedGamepad.valueChangedHandler = r.previousHandler;
    if (r.movedQueue) c.handlerQueue = r.previousQueue;
    if (NSThread.isMainThread && c.light && r.defaultLight) c.light.color = r.defaultLight;
}

static void Connected(id object) {
    if (![object isKindOfClass:GCController.class]) return;
    GCController *c = object;
    GCExtendedGamepad *g = c.extendedGamepad;
    if (!g) return;
    PGPadRecord *r = [PGPadRecord new];
    r.controller = c;
    r.modelKey = ModelKeyOf(c);
    r.defaultLight = c.light.color;
    gAdopting = r; // PadRead and PadModelKey work during adoption
    bool adopted = PadAdopt((__bridge const void *)c);
    gAdopting = nil;
    if (!adopted) return;
    [gRetained addObject:r];
    Listen(r, g);
}

static void Disconnected(id object) {
    if (!PadForget((__bridge const void *)object)) return;
    PGPadRecord *r = Find((__bridge const void *)object);
    if (!r) return;
    Release(r);
    [gRetained removeObjectIdenticalTo:r];
}

bool PadRead(const void *controller, PadState *out) {
    PGPadRecord *r = Find(controller);
    GCExtendedGamepad *g = r.controller.extendedGamepad;
    if (!g) return false;
    *out = Sample(g);
    out->buttons |= atomic_exchange_explicit(&r->latchedButtons, 0, memory_order_acq_rel);
    return true;
}

uint64_t PadModelKey(const void *controller) {
    return Find(controller).modelKey;
}

static float Unit(float v) {
    return fminf(1, fmaxf(0, v)); // NaN reads 0
}

void PadSetLight(const void *controller, bool hasColor, float r, float g, float b) {
    if (!NSThread.isMainThread) return;
    PGPadRecord *record = Find(controller);
    GCDeviceLight *light = record.controller.light;
    if (!light) return;
    light.color = hasColor ? [[GCColor alloc] initWithRed:Unit(r) green:Unit(g) blue:Unit(b)]
                           : (record.defaultLight ?: [[GCColor alloc] initWithRed:0 green:0 blue:0]);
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
    for (PGPadRecord *r in gRetained) Release(r);
    gRetained = nil;
}

#ifdef PAD_TESTING
PadState PadTestSampleProfile(GCExtendedGamepad *profile) {
    return profile ? Sample(profile) : (PadState){0};
}
#endif
