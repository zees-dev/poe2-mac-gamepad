#include "Client.h"
#include <assert.h>
#include <stdio.h>

static void checkButtons(void) {
    // Client prompt lookup order, verified separately from Apple's order.
    const uint32_t order[] = {
        PadButtonDpadUp, PadButtonDpadDown, PadButtonDpadLeft, PadButtonDpadRight,
        PadButtonMenu, PadButtonOptions, PadButtonLeftStick, PadButtonRightStick,
        PadButtonLeftShoulder, PadButtonRightShoulder,
        PadButtonA, PadButtonB, PadButtonX, PadButtonY,
        PadButtonLeftTrigger, PadButtonRightTrigger
    };
    for (unsigned i = 0; i < 16; i++) {
        PadState pad = {.connected = true, .buttons = order[i]};
        assert(ClientSample(pad).buttons == 1u << i);
    }
    PadState pad = {.connected = true, .family = PadFamilyDualShock4,
                    .buttons = PadButtonTouchpad | PadButtonLeftShoulder | PadButtonB};
    assert(ClientSample(pad).buttons == 0x920);
    assert(ClientArt(pad.family) == 2);
    assert(ClientArt(PadFamilyDualSense) == 5);
    assert(ClientArt(PadFamilyXbox) == 1);
}

int main(void) {
    checkButtons();
    PadState pad = {.connected = true, .lx = -0.75f, .ly = 0.38f, .rx = 0.23f,
                    .ry = -0.9f, .lt = 0.4f, .rt = 0.6f};
    GameSample sample = ClientSample(pad);
    assert(sample.valid && !sample.buttons);
    assert(sample.lx == pad.lx && sample.ly == pad.ly);
    assert(sample.rx == pad.rx && sample.ry == pad.ry);
    assert(sample.lt == pad.lt && sample.rt == pad.rt);
    assert(ClientWantsPad((GameSample){0}, sample));
    assert(!ClientWantsPad(sample, sample));
    pad.buttons = PadButtonB;
    assert(ClientWantsPad(sample, ClientSample(pad)));
    pad.connected = false;
    GameSample none = ClientSample(pad);
    assert(!none.valid && !none.buttons && !none.lx && !none.ly && !none.rx && !none.ry);
    assert(!none.lt && !none.rt && !ClientWantsPad(sample, none));
    pad = (PadState){.connected = true, .lx = 0.1f};
    assert(!ClientWantsPad(none, ClientSample(pad)));
    puts("PASS: gamepad frame, glyphs and activation");
}
