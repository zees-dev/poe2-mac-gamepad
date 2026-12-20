#pragma once
#include <stdbool.h>
#include <stdint.h>

// Main-thread interface to Apple GameController. See pad.rs for ownership.
typedef enum PadFamily {
    PadFamilyGeneric = 0,
    PadFamilyDualShock4 = 1,
    PadFamilyDualSense = 2,
    PadFamilyXbox = 3,
} PadFamily;

// Same layout as pad::PadState.
typedef struct PadState {
    bool connected;   // an extended gamepad is active
    uint32_t family;  // PadFamily of the active pad; PadFamilyGeneric when none
    // Raw framework values, no extra deadzone. Sticks are -1..1 with +y up;
    // triggers are 0..1. Every axis is reported independently.
    float lx, ly, rx, ry, lt, rt;
    uint32_t buttons; // Raw bits in the order read by Pad.m
} PadState;

// Pad.m: observe connections and adopt pads that are already connected.
// Idempotent.
void PadStart(void);

// Pad.m: stop observing and forget every pad. PadPoll then reports no pad.
void PadStop(void);

// pad.rs: sample the active pad now. When focused is false, connected and
// family are still reported but every input reads neutral.
PadState PadPoll(bool focused);

// Adapter boundary. pad.rs lists controllers by identity; Pad.m retains each
// one from a true PadAdopt until a true PadForget or PadReset.
bool PadAdopt(const void *controller);
void PadPromote(const void *controller);
bool PadForget(const void *controller);
void PadReset(void);
// Pad.m: the unguarded sample of a listed controller, including any button
// presses latched since the previous read; false without an extended profile.
bool PadRead(const void *controller, PadState *out);
// Pad.m: stable model key for reconnect seat affinity (0 if unavailable).
uint64_t PadModelKey(const void *controller);
// Pad.m: set or restore a retained controller's lightbar color on the main thread.
void PadSetLight(const void *controller, bool hasColor, float r, float g, float b);

#if defined(PAD_TESTING) && defined(__OBJC__)
@class GCExtendedGamepad, NSArray, NSNotificationCenter;
// Test builds only: take connection notifications from center and the
// already-connected list from existing instead of the real framework.
// Applies at the next PadStart.
void PadTestUseSource(NSNotificationCenter *center, NSArray *existing);
// Test builds only: the unguarded sample of one profile.
PadState PadTestSampleProfile(GCExtendedGamepad *profile);
#endif
