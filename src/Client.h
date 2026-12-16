#pragma once

#include "Pad.h"
#include <stddef.h>

// arm64 indirect result of the client's optional gamepad sample. The high
// byte of buttons is padding. Only three bytes are tested by the client.
typedef struct {
    uint32_t buttons;
    float lx, ly, rx, ry, lt, rt;
    uint8_t valid;
} GameSample;

_Static_assert(sizeof(GameSample) == 32 && offsetof(GameSample, valid) == 28, "sample result");
_Static_assert(offsetof(GameSample, lx) == 4 && offsetof(GameSample, rx) == 12, "stick offsets");

GameSample ClientSample(PadState pad);
uint32_t ClientArt(PadFamily family);
bool ClientWantsPad(GameSample previous, GameSample current);
