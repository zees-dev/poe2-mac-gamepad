// Game checks use private copies and a test child process as the launch target.
#include "../launcher/Game.m"
#include <stdio.h>

static int failures, checks;

#define CHECK(cond)                                                                  \
    do {                                                                             \
        checks++;                                                                    \
        if (!(cond)) {                                                               \
            failures++;                                                              \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
        }                                                                            \
    } while (0)

static NSFileManager *fm;
static NSString *root;

static BOOL Says(NSString *message, NSString *part) {
    if (message && [message containsString:part]) return YES;
    fprintf(stderr, "  got: %s\n", message ? message.UTF8String : "nil");
    return NO;
}

static NSString *In(NSString *path) {
    return [root stringByAppendingPathComponent:path];
}

static int Run(NSString *tool, NSArray<NSString *> *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = args;
    task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:NULL]) return -1;
    [task waitUntilExit];
    return task.terminationStatus;
}

static NSString *Clone(NSString *from, NSString *to) {
    [fm createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    return [fm copyItemAtPath:from toPath:to error:NULL] ? to : nil;
}

static void TestPaths(void) {
    NSString *def = PGDefaultGamePath(), *home = NSHomeDirectory();
    CHECK([def isEqualToString:[home stringByAppendingString:@"/Library/Application Support/Path of Exile 2/Path of Exile 2.app"]]);
    CHECK([PGGamePath(@"") isEqualToString:def]);
    CHECK([PGGamePath(@" \n") isEqualToString:def]);
    CHECK([PGGamePath(@"~/My Games") isEqualToString:[home stringByAppendingString:@"/My Games/Path of Exile 2.app"]]);
    CHECK([PGGamePath(@" /A B/Path of Exile 2.app/ ") isEqualToString:@"/A B/Path of Exile 2.app"]);
    CHECK([PGGamePath(@"/A B/Other.APP") isEqualToString:@"/A B/Other.APP"]);
    CHECK([PGGamePath(@"/A B/./C//") isEqualToString:@"/A B/C/Path of Exile 2.app"]);
}

static void TestBadPaths(void) {
    CHECK(Says(PGCheckLaunch(PGDefaultGamePath()), @"Install a fresh copy"));
    CHECK(Says(PGCheckGame(@"Games/Path of Exile 2.app", NULL), @"full path"));
    CHECK(Says(PGCheckGame(In(@"missing"), NULL), @"No game found"));
    [fm createDirectoryAtPath:In(@"Empty Folder") withIntermediateDirectories:YES attributes:nil error:NULL];
    CHECK(Says(PGCheckGame(In(@"Empty Folder"), NULL), @"No game found"));
    [fm createDirectoryAtPath:In(@"File") withIntermediateDirectories:YES attributes:nil error:NULL];
    CHECK([NSData.data writeToFile:In(@"File/Path of Exile 2.app") atomically:NO]);
    CHECK(Says(PGCheckGame(In(@"File"), NULL), @"No game found"));

    // Unsigned look-alike with GGG's identifier and executable name.
    NSString *fake = In(@"Fake/Path of Exile 2.app");
    [fm createDirectoryAtPath:[fake stringByAppendingPathComponent:@"Contents/MacOS"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [@{@"CFBundleIdentifier": @POE_BUNDLE, @"CFBundleExecutable": @"Path of Exile 2", @"CFBundleVersion": @"1"}
        writeToFile:[fake stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES];
    [fm copyItemAtPath:@"/usr/bin/true" toPath:[fake stringByAppendingPathComponent:@"Contents/MacOS/Path of Exile 2"] error:NULL];
    CHECK(Says(PGCheckGame(In(@"Fake"), NULL), @"verify the signed game"));
}

static void TestArchAndArchive(void) {
    CHECK(HasArm64(NSBundle.mainBundle.executablePath));
    CHECK(!HasArm64(In(@"File/Path of Exile 2.app")));

    NSString *archiveApp = In(@"Archive/Path of Exile 2.app");
    NSString *archiveFile = In(@"Archive/Content.ggpk");
    [fm createDirectoryAtPath:archiveApp withIntermediateDirectories:YES attributes:nil error:NULL];
    CHECK(!HasContentArchive(archiveApp));
    [fm createDirectoryAtPath:archiveFile withIntermediateDirectories:NO attributes:nil error:NULL];
    CHECK(!HasContentArchive(archiveApp));
    CHECK([fm removeItemAtPath:archiveFile error:NULL]);
    CHECK([NSData.data writeToFile:archiveFile atomically:NO]);
    CHECK(HasContentArchive(archiveApp));
}

static void TestInstalled(void) {
    NSString *installed = PGDefaultGamePath(), *boot = @"/Applications/Path of Exile 2.app";
    if (![fm fileExistsAtPath:installed]) {
        puts("SKIP: no native Mac client at the default path");
        return;
    }
    CHECK(PGCheckGame(@"", NULL) == nil);
    CHECK(PGCheckGame(installed, NULL) == nil);
    CHECK(PGCheckGame(installed.stringByDeletingLastPathComponent.stringByAbbreviatingWithTildeInPath, NULL) == nil);

    NSString *custom = Clone(installed, In(@"My Games/Path of Exile 2.app")), *app = nil;
    CHECK(custom != nil);
    CHECK(PGCheckGame([In(@"My Games") stringByAppendingString:@"/"], &app) == nil && [app isEqualToString:custom]);
    CHECK(PGCheckGame(custom.stringByAbbreviatingWithTildeInPath, NULL) == nil);
    [fm createSymbolicLinkAtPath:In(@"Linked Folder") withDestinationPath:In(@"My Games") error:NULL];
    CHECK(PGCheckGame(In(@"Linked Folder"), &app) == nil && [app isEqualToString:custom]);

    NSString *plist = [Clone(installed, In(@"Edited/Path of Exile 2.app")) stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:plist];
    info[@"CFBundleVersion"] = @"999999";
    CHECK([info writeToFile:plist atomically:YES]);
    CHECK(Says(PGCheckGame(In(@"Edited"), NULL), @"verify the signed game"));

    NSString *tampered = [Clone(installed, In(@"Tampered/Path of Exile 2.app")) stringByAppendingPathComponent:@"Contents/MacOS/Path of Exile 2"];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:tampered];
    CHECK(handle != nil);
    [handle seekToEndOfFile];
    [handle writeData:[NSData dataWithBytes:"x" length:1]];
    [handle closeFile];
    CHECK(Says(PGCheckGame(In(@"Tampered"), NULL), @"verify the signed game"));

    NSString *exe = [Clone(installed, In(@"Escape/Path of Exile 2.app")) stringByAppendingPathComponent:@"Contents/MacOS/Path of Exile 2"];
    CHECK([fm removeItemAtPath:exe error:NULL]);
    CHECK([fm createSymbolicLinkAtPath:exe withDestinationPath:[installed stringByAppendingPathComponent:@"Contents/MacOS/Path of Exile 2"] error:NULL]);
    CHECK(Says(PGCheckGame(In(@"Escape"), NULL), @"verify the signed game"));

    if (![fm fileExistsAtPath:boot]) {
        puts("SKIP: no bootstrapper in /Applications");
        return;
    }
    if (!HasContentArchive(boot)) {
        NSString *message = PGCheckGame(@"/Applications", NULL);
        CHECK(Says(message, @"bootstrapper") && Says(message, @"Use Default"));
        [fm createSymbolicLinkAtPath:In(@"BootLink.app") withDestinationPath:boot error:NULL];
        CHECK(Says(PGCheckGame(In(@"BootLink.app"), NULL), @"bootstrapper"));
    } else {
        CHECK(PGCheckGame(@"/Applications", NULL) == nil);
    }
    // A genuine GGG copy outside /Applications is accepted independent of CFBundleVersion.
    NSString *other = Clone(boot, In(@"Other Build/Path of Exile 2.app"));
    CHECK(other != nil);
    app = nil;
    CHECK(PGCheckGame(In(@"Other Build"), &app) == nil && [app isEqualToString:other]);
}

static void TestRunning(void) {
    BOOL running = PGGameIsRunning();
    CHECK(running == (Run(@"/usr/bin/pgrep", @[@"-ix", @"Path of Exile 2"]) == 0));
    // Safe either way: the guard refuses, or this unbundled binary has no library.
    NSString *message = PGLaunchGame(In(@"missing"));
    CHECK(Says(message, running ? @"Quit Path of Exile 2" : @"Install a fresh copy"));
    printf("note: game %s\n", running ? "running, guard verified" : "not running, guard not exercised");
}

static void TestLauncher(void) {
    NSString *built = [fm.currentDirectoryPath stringByAppendingPathComponent:@".build/PoE2Gamepad.dylib"];
    if (![fm fileExistsAtPath:built]) {
        puts("SKIP: run make first for the launcher library checks");
        return;
    }
    NSString *host = In(@"Host.app"), *lib = nil;
    [fm createDirectoryAtPath:[host stringByAppendingPathComponent:@"Contents/MacOS"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createDirectoryAtPath:[host stringByAppendingPathComponent:@"Contents/Frameworks"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [@{@"CFBundleIdentifier": @"dev.validator.host", @"CFBundleExecutable": @"Host", @"CFBundlePackageType": @"APPL"}
        writeToFile:[host stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES];
    [fm copyItemAtPath:NSBundle.mainBundle.executablePath toPath:[host stringByAppendingPathComponent:@"Contents/MacOS/Host"] error:NULL];
    [fm copyItemAtPath:built toPath:[host stringByAppendingPathComponent:Library] error:NULL];
    CHECK(Run(@"/usr/bin/codesign", @[@"--force", @"--sign", @"-", host]) == 0);
    CHECK(CheckLauncher(host, &lib) == nil && [lib isEqualToString:[host stringByAppendingPathComponent:Library]]);
    CHECK(Says(CheckLauncher(root, NULL), @"Install a fresh copy"));

    NSString *damaged = [Clone(host, In(@"Damaged.app")) stringByAppendingPathComponent:Library];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:damaged];
    [handle seekToEndOfFile];
    [handle writeData:[NSData dataWithBytes:"x" length:1]];
    [handle closeFile];
    CHECK(Says(CheckLauncher(In(@"Damaged.app"), NULL), @"Install a fresh copy"));

    CHECK([fm removeItemAtPath:[Clone(host, In(@"Missing.app")) stringByAppendingPathComponent:Library] error:NULL]);
    CHECK(Says(CheckLauncher(In(@"Missing.app"), NULL), @"Install a fresh copy"));

    NSString *linked = [Clone(host, In(@"Linked.app")) stringByAppendingPathComponent:Library];
    CHECK([fm removeItemAtPath:linked error:NULL] && [fm createSymbolicLinkAtPath:linked withDestinationPath:built error:NULL]);
    CHECK(Says(CheckLauncher(In(@"Linked.app"), NULL), @"Install a fresh copy"));

    CHECK(Clone(host, In(@"Co:lon/Host.app")) != nil);
    CHECK(Says(CheckLauncher(In(@"Co:lon/Host.app"), NULL), @"colon"));
}

static void TestSpawn(void) {
    // The only executable used here is this test host. The game is never started.
    NSString *app = In(@"Work Dir/Test.app"), *dest = Executable(app);
    CHECK(Clone(NSBundle.mainBundle.executablePath, dest) != nil);
    NSString *lib = @"/usr/lib/libSystem.B.dylib";
    CHECK(setenv("DYLD_FRAMEWORK_PATH", root.fileSystemRepresentation, 1) == 0);
    CHECK([NSProcessInfo.processInfo.environment[@"DYLD_FRAMEWORK_PATH"] isEqual:root]);
    NSTask *task = GameTask(app, lib);
    unsetenv("DYLD_FRAMEWORK_PATH");
    CHECK([task.executableURL.path isEqual:dest]);
    CHECK([task.currentDirectoryURL.path isEqual:app.stringByDeletingLastPathComponent]);
    CHECK([task.environment[@"DYLD_INSERT_LIBRARIES"] isEqual:lib]);
    CHECK(!task.environment[@"DYLD_FRAMEWORK_PATH"]);
    task.arguments = @[@"--test-child"];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    CHECK([task launchAndReturnError:NULL]);
    if (!task.processIdentifier) return;
    [task waitUntilExit];
    CHECK(task.terminationStatus == 0);
    NSString *seen = [[NSString alloc] initWithData:pipe.fileHandleForReading.readDataToEndOfFile encoding:NSUTF8StringEncoding];
    CHECK(([seen isEqual:[NSString stringWithFormat:@"%@\n%@\n", Real(app.stringByDeletingLastPathComponent), lib]]));
    CHECK(![GameTask(In(@"Missing.app"), lib) launchAndReturnError:NULL]);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        fm = NSFileManager.defaultManager;
        if (argc == 2 && !strcmp(argv[1], "--test-child")) {
            printf("%s\n%s\n", fm.currentDirectoryPath.fileSystemRepresentation, getenv("DYLD_INSERT_LIBRARIES") ?: "-");
            return 0;
        }
        if (![fm fileExistsAtPath:@"src/patch.rs"]) return 2;
        root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![fm createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:NULL]) return 2;
        root = Real(root);
        TestPaths();
        TestBadPaths();
        TestArchAndArchive();
        TestInstalled();
        TestRunning();
        TestLauncher();
        TestSpawn();
        CHECK([fm removeItemAtPath:root error:NULL]);
        printf("%s: %d launcher checks, %d failures\n", failures ? "FAIL" : "PASS", checks, failures);
        return failures != 0;
    }
}
