#include "Client.h"

GameSample ClientSample(PadState pad) {
    if (!pad.connected) return (GameSample){0};
    static const uint32_t bit[] = {
        [0] = PadButtonDpadUp, [1] = PadButtonDpadDown,
        [2] = PadButtonDpadLeft, [3] = PadButtonDpadRight,
        [4] = PadButtonMenu, [5] = PadButtonOptions | PadButtonTouchpad,
        [6] = PadButtonLeftStick, [7] = PadButtonRightStick,
        [8] = PadButtonLeftShoulder, [9] = PadButtonRightShoulder,
        [10] = PadButtonA, [11] = PadButtonB, [12] = PadButtonX, [13] = PadButtonY,
        [14] = PadButtonLeftTrigger, [15] = PadButtonRightTrigger,
    };
    uint32_t buttons = 0;
    for (unsigned i = 0; i < sizeof bit / sizeof *bit; i++)
        if (pad.buttons & bit[i]) buttons |= 1u << i;
    return (GameSample){buttons, pad.lx, pad.ly, pad.rx, pad.ry, pad.lt, pad.rt, 1};
}

uint32_t ClientArt(PadFamily family) {
    switch (family) {
        case PadFamilyDualShock4: return 2;
        case PadFamilyDualSense: return 5;
        default: return 1;
    }
}

static bool tilted(float x, float y) {
    // The client's own device selection requires stick magnitude above 0.9.
    return x*x + y*y > 0.9f * 0.9f;
}

bool ClientWantsPad(GameSample previous, GameSample current) {
    return current.valid && ((current.buttons & ~previous.buttons) ||
        (tilted(current.lx, current.ly) && !tilted(previous.lx, previous.ly)) ||
        (tilted(current.rx, current.ry) && !tilted(previous.rx, previous.ry)));
}
