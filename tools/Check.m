// Read-only client check. Share the launcher's path, signing and arm64 policy.
#import "Game.h"
#import "Patch.h"

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc > 2) return 64;
        NSString *input = argc == 2 ? [NSString stringWithUTF8String:argv[1]] : @"";
        if (!input) {
            fputs("Invalid game path. Expected UTF-8.\n", stderr);
            return 1;
        }
        NSString *path = PGGamePath(input);
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
            fprintf(stderr, "Missing native Mac client at %s\n", path.fileSystemRepresentation);
            return 2;
        }
        NSString *app = nil;
        NSString *error = PGCheckGame(input, &app);
        if (error) {
            fprintf(stderr, "Incompatible or unverified client. %s\n", error.UTF8String);
            return 1;
        }
        puts([app stringByAppendingPathComponent:@"Contents/MacOS/" POE_NAME].fileSystemRepresentation);
    }
}
