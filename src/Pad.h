// One-player gamepad input from Apple's GameController framework (macOS 13+).
//
// Call every function on the main thread: GameController delivers connection
// notifications there and the state is unsynchronised.
//
// Follow the extended gamepad macOS marks current. On disconnect, promote
// the first remaining pad.
// Controllers without an extended gamepad profile (Siri Remote and other micro
// gamepads) are ignored.
//
// Stuck-input guard: whenever input resumes after a gap (first pad adopted,
// backup promoted, focus regained) each control already held reads neutral
// until it is first seen released.
#ifndef PAD_H
#define PAD_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum PadFamily {
    PadFamilyGeneric = 0,
    PadFamilyDualShock4 = 1,
    PadFamilyDualSense = 2,
    PadFamilyXbox = 3,
} PadFamily;

// Bits of PadState.buttons, named after GCExtendedGamepad elements.
typedef enum PadButton {
    PadButtonA = 1 << 0,             // buttonA (Cross on PlayStation)
    PadButtonB = 1 << 1,             // buttonB (Circle)
    PadButtonX = 1 << 2,             // buttonX (Square)
    PadButtonY = 1 << 3,             // buttonY (Triangle)
    PadButtonDpadUp = 1 << 4,
    PadButtonDpadDown = 1 << 5,
    PadButtonDpadLeft = 1 << 6,
    PadButtonDpadRight = 1 << 7,
    PadButtonLeftShoulder = 1 << 8,  // L1 / LB
    PadButtonRightShoulder = 1 << 9, // R1 / RB
    PadButtonLeftStick = 1 << 10,    // L3, leftThumbstickButton
    PadButtonRightStick = 1 << 11,   // R3, rightThumbstickButton
    PadButtonMenu = 1 << 12,         // buttonMenu (Options / Start / Menu)
    PadButtonOptions = 1 << 13,      // buttonOptions (Share / Create / View)
    PadButtonTouchpad = 1 << 14,     // touchpad click, DualShock 4 and DualSense only
    PadButtonLeftTrigger = 1 << 15,  // leftTrigger.isPressed (framework threshold)
    PadButtonRightTrigger = 1 << 16, // rightTrigger.isPressed (framework threshold)
} PadButton;

typedef struct PadState {
    bool connected;   // an extended gamepad is active
    PadFamily family; // of the active pad; PadFamilyGeneric when none
    // Raw framework values, no extra deadzone. Sticks are -1..1 with +y up;
    // triggers are 0..1. Every axis is reported independently.
    float lx, ly, rx, ry, lt, rt;
    uint32_t buttons; // PadButton bits
} PadState;

// Observe connections and adopt pads that are already connected. Idempotent.
void PadStart(void);

// Sample the active pad now. When focused is false, connected and family are
// still reported but every input reads neutral.
PadState PadPoll(bool focused);

// Stop observing and forget every pad. PadPoll then reports no pad.
void PadStop(void);

#if defined(PAD_TESTING) && defined(__OBJC__)
@class GCController, GCExtendedGamepad, NSArray, NSNotificationCenter;
// Test builds only: take connection notifications from center and the
// already-connected list from existing instead of the real framework.
// Applies at the next PadStart.
void PadTestUseSource(NSNotificationCenter *center, NSArray *existing);
// Test builds only: the unguarded sample of one profile.
PadState PadTestSampleProfile(GCExtendedGamepad *profile);
#endif

#ifdef __cplusplus
}
#endif

#endif
