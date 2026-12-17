#import "Game.h"
#import "Patch.h"
#import <mach/machine.h>
#import <Security/Security.h>
#import <AppKit/NSRunningApplication.h>

static NSString *const Name = @POE_NAME;
static NSString *const Bootstrapper = @"/Applications/" POE_NAME ".app";
static NSString *const Content = @"Content.ggpk";
static NSString *const GGG = @"identifier \"" POE_BUNDLE "\" and anchor apple generic and "
                             @"certificate leaf[subject.OU] = \"" POE_TEAM "\"";
static NSString *const Library = @"Contents/Frameworks/PoE2Gamepad.dylib";

NSString *PGDefaultGamePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/" POE_NAME "/" POE_NAME ".app"];
}

NSString *PGGamePath(NSString *input) {
    NSString *path = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!path.length) return PGDefaultGamePath();
    path = path.stringByStandardizingPath;
    if ([path.pathExtension caseInsensitiveCompare:@"app"] != NSOrderedSame)
        path = [path stringByAppendingPathComponent:[Name stringByAppendingPathExtension:@"app"]];
    return path;
}

BOOL PGGameIsRunning(void) {
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:@POE_BUNDLE].count > 0;
}

static NSString *Executable(NSString *app) {
    return [app stringByAppendingPathComponent:@"Contents/MacOS/" POE_NAME];
}

static NSString *Real(NSString *path) {
    char real[PATH_MAX];
    return realpath(path.fileSystemRepresentation, real) ? @(real) : nil;
}

static BOOL Signed(NSString *path, SecCSFlags flags, NSString *requirement) {
    SecStaticCodeRef code = NULL;
    SecRequirementRef req = NULL;
    BOOL ok = SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:path], kSecCSDefaultFlags, &code) == errSecSuccess &&
        (!requirement || SecRequirementCreateWithString((__bridge CFStringRef)requirement, kSecCSDefaultFlags, &req) == errSecSuccess) &&
        SecStaticCodeCheckValidity(code, flags | kSecCSStrictValidate | kSecCSCheckAllArchitectures, req) == errSecSuccess;
    if (code) CFRelease(code);
    if (req) CFRelease(req);
    return ok;
}

static BOOL HasArm64(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    NSArray *architectures = CFBridgingRelease(CFBundleCopyExecutableArchitecturesForURL((__bridge CFURLRef)url));
    return [architectures containsObject:@(CPU_TYPE_ARM64)];
}

static BOOL HasContentArchive(NSString *app) {
    NSString *archive = [app.stringByDeletingLastPathComponent stringByAppendingPathComponent:Content];
    BOOL dir = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:archive isDirectory:&dir] && !dir;
}

static BOOL IsBootstrapper(NSString *app) {
    return [app isEqualToString:Bootstrapper] && !HasContentArchive(app);
}

// Resolves the selected app and returns an error, or nil with *resolved set
// to the symlink-free bundle whose arm64 executable passed every check.
NSString *PGCheckGame(NSString *input, NSString **resolved) {
    NSString *path = PGGamePath(input);
    if (!path.absolutePath) return @"Enter the full path to Path of Exile 2.app or the folder that contains it.";
    NSString *app = Real(path);
    BOOL dir = NO;
    if (!app || ![NSFileManager.defaultManager fileExistsAtPath:app isDirectory:&dir] || !dir)
        return @"No game found here. Choose Path of Exile 2.app or its installation folder.";
    NSString *exe = Executable(app);
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
    if (![Real(exe) isEqualToString:exe] || ![info[@"CFBundleExecutable"] isEqual:Name] ||
        ![info[@"CFBundleIdentifier"] isEqual:@POE_BUNDLE] || !Signed(app, 0, GGG))
        return @"Couldn’t verify the signed game. Choose an unmodified copy of the native Mac client from GGG.";
    if (!HasArm64(exe))
        return @"This copy is not an Apple Silicon (arm64) build. Choose the native Mac client from GGG.";
    if (IsBootstrapper(app))
        return @"This copy is the bootstrapper. Click Use Default to check the game in Application Support.";
    if (resolved) *resolved = app;
    return nil;
}

// Returns an error, or nil with *library set to the verified bundled library.
static NSString *CheckLauncher(NSString *bundle, NSString **library) {
    NSString *real = Real(bundle), *lib = [real stringByAppendingPathComponent:Library];
    if ([lib containsString:@":"]) return @"Move the launcher to a folder without a colon in its path.";
    if (!real || ![Real(lib) isEqualToString:lib] || !Signed(real, kSecCSCheckNestedCode, nil) || !Signed(lib, 0, nil))
        return @"The launcher or its controller library is missing or damaged. Install a fresh copy of the launcher.";
    if (library) *library = lib;
    return nil;
}

static NSString *CheckLaunch(NSString *input, NSString **app, NSString **library) {
    return CheckLauncher(NSBundle.mainBundle.bundlePath, library) ?: PGCheckGame(input, app);
}

NSString *PGCheckLaunch(NSString *input) {
    return CheckLaunch(input, NULL, NULL);
}

// The launcher exits once macOS has started the game. Only that child gets
// the embedded controller library, with no shell or arbitrary launch arguments.
static NSTask *GameTask(NSString *app, NSString *library) {
    NSTask *game = [NSTask new];
    game.executableURL = [NSURL fileURLWithPath:Executable(app)];
    game.currentDirectoryURL = [NSURL fileURLWithPath:app.stringByDeletingLastPathComponent isDirectory:YES];
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    for (NSString *key in env.allKeys)
        if ([key hasPrefix:@"DYLD_"]) [env removeObjectForKey:key];
    env[@"DYLD_INSERT_LIBRARIES"] = library;
    game.environment = env;
    return game;
}

NSString *PGLaunchGame(NSString *input) {
    NSString *lib = nil, *app = nil;
    NSString *error = CheckLaunch(input, &app, &lib);
    if (PGGameIsRunning()) return @"Quit Path of Exile 2 before starting the controller version.";
    if (error) return error;
    NSError *problem;
    if (![GameTask(app, lib) launchAndReturnError:&problem])
        return [@"Couldn’t start Path of Exile 2. " stringByAppendingString:problem.localizedDescription];
    return nil;
}
