#pragma once
#include <stdint.h>

// Offsets from the standalone arm64 image header. Re-derive these from the
// signed executable before admitting any new release (see the workbench).
#define POE_BUILD "334252"
#define POE_UUID "1137CC34-9D9D-3173-BFE3-9B71D0752B4C"
#define POE_SHA256 "da7bc85969849be8c0fbae30161f55b7a0fa3d23a2eaa56d40780949ce493738"
enum {
    UpdateClient = 0x3230e14,
    ManagerReady = 0x61c8418,
    Manager = 0x61c8420,
    DeviceOffset = 0x108,
    EmptyMethods = 0x4d47970,
    Allocate = 0x331be78,
    PlayersReady = 0x4edcb60,
    Players = 0x4edcb80,
    Assigned = 0x209798c,
    Assign = 0x20975c8,
    CurrentMode = 0x27c6158,
    SetMode = 0x27c607c,
    Settings = 0x2067108,
    AutoSwitch = 0x207b4ec,
};

// InGameState owns an independent HUD and input handler for each UI scheme.
enum {
    States = 0x61cfe40, InGame = 0x4c00048,
    KeyboardHandler = 0x49730b8, ControllerHandler = 0x4972f68,
    IsTopState = 0x1f0cff8, CanSwitchScheme = 0x1945438, BuildScheme = 0x193e4c4,
};

static const uintptr_t ProviderStubs[] = {
    0x36e30c8, 0x36e30cc, 0x36e30e0, 0x36e30e8, 0x36e30ec, 0x36e30f0, 0x36e30f4,
    0x36e30f8, 0x36e30fc, 0x36e3100, 0x36e310c, 0x36e3114, 0x36e311c, 0x36e3128,
};

// Native Input tab on the same build. Source and lookup steps are in the sibling workbench.
enum {
    TabListener = 0x4b1ac58, InputTab = 0x4b14428, MethodPicker = 0x4d58108,
    MethodTag = 0x12c0df8, MethodListener = 0x4b1a9c8, ChangeMethod = 0x12c0f54,
    GetSignal = 0x8da0b8, ReleaseSignal = 0x4ab60,
    ControllerLabel = 0x3fc0be8, ControllerIcon = 0x4a92010,
    Localize = 0x2a1b468, ReleaseLabel = 0x331c2f0,
    LoadImage = 0x39fe150, ReleaseImage = 0x28eeef8,
    AddMethod = 0x398538c, SetImage = 0x3985f00,
    Item = 0x3985a20, Selected = 0x398626c, SelectRow = 0x39867b8,
    RefreshDevices = 0x127ce24, RefreshInput = 0x12801a0,
    ShowControl = 0x394cccc, HideKeyboardRow = 0x1262b1c,
};
