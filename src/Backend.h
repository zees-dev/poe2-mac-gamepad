#pragma once

#include "Client.h"

// Client-owned 4-byte IDs. The high word is the engaged flag for optional
// IDs and prompt types. Large return values use the arm64 x8 result buffer.
typedef uint32_t DeviceId;
static inline DeviceId DeviceForPad(PadFamily family) { return (DeviceId)family + 1; }
#define PRESENT (UINT64_C(1) << 32)

typedef struct { DeviceId *begin, *end, *cap; } DeviceList;
typedef struct PadDevice PadDevice;
typedef struct {
    void (*lifecycle[9])(void);
    DeviceList (*list)(PadDevice *);
    bool (*connected)(PadDevice *, const DeviceId *);
    uint64_t (*art)(PadDevice *, const DeviceId *);
    GameSample (*sample)(PadDevice *, const DeviceId *);
    void (*light)(void);
} PadMethods;
struct PadDevice { const PadMethods *methods; };

_Static_assert(sizeof(DeviceList) == 24 && sizeof(PadMethods) == 112, "arm64 gamepad ABI");
_Static_assert(offsetof(PadMethods, list) == 0x48 && offsetof(PadMethods, sample) == 0x60, "dispatch");

bool BackendInstall(PadDevice *device, const PadMethods *expected, void *(*allocate)(size_t));
GameSample BackendPublish(PadState pad);
