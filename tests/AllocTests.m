// Same allocation pattern as the client: its operator new asks posix_memalign for
// size + 16 bytes. Run alone and with the add-on inserted: alloc-tests <0|1>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void *gameNew(size_t size) {
    void *block = NULL;
    return posix_memalign(&block, 16, size + 16) ? NULL : (char *)block + 16;
}

static int leftovers(size_t size) {
    enum { COUNT = 512 };
    static unsigned char *objects[COUNT];
    int dirty = 0;
    for (int round = 0; round < 6; round++) {
        for (int i = 0; i < COUNT; i++) {
            objects[i] = gameNew(size);
            void *field;
            memcpy(&field, objects[i] + 0x628, sizeof field);
            dirty += field != NULL;
            memset(objects[i], 0x5a, size);
        }
        for (int i = 0; i < COUNT; i++) free(objects[i] - 16);
    }
    return dirty;
}

int main(int argc, char **argv) {
    int zeroed = argc > 1 && atoi(argv[1]);
    int preview = leftovers(0x690), below = leftovers(0x680), above = leftovers(0x6a0);
    printf("preview object: %d of 3072 with leftovers (0x680: %d, 0x6a0: %d)\n", preview, below, above);
    if (zeroed ? preview != 0 : preview == 0) return fprintf(stderr, "unexpected preview memory\n"), 1;
    if (!below || !above) return fprintf(stderr, "other sizes must be left alone\n"), 1;
    return 0;
}
