#pragma once

#include <stdbool.h>
#include <stdint.h>

enum { Mouse = 1, Controller = 2, WASD = 4 };

void SyncInputMethod(uintptr_t image, int mode, uint32_t device);
void ChooseInput(int mode);
