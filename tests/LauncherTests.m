// Exercise the real window offscreen. No process launch or user defaults from the app.
#define main PGLauncherMain
#import "../launcher/Main.m"
#undef main
#include <assert.h>

static BOOL running;
static unsigned launches;
static NSString *launchError;
static NSString *checkError;
static dispatch_block_t nextEdit;
static NSString *custom = @"/Volumes/External Disk/Path of Exile 2.app";

NSString *PGDefaultGamePath(void) { return @"/Games/Path of Exile 2.app"; }
NSString *PGGamePath(NSString *path) { return path.length ? path : PGDefaultGamePath(); }
BOOL PGGameIsRunning(void) { return running; }
NSString *PGCheckLaunch(NSString *path) {
    if (checkError) return checkError;
    if ([path isEqual:@"slow"]) {
        dispatch_async(dispatch_get_main_queue(), nextEdit);
        return @"stale check";
    }
    return [path isEqual:custom] || [path isEqual:PGDefaultGamePath()] ? nil : @"Choose the game.";
}
NSString *PGLaunchGame(NSString *path) {
    launches++;
    return PGCheckLaunch(path) ?: launchError;
}

@interface TestLauncher : PGLauncherApp
@property BOOL didLaunch;
@end

@implementation TestLauncher
- (void)showSettings { [self loadWindow]; }
- (void)finishLaunch { self.didLaunch = YES; }
- (void)status:(NSString *)text icon:(NSString *)name color:(NSColor *)color {
    assert(![text isEqual:@"stale check"]);
    [super status:text icon:name color:color];
}
@end

static void WaitUntil(BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert(condition());
}

int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSString *suite = [@"test.PoE2Gamepad." stringByAppendingString:NSUUID.UUID.UUIDString];
        NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:suite];
        TestLauncher *app = [[TestLauncher alloc] initWithDefaults:prefs];
        assert(!PGShouldAutoLaunch(prefs, NO, NO));
        NSWindow *window = [app loadWindow];
        assert(!window.visible && [app.pathField.stringValue isEqual:PGDefaultGamePath()]);
        assert(app.directLaunchCheckbox.state == NSControlStateValueOn);
        [app refreshStatus];
        WaitUntil(^BOOL{ return app.playButton.enabled; });
        assert(!app.buildLabel.hidden && [app.buildLabel.stringValue containsString:@POE_BUILD]);
        NSView *content = window.contentView;
        NSRect status = [app.gameStatusLabel convertRect:app.gameStatusLabel.bounds toView:content];
        NSRect path = [app.pathField convertRect:app.pathField.bounds toView:content];
        assert(NSMaxX(status) < NSMinX(path));
        [app showControllers:@[]];
        [window layoutIfNeeded];
        NSView *card = app.controllerStatusLabel.superview;
        assert(!card.hasAmbiguousLayout);
        NSRect readyFrame = card.frame;
        NSView *well = app.pathField.superview;
        assert(!well.mouseDownCanMoveWindow && [window makeFirstResponder:app.pathField]);
        assert(app.pathField.currentEditor);
        NSRect mask = [app.pathField convertRect:app.pathField.focusRingMaskBounds toView:well];
        assert(NSEqualRects(mask, well.bounds));
        [window makeFirstResponder:app.playButton];
        assert([app.controllerStatusLabel.stringValue isEqual:@"No controller connected"] && app.playButton.enabled);
        [app showControllers:@[GCController.controllerWithExtendedGamepad]];
        assert([app.controllerStatusLabel.stringValue isEqual:@"Controller connected"] && app.playButton.enabled);
        [app showControllers:@[GCController.controllerWithMicroGamepad]];
        assert([app.controllerStatusLabel.stringValue isEqual:@"No controller connected"] && app.playButton.enabled);
        running = YES;
        [app refreshStatus];
        WaitUntil(^BOOL{ return [app.gameStatusLabel.stringValue containsString:@"running"]; });
        assert(!app.playButton.enabled);
        running = NO;
        checkError = @"Enter the full path to Path of Exile 2.app or the folder that contains it.";
        [app refreshStatus];
        WaitUntil(^BOOL{ return [app.gameStatusLabel.stringValue isEqual:checkError]; });
        assert(!app.playButton.enabled && app.buildLabel.hidden);
        status = [app.gameStatusLabel convertRect:app.gameStatusLabel.bounds toView:content];
        NSRect controller = [app.controllerStatusLabel convertRect:app.controllerStatusLabel.bounds toView:content];
        assert(NSContainsRect(content.bounds, status) && !NSIntersectsRect(status, controller));
        NSRect bounds = NSMakeRect(0, 0, NSWidth(status), CGFLOAT_MAX);
        assert(NSHeight(status) >= [app.gameStatusLabel.cell cellSizeForBounds:bounds].height);
        checkError = nil;
        app.pathField.stringValue = @"/bad";
        [app refreshStatus];
        WaitUntil(^BOOL{ return [app.gameStatusLabel.stringValue isEqual:@"Choose the game."]; });
        [app showControllers:@[GCController.controllerWithExtendedGamepad]];
        assert(!app.playButton.enabled && app.useDefaultButton.enabled);
        [app useDefaultClicked:nil];
        WaitUntil(^BOOL{ return app.playButton.enabled; });
        assert(!app.useDefaultButton.enabled);
        [app showControllers:@[]];
        [window layoutIfNeeded];
        assert(!card.hasAmbiguousLayout && NSEqualRects(readyFrame, card.frame));
        nextEdit = ^{ [app setLocation:custom]; };
        [app setLocation:@"slow"];
        WaitUntil(^BOOL{ return app.playButton.enabled; });
        nextEdit = nil;
        launchError = @"Could not start game.";
        [app playClicked:nil];
        [app playClicked:nil];
        WaitUntil(^BOOL{ return [app.gameStatusLabel.stringValue isEqual:launchError]; });
        assert(launches == 1 && !PGShouldAutoLaunch(prefs, NO, NO) && app.pathField.enabled);
        launchError = nil;
        [app refreshStatus];
        WaitUntil(^BOOL{ return app.playButton.enabled; });
        [app playClicked:nil];
        WaitUntil(^BOOL{ return app.didLaunch; });
        assert(launches == 2 && [SavedPath(prefs) isEqual:custom]);
        assert(PGShouldAutoLaunch(prefs, NO, NO));
        assert(!PGShouldAutoLaunch(prefs, YES, NO));
        assert(!PGShouldAutoLaunch(prefs, NO, YES));
        [prefs setObject:@"/moved" forKey:Location];
        TestLauncher *reopened = [[TestLauncher alloc] initWithDefaults:prefs];
        [reopened launch:SavedPath(prefs)];
        WaitUntil(^BOOL{ return [reopened.gameStatusLabel.stringValue isEqual:@"Choose the game."]; });
        assert(!reopened.playButton.enabled && reopened.pathField.enabled && reopened.useDefaultButton.enabled);
        [reopened.directLaunchCheckbox performClick:nil];
        assert(!PGShouldAutoLaunch(prefs, NO, NO));
        [reopened.directLaunchCheckbox performClick:nil];
        assert(PGShouldAutoLaunch(prefs, NO, NO));
        checkError = @"Missing controller library.";
        [reopened launch:custom];
        WaitUntil(^BOOL{ return [reopened.gameStatusLabel.stringValue isEqual:checkError]; });
        assert(!reopened.playButton.enabled);
        assert(!window.visible);
        [prefs removePersistentDomainForName:suite];
        puts("PASS: setup, optional controller, running game, errors, stale checks, one launch, saved path and Option override");
        return 0;
    }
}
