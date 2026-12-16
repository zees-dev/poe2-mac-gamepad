#import "Game.h"
#import "Build.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#import <AppKit/NSRunningApplication.h>

static NSString *const Name = @"Path of Exile 2";
static NSString *const GGG = @"identifier \"com.GGG.PathOfExile2\" and anchor apple generic and "
                             @"certificate leaf[subject.OU] = \"TJ6HQ3CPF2\"";
static NSString *const Library = @"Contents/Frameworks/PoE2Gamepad.dylib";

NSString *PGDefaultGamePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/Path of Exile 2/Path of Exile 2.app"];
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
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.GGG.PathOfExile2"].count > 0;
}

static NSString *Executable(NSString *app) {
    return [app stringByAppendingPathComponent:@"Contents/MacOS/Path of Exile 2"];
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

static NSString *SHA256(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    if (!data || data.length > UINT32_MAX) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

// Resolves the selected app and returns an error, or nil with *resolved set
// to the symlink-free bundle whose fixed executable passed every check.
static NSString *CheckGame(NSString *input, NSString **resolved) {
    NSString *path = PGGamePath(input);
    if (!path.absolutePath) return @"Enter the full path to Path of Exile 2.app or the folder that contains it.";
    NSString *app = Real(path);
    BOOL dir = NO;
    if (!app || ![NSFileManager.defaultManager fileExistsAtPath:app isDirectory:&dir] || !dir)
        return @"No game found here. Choose Path of Exile 2.app or its installation folder.";
    NSString *exe = Executable(app);
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
    if (![Real(exe) isEqualToString:exe] || ![info[@"CFBundleExecutable"] isEqual:Name] ||
        ![info[@"CFBundleIdentifier"] isEqual:@"com.GGG.PathOfExile2"] || !Signed(app, 0, GGG))
        return @"Couldn’t verify the signed game. Choose an unmodified standalone installation.";
    NSString *build = info[@"CFBundleVersion"];
    if (![build isEqual:@POE_BUILD]) {
        if ([app isEqual:@"/Applications/Path of Exile 2.app"])
            return @"This copy may be the bootstrapper. Click Use Default to check the game in Application Support.";
        return [NSString stringWithFormat:@"Unsupported game build %@. This launcher requires build %s. "
                "Use the regular game app until a compatible launcher is available.", build, POE_BUILD];
    }
    if (![SHA256(exe) isEqual:@POE_SHA256])
        return @"This executable differs from the verified build " POE_BUILD ". Use the regular game app for now.";
    if (resolved) *resolved = app;
    return nil;
}

// Returns an error, or nil with *library set to the verified bundled library.
static NSString *CheckLauncher(NSString *bundle, NSString **library) {
    NSString *real = Real(bundle), *lib = [real stringByAppendingPathComponent:Library];
    if ([lib containsString:@":"]) return @"Move the launcher to a folder without a colon in its path.";
    if (!real || ![Real(lib) isEqualToString:lib] || !Signed(real, kSecCSCheckNestedCode, nil) || !Signed(lib, 0, nil))
        return @"The launcher or its controller library is missing or damaged. Extract a fresh copy of the launcher.";
    if (library) *library = lib;
    return nil;
}

static NSString *CheckLaunch(NSString *input, NSString **app, NSString **library) {
    return CheckLauncher(NSBundle.mainBundle.bundlePath, library) ?: CheckGame(input, app);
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
