#include "Backend.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static int allocations;
static void *allocate(size_t len) {
    assert(len == sizeof(DeviceId));
    allocations++;
    return malloc(len);
}

int main(void) {
    PadMethods original = {0}, alien = {0};
    PadDevice wrong = {&alien}, device = {&original};
    assert(!BackendInstall(&wrong, &original, allocate));
    assert(wrong.methods == &alien);
    assert(BackendInstall(&device, &original, allocate));
    const PadMethods *api = device.methods;
    assert(api != &original && !original.list && !original.sample);
    assert(!api->list(&device).begin && !allocations);
    DeviceId id = DeviceForPad(PadFamilyDualShock4), other = 99;
    assert(!api->connected(&device, &id));
    assert(!api->sample(&device, &id).valid);
    assert(!api->art(&device, &id));

    PadState pad = {.family = PadFamilyDualShock4, .connected = true, .buttons = PadButtonA, .lx = -0.5625f};
    BackendPublish(pad);
    DeviceList list = api->list(&device);
    assert(list.begin && *list.begin == id && list.end == list.begin+1 && list.cap == list.end);
    free(list.begin);
    assert(allocations == 1);
    assert(api->connected(&device, &id) && !api->connected(&device, &other));
    assert(api->art(&device, &id) == 0x100000002ull && !api->art(&device, &other));
    GameSample sample = api->sample(&device, &id);
    assert(sample.valid && sample.buttons == 1024 && sample.lx == -0.5625f);
    assert(!api->sample(&device, &other).valid);
    DeviceId xbox = DeviceForPad(PadFamilyXbox);
    assert(xbox != id);
    pad = (PadState){.connected = true, .family = PadFamilyXbox,
                     .buttons = PadButtonLeftStick | PadButtonRightStick, .rx = 0.75f};
    BackendPublish(pad);
    assert(!api->connected(&device, &id) && !api->sample(&device, &id).valid);
    assert(!api->art(&device, &id) && api->art(&device, &xbox) == (PRESENT | 1));
    sample = api->sample(&device, &xbox);
    assert(sample.valid && sample.buttons == 0xc0 && sample.rx == 0.75f && sample.lx == 0);
    BackendPublish((PadState){.connected = true, .family = PadFamilyDualShock4});
    assert(api->art(&device, &id) == (PRESENT | 2) && !api->art(&device, &xbox));
    assert(!api->sample(&device, &id).buttons && !api->sample(&device, &xbox).valid);
    BackendPublish((PadState){0});
    assert(!api->sample(&device, &id).valid && !api->connected(&device, &id));
    assert(!api->list(&device).begin && allocations == 1);
    puts("PASS: provider ABI, device list ownership, empty and detached samples");
}
