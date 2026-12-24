// The Mac client never initializes one pointer (+0x628) of its equipment preview
// object. With recycled memory it holds leftovers, and opening a panel that shows
// the character crashes the game, with or without this add-on. Hand out that block
// zeroed: null is the value the client itself tests for. No other size is touched,
// and a client that initializes the field simply overwrites the zero.
//
// The client has its own operator new, so interposing that would do nothing. It
// asks libSystem for size + 16 bytes aligned to 16 and returns the block + 16.
#include <os/log.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include "Alloc.h"

enum { HEADER = 16, PREVIEW_SIZE = 0x690, PREVIEW_FIELD = 0x628 };
static atomic_uint blocks, leftovers;

static int zeroedPreview(void **block, size_t alignment, size_t size) {
    int error = posix_memalign(block, alignment, size);
    if (!error && size == HEADER + PREVIEW_SIZE && alignment == HEADER) {
        void *field;
        memcpy(&field, (char *)*block + HEADER + PREVIEW_FIELD, sizeof field);
        memset(*block, 0, size);
        atomic_fetch_add_explicit(&blocks, 1, memory_order_relaxed);
        if (field) atomic_fetch_add_explicit(&leftovers, 1, memory_order_relaxed);
    }
    return error;
}

// dyld applies this while loading a launch library. It does not rebind this image,
// so the call above still reaches the real allocator.
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement, *original; } interpose[] = {
    {(const void *)zeroedPreview, (const void *)posix_memalign},
};

// Log outside the allocator, on the main thread. The count can rise every frame
// while a panel is open, so wait for it to double.
void AllocReport(void) {
    static unsigned next = 1;
    unsigned now = atomic_load_explicit(&blocks, memory_order_relaxed);
    if (now < next) return;
    next = now * 2;
    os_log(OS_LOG_DEFAULT, "[poe2-gamepad] equipment preview memory cleared, blocks=%{public}u with-leftovers=%{public}u",
           now, atomic_load_explicit(&leftovers, memory_order_relaxed));
}
