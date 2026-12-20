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

@interface FakeController : GCController
@property (nonatomic, strong) GCExtendedGamepad *fakeGamepad;
@property (nonatomic, copy) NSString *fakeVendor;
@property (nonatomic, copy) NSString *fakeCategory;
@end
@implementation FakeController
- (GCExtendedGamepad *)extendedGamepad { return _fakeGamepad; }
- (NSString *)vendorName { return _fakeVendor; }
- (NSString *)productCategory { return _fakeCategory; }
@end

static FakeController *MakeFakePad(GCExtendedGamepad *profile, NSString *vendor, NSString *category) {
    FakeController *c = [FakeController new];
    c.fakeGamepad = profile;
    c.fakeVendor = vendor;
    c.fakeCategory = category;
    return c;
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
        assert([app.gameStatusLabel.stringValue isEqual:@"Ready to play"]);
        NSView *content = window.contentView;
        NSRect status = [app.gameStatusLabel convertRect:app.gameStatusLabel.bounds toView:content];
        NSRect path = [app.pathField convertRect:app.pathField.bounds toView:content];
        assert(NSMaxX(status) < NSMinX(path));
        [app showControllers:@[]];
        [window layoutIfNeeded];
        NSView *card = app.controllerTray.superview;
        assert(!card.hasAmbiguousLayout);
        NSRect readyFrame = card.frame;
        NSView *well = app.pathField.superview;
        assert(!well.mouseDownCanMoveWindow && [window makeFirstResponder:app.pathField]);
        assert(app.pathField.currentEditor);
        NSRect mask = [app.pathField convertRect:app.pathField.focusRingMaskBounds toView:well];
        assert(NSEqualRects(mask, well.bounds));
        [window makeFirstResponder:app.playButton];
        assert(app.controllerTray.kinds.count == 0 && app.controllerTray.iconViews.count == 1);
        assert(app.controllerTray.iconViews[0].kind == PGPadIconNone);
        assert(app.controllerTray.iconViews[0].isAccessibilityElement);
        assert([app.controllerTray.iconViews[0].accessibilityRole isEqual:NSAccessibilityImageRole]);
        assert([app.controllerTray.accessibilityLabel isEqual:@"No controller connected"] && app.playButton.enabled);

        FakeController *ds4 = MakeFakePad([GCDualShockGamepad new], @"DUALSHOCK 4 Wireless Controller", @"DualShock 4");
        FakeController *xbox = MakeFakePad([GCXboxGamepad new], @"Xbox Wireless Controller", @"Xbox One");
        FakeController *ds5 = MakeFakePad([GCDualSenseGamepad new], @"DualSense Wireless Controller", @"DualSense");
        FakeController *sw = MakeFakePad(GCController.controllerWithExtendedGamepad.extendedGamepad, @"Pro Controller", @"Nintendo Switch Pro Controller");
        FakeController *gen = MakeFakePad(GCController.controllerWithExtendedGamepad.extendedGamepad, @"Generic Pad", @"Gamepad");

        // Real-time connect / disconnect notifications preserve arrival order and distinguish families.
        [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidConnectNotification object:ds4];
        assert(app.controllerTray.kinds.count == 1 && app.controllerTray.iconViews[0].kind == PGPadIconDualShock4);
        [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidConnectNotification object:xbox];
        [window layoutIfNeeded];
        assert(app.controllerTray.kinds.count == 2);
        assert(app.controllerTray.iconViews[0].kind == PGPadIconDualShock4);
        assert(app.controllerTray.iconViews[1].kind == PGPadIconXbox);
        assert(!NSIntersectsRect(app.controllerTray.iconViews[0].frame, app.controllerTray.iconViews[1].frame));
        assert(NSContainsRect(app.controllerTray.bounds, app.controllerTray.iconViews[0].frame));
        assert(NSContainsRect(app.controllerTray.bounds, app.controllerTray.iconViews[1].frame));
        assert(!card.hasAmbiguousLayout && app.playButton.enabled);

        [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidDisconnectNotification object:ds4];
        assert(app.controllerTray.kinds.count == 1 && app.controllerTray.iconViews[0].kind == PGPadIconXbox);
        [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidDisconnectNotification object:xbox];
        assert(app.controllerTray.kinds.count == 0 && app.controllerTray.iconViews[0].kind == PGPadIconNone);

        // Five controllers wrap onto a second row cleanly without clipping.
        [app showControllers:@[ds5, ds4, xbox, sw, gen]];
        [window layoutIfNeeded];
        assert(app.controllerTray.kinds.count == 5 && !card.hasAmbiguousLayout);
        assert(app.controllerTray.iconViews[0].kind == PGPadIconDualSense);
        assert(app.controllerTray.iconViews[1].kind == PGPadIconDualShock4);
        assert(app.controllerTray.iconViews[2].kind == PGPadIconXbox);
        assert(app.controllerTray.iconViews[3].kind == PGPadIconSwitchPro);
        assert(app.controllerTray.iconViews[4].kind == PGPadIconGeneric);
        assert(NSMinY(app.controllerTray.iconViews[4].frame) > NSMaxY(app.controllerTray.iconViews[0].frame));

        [app showControllers:@[GCController.controllerWithExtendedGamepad]];
        assert(app.controllerTray.kinds.count == 1 && app.playButton.enabled);
        [app showControllers:@[GCController.controllerWithMicroGamepad]];
        assert(app.controllerTray.kinds.count == 0 && app.controllerTray.iconViews[0].kind == PGPadIconNone && app.playButton.enabled);
        running = YES;
        [app refreshStatus];
        WaitUntil(^BOOL{ return [app.gameStatusLabel.stringValue containsString:@"running"]; });
        assert(!app.playButton.enabled);
        running = NO;
        checkError = @"Enter the full path to Path of Exile 2.app or the folder that contains it.";
        [app refreshStatus];
        WaitUntil(^BOOL{ return [app.gameStatusLabel.stringValue isEqual:checkError]; });
        assert(!app.playButton.enabled);
        status = [app.gameStatusLabel convertRect:app.gameStatusLabel.bounds toView:content];
        NSRect controller = [app.controllerTray convertRect:app.controllerTray.bounds toView:content];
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
