#import <AppKit/AppKit.h>
#import <GameController/GameController.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Build.h"
#import "Game.h"

static NSString *const Title = @"PoE 2 Gamepad";
static NSString *const Running = @"Path of Exile 2 is already running. Quit the game to launch it here.";
static NSString *const Location = @"GamePath";
static NSString *const Direct = @"DirectLaunch";

static NSString *SavedPath(NSUserDefaults *prefs) {
    NSString *path = [[prefs stringForKey:Location] stringByTrimmingCharactersInSet:
                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return path.length ? path : nil;
}

static BOOL DirectEnabled(NSUserDefaults *prefs) {
    return ![prefs objectForKey:Direct] || [prefs boolForKey:Direct];
}

static BOOL PGShouldAutoLaunch(NSUserDefaults *prefs, BOOL option, BOOL running) {
    return !option && !running && SavedPath(prefs) && DirectEnabled(prefs);
}

static NSMenu *AddMenu(NSMenu *bar, NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [bar addItemWithTitle:title action:NULL keyEquivalent:@""].submenu = menu;
    return menu;
}

static NSMenu *MainMenu(id target) {
    NSMenu *bar = [NSMenu new], *app = AddMenu(bar, Title);
    [app addItemWithTitle:@"About PoE 2 Gamepad" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide PoE 2 Gamepad" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Quit PoE 2 Gamepad" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenu *file = AddMenu(bar, @"File");
    [file addItemWithTitle:@"Choose Game…" action:@selector(chooseGame:) keyEquivalent:@"o"].target = target;
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    NSMenu *edit = AddMenu(bar, @"Edit");
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    return bar;
}

static NSStackView *Stack(NSArray *views, BOOL vertical, CGFloat spacing) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = vertical ? NSUserInterfaceLayoutOrientationVertical : NSUserInterfaceLayoutOrientationHorizontal;
    stack.alignment = vertical ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
    stack.spacing = spacing;
    return stack;
}

static NSTextField *Detail(NSString *text) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:12];
    label.textColor = NSColor.secondaryLabelColor;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [label setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    return label;
}

static NSStackView *StatusRow(NSImageView *icon, NSTextField *text) {
    [icon.widthAnchor constraintEqualToConstant:18].active = YES;
    [icon.heightAnchor constraintEqualToConstant:18].active = YES;
    NSStackView *row = Stack(@[icon, text], NO, 7);
    row.alignment = NSLayoutAttributeTop;
    return row;
}

@interface PGLauncherApp : NSObject <NSApplicationDelegate, NSTextFieldDelegate>
@property NSUserDefaults *defaults;
@property NSWindow *window;
@property NSTextField *pathField, *gameStatusLabel, *controllerStatusLabel;
@property NSImageView *gameIcon, *controllerIcon;
@property NSButton *chooseButton, *useDefaultButton, *playButton, *directLaunchCheckbox;
@property dispatch_queue_t work;
@property NSUInteger revision;
@property BOOL optionHeld, launching;
@end

