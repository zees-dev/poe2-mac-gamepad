#include "Backend.h"
#include <os/lock.h>

// Sample once per frame on the main thread. The client's UI and input jobs
// can query the same frame from different threads.
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static GameSample frame;
static PadFamily active;
static void *(*clientAllocate)(size_t);

GameSample BackendPublish(PadState pad) {
    GameSample sample = ClientSample(pad);
    os_unfair_lock_lock(&lock);
    frame = sample;
    active = pad.family;
    os_unfair_lock_unlock(&lock);
    return sample;
}

static GameSample readSample(PadDevice *device, const DeviceId *id) {
    (void)device;
    os_unfair_lock_lock(&lock);
    GameSample result = id && *id == DeviceForPad(active) ? frame : (GameSample){0};
    os_unfair_lock_unlock(&lock);
    return result;
}

static bool isConnected(PadDevice *device, const DeviceId *id) {
    return readSample(device, id).valid != 0;
}

static uint64_t prompt(PadDevice *device, const DeviceId *id) {
    (void)device;
    os_unfair_lock_lock(&lock);
    uint64_t result = frame.valid && id && *id == DeviceForPad(active) ? PRESENT | ClientArt(active) : 0;
    os_unfair_lock_unlock(&lock);
    return result;
}

static DeviceList enumerate(PadDevice *device) {
    (void)device;
    os_unfair_lock_lock(&lock);
    DeviceId id = frame.valid ? DeviceForPad(active) : 0;
    os_unfair_lock_unlock(&lock);
    if (!id) return (DeviceList){0};
    // The caller owns this vector and frees it with the client's allocator.
    DeviceId *entry = clientAllocate(sizeof *entry);
    if (!entry) return (DeviceList){0};
    *entry = id;
    return (DeviceList){entry, entry + 1, entry + 1};
}

bool BackendInstall(PadDevice *device, const PadMethods *expected, void *(*allocate)(size_t)) {
    static PadMethods methods;
    if (!device || !expected || !allocate || device->methods != expected) return false;
    clientAllocate = allocate;
    methods = *expected;
    methods.list = enumerate;
    methods.connected = isConnected;
    methods.art = prompt;
    methods.sample = readSample;
    // Only this instance's input provider changes. Leave the shared table,
    // the object's lifetime and every other callback to the client.
    return __atomic_compare_exchange_n(&device->methods, &expected, &methods, false,
                                        __ATOMIC_RELEASE, __ATOMIC_RELAXED);
}