@implementation PGLauncherApp

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if ((self = [super init])) {
        _defaults = defaults;
        _work = dispatch_queue_create("io.github.zees-dev.PoE2Gamepad.check", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)applicationWillFinishLaunching:(NSNotification *)note {
    _optionHeld = (NSEvent.modifierFlags & NSEventModifierFlagOption) != 0;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSApp.mainMenu = MainMenu(self);
    BOOL option = _optionHeld || (NSEvent.modifierFlags & NSEventModifierFlagOption);
    if (PGShouldAutoLaunch(_defaults, option, PGGameIsRunning())) {
        [self launch:SavedPath(_defaults)];
    } else {
        [self showSettings];
        [self refreshStatus];
    }
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }

- (void)showSettings {
    BOOL first = !_window;
    NSWindow *window = [self loadWindow];
    if (first) [window center];
    [window makeKeyAndOrderFront:nil];
}

- (NSWindow *)loadWindow {
    if (_window) return _window;
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 544, 300) styleMask:style
                                           backing:NSBackingStoreBuffered defer:NO];
    _window.title = Title;
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.releasedWhenClosed = NO;

    NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [icon.widthAnchor constraintEqualToConstant:56].active = YES;
    [icon.heightAnchor constraintEqualToConstant:56].active = YES;
    NSTextField *name = [NSTextField labelWithString:Title];
    name.font = [NSFont systemFontOfSize:20 weight:NSFontWeightSemibold];
    NSView *header = Stack(@[icon, Stack(@[name, Detail(@"Controller support for the standalone Mac client")], YES, 2)], NO, 10);

    NSTextField *label = [NSTextField labelWithString:@"Game location"];
    label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    _useDefaultButton = [NSButton buttonWithTitle:@"Use Default" target:self action:@selector(useDefaultClicked:)];
    _useDefaultButton.controlSize = NSControlSizeSmall;
    NSStackView *location = Stack(@[label, [NSView new], _useDefaultButton], NO, 6);
    _pathField = [NSTextField textFieldWithString:@""];
    _pathField.accessibilityLabel = label.stringValue;
    _pathField.bezelStyle = NSTextFieldRoundedBezel;
    _pathField.font = [NSFont systemFontOfSize:12];
    _pathField.usesSingleLineMode = YES;
    _pathField.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _pathField.placeholderString = PGDefaultGamePath().stringByAbbreviatingWithTildeInPath;
    _pathField.stringValue = (SavedPath(_defaults) ?: PGDefaultGamePath()).stringByAbbreviatingWithTildeInPath;
    _pathField.delegate = self;
    [_pathField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    _chooseButton = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(chooseGame:)];
    NSStackView *pathRow = Stack(@[_pathField, _chooseButton], NO, 8);

    _gameIcon = [NSImageView new];
    _controllerIcon = [NSImageView new];
    _gameStatusLabel = Detail(@"Checking the game…");
    _gameStatusLabel.textColor = NSColor.labelColor;
    _controllerStatusLabel = Detail(@"");
    NSStackView *game = StatusRow(_gameIcon, _gameStatusLabel);
    NSStackView *pad = StatusRow(_controllerIcon, _controllerStatusLabel);
    NSStackView *status = Stack(@[game, pad], YES, 6);
    status.translatesAutoresizingMaskIntoConstraints = NO;
    NSBox *box = [NSBox new];
    box.titlePosition = NSNoTitle;
    box.contentViewMargins = NSMakeSize(12, 10);
    NSView *inner = box.contentView;
    [inner addSubview:status];
    [NSLayoutConstraint activateConstraints:@[
        [status.topAnchor constraintEqualToAnchor:inner.topAnchor],
        [status.leadingAnchor constraintEqualToAnchor:inner.leadingAnchor],
        [status.trailingAnchor constraintEqualToAnchor:inner.trailingAnchor],
        [status.bottomAnchor constraintEqualToAnchor:inner.bottomAnchor],
        [game.widthAnchor constraintEqualToAnchor:status.widthAnchor],
        [pad.widthAnchor constraintEqualToAnchor:status.widthAnchor],
    ]];

    _directLaunchCheckbox = [NSButton checkboxWithTitle:@"Open the game directly next time" target:self action:@selector(directChanged:)];
    _directLaunchCheckbox.state = DirectEnabled(_defaults) ? NSControlStateValueOn : NSControlStateValueOff;
    NSTextField *help = Detail(@"Hold Option when opening this app to change settings.");
    help.font = [NSFont systemFontOfSize:11];
    NSStackView *prefs = Stack(@[_directLaunchCheckbox, help], YES, 3);
    _playButton = [NSButton buttonWithTitle:@"Play" target:self action:@selector(playClicked:)];
    _playButton.controlSize = NSControlSizeLarge;
    _playButton.image = [NSImage imageWithSystemSymbolName:@"play.fill" accessibilityDescription:nil];
    _playButton.imagePosition = NSImageLeading;
    _playButton.keyEquivalent = @"\r";
    _playButton.enabled = NO;
    [_playButton.widthAnchor constraintEqualToConstant:104].active = YES;
    NSView *footer = Stack(@[prefs, [NSView new], _playButton], NO, 8);

    NSBox *rule = [NSBox new];
    rule.boxType = NSBoxSeparator;
    NSStackView *root = Stack(@[header, rule, location, pathRow, box, footer], YES, 16);
    [root setCustomSpacing:6 afterView:location];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = _window.contentView;
    [content addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.widthAnchor constraintEqualToConstant:496],
        [root.topAnchor constraintEqualToAnchor:content.topAnchor constant:8],
        [root.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:24],
        [root.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-24],
        [root.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-22],
    ]];
    for (NSView *view in @[rule, location, pathRow, box, footer])
        [view.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;
    _window.initialFirstResponder = _playButton;
    for (NSString *event in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(controllersChanged:) name:event object:nil];
    for (NSString *event in @[NSWorkspaceDidLaunchApplicationNotification, NSWorkspaceDidTerminateApplicationNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(appsChanged:) name:event object:nil];
    [self controllersChanged:nil];
    [_window layoutIfNeeded];
    return _window;
}

- (void)controllersChanged:(NSNotification *)note {
    [self showControllers:GCController.controllers];
}

- (void)showControllers:(NSArray<GCController *> *)controllers {
    BOOL connected = NO;
    for (GCController *pad in controllers) {
        if (pad.extendedGamepad) {
            connected = YES;
            break;
        }
    }
    _controllerIcon.image = [NSImage imageWithSystemSymbolName:connected ? @"gamecontroller.fill" : @"gamecontroller"
                                      accessibilityDescription:nil];
    _controllerIcon.contentTintColor = connected ? NSColor.systemGreenColor : NSColor.secondaryLabelColor;
    _controllerStatusLabel.stringValue = connected ? @"Controller connected" : @"No controller connected";
}

- (void)appsChanged:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if ([app.bundleIdentifier isEqual:@"com.GGG.PathOfExile2"]) [self refreshStatus];
}

- (void)status:(NSString *)text icon:(NSString *)name color:(NSColor *)color {
    _gameStatusLabel.stringValue = text;
    _gameIcon.image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    _gameIcon.contentTintColor = color;
    [_window layoutIfNeeded];
}

- (void)updateLocation:(NSString *)path {
    NSString *game = PGGamePath(path);
    _pathField.toolTip = game;
    _useDefaultButton.enabled = ![game isEqual:PGDefaultGamePath()];
}

- (void)checkAfter:(NSTimeInterval)delay {
    if (_launching || !_window) return;
    NSUInteger revision = ++_revision;
    NSString *path = [_pathField.stringValue copy];
    [self updateLocation:path];
    _playButton.enabled = NO;
    [self status:@"Checking the game…" icon:@"ellipsis.circle" color:NSColor.secondaryLabelColor];
    // Discard stale edits before reading the game, and again after validation.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (revision != self.revision) return;
        dispatch_async(self.work, ^{
            NSString *error = PGCheckLaunch(path);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (revision != self.revision) return;
                if (error) [self status:error icon:@"xmark.circle.fill" color:NSColor.systemRedColor];
                else if (PGGameIsRunning()) [self status:Running icon:@"info.circle.fill" color:NSColor.systemBlueColor];
                else {
                    [self status:@"Ready to play · Build " POE_BUILD icon:@"checkmark.circle.fill" color:NSColor.systemGreenColor];
                    self.playButton.enabled = YES;
                }
            });
        });
    });
}

- (void)refreshStatus { [self checkAfter:0]; }

- (void)controlTextDidChange:(NSNotification *)note { [self checkAfter:0.20]; }

- (void)chooseGame:(id)sender {
    if (_launching || !_window || _window.attachedSheet) return;
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = YES;
    panel.allowedContentTypes = @[UTTypeApplicationBundle, UTTypeFolder];
    panel.message = @"Select Path of Exile 2.app or its installation folder.";
    NSString *dir = PGGamePath(_pathField.stringValue).stringByDeletingLastPathComponent;
    if (dir.absolutePath) panel.directoryURL = [NSURL fileURLWithPath:dir isDirectory:YES];
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) [self setLocation:panel.URL.path];
    }];
}

- (void)setLocation:(NSString *)path {
    [_window makeFirstResponder:nil];
    _pathField.stringValue = path.stringByAbbreviatingWithTildeInPath;
    [self refreshStatus];
}

- (void)useDefaultClicked:(id)sender { [self setLocation:PGDefaultGamePath()]; }
- (void)directChanged:(NSButton *)sender { [_defaults setBool:sender.state == NSControlStateValueOn forKey:Direct]; }
- (void)finishLaunch { [NSApp terminate:nil]; }

- (void)launch:(NSString *)path {
    if (_launching) return;
    _launching = YES;
    _revision++;
    _playButton.enabled = NO;
    _pathField.enabled = _directLaunchCheckbox.enabled = _useDefaultButton.enabled = _chooseButton.enabled = NO;
    [self status:@"Starting Path of Exile 2…" icon:@"ellipsis.circle" color:NSColor.secondaryLabelColor];
    dispatch_async(_work, ^{
        NSString *error = PGLaunchGame(path);
        BOOL canRetry = error && !PGCheckLaunch(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!error) {
                [self.defaults setObject:PGGamePath(path) forKey:Location];
                [self finishLaunch];
                return;
            }
            self.launching = NO;
            [self showSettings];
            self.pathField.enabled = self.directLaunchCheckbox.enabled = self.chooseButton.enabled = YES;
            [self updateLocation:path];
            self.playButton.enabled = canRetry && !PGGameIsRunning();
            [self status:error icon:@"exclamationmark.triangle.fill" color:NSColor.systemOrangeColor];
        });
    });
}

- (void)playClicked:(id)sender {
    if (_playButton.enabled) [self launch:[_pathField.stringValue copy]];
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) PGLauncherApp *delegate =
            [[PGLauncherApp alloc] initWithDefaults:NSUserDefaults.standardUserDefaults];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
