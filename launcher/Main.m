#import <AppKit/AppKit.h>
#import <GameController/GameController.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Patch.h"
#import "Game.h"

static NSString *const Title = @"PoE 2 Gamepad";
static NSString *const Running = @"Path of Exile 2 is already running. Quit the game to launch it here.";
static NSString *const Location = @"GamePath";
static NSString *const Direct = @"DirectLaunch";

static const CGFloat WindowWidth = 640;
static const CGFloat WindowMinHeight = 368;
static const CGFloat SidebarWidth = 221;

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

static NSColor *RGB(uint32_t hex, CGFloat alpha) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 0xFF) / 255.0
                               green:((hex >> 8) & 0xFF) / 255.0
                                blue:(hex & 0xFF) / 255.0
                               alpha:alpha];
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

static void DrawRadialGlow(NSPoint center, CGFloat rx, CGFloat ry, uint32_t hex, CGFloat alpha) {
    NSGraphicsContext *ctx = NSGraphicsContext.currentContext;
    [ctx saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:center.x yBy:center.y];
    [t scaleXBy:rx yBy:ry];
    [t concat];
    NSGradient *glow = [[NSGradient alloc] initWithColorsAndLocations:
                        RGB(hex, alpha), 0.0,
                        RGB(hex, alpha * 0.42), 0.45,
                        RGB(hex, 0.0), 1.0, nil];
    [glow drawFromCenter:NSZeroPoint radius:0 toCenter:NSZeroPoint radius:1 options:0];
    [ctx restoreGraphicsState];
}

static void DrawStar(NSPoint c, CGFloat r, uint32_t hex, CGFloat alpha) {
    CGFloat i = r * 0.22;
    NSPoint corners[] = {{0,-r}, {i,-i}, {r,0}, {i,i}, {0,r}, {-i,i}, {-r,0}, {-i,-i}};
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int j = 0; j < 8; j++) corners[j] = NSMakePoint(c.x + corners[j].x, c.y + corners[j].y);
    [star appendBezierPathWithPoints:corners count:8];
    [star closePath];
    [RGB(hex, alpha) setFill];
    [star fill];
}

@interface PGSidebarView : NSView
@end
@implementation PGSidebarView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    [NSGraphicsContext.currentContext saveGraphicsState];
    [NSBezierPath clipRect:b];
    NSGradient *bg = [[NSGradient alloc] initWithColorsAndLocations:
                      RGB(0x141932, 1), 0.0,
                      RGB(0x161124, 1), 0.52,
                      RGB(0x1D0E18, 1), 1.0, nil];
    [bg drawFromPoint:NSMakePoint(0, 0) toPoint:NSMakePoint(NSWidth(b), NSHeight(b)) options:0];

    DrawRadialGlow(NSMakePoint(110, 100), 132, 132, 0x3B6EE0, 0.28);
    DrawRadialGlow(NSMakePoint(119, 163), 124, 124, 0xC92235, 0.22);

    NSPoint ring = NSMakePoint(110, 105);
    NSBezierPath *axis = [NSBezierPath bezierPath];
    [axis moveToPoint:NSMakePoint(ring.x, 13)];
    [axis lineToPoint:NSMakePoint(ring.x, 199)];
    axis.lineWidth = 0.6;
    [RGB(0xDFC48F, 0.18) setStroke];
    [axis stroke];

    NSBezierPath *innerRing = [NSBezierPath bezierPathWithOvalInRect:
                               NSMakeRect(ring.x - 72, ring.y - 72, 144, 144)];
    innerRing.lineWidth = 0.75;
    [RGB(0xDFC48F, 0.28) setStroke];
    [innerRing stroke];

    NSBezierPath *outerRing = [NSBezierPath bezierPathWithOvalInRect:
                               NSMakeRect(ring.x - 87, ring.y - 87, 174, 174)];
    outerRing.lineWidth = 0.65;
    CGFloat dash[] = {2.5, 4.5};
    [outerRing setLineDash:dash count:2 phase:0];
    [RGB(0x96BEFF, 0.22) setStroke];
    [outerRing stroke];

    DrawStar(NSMakePoint(110, 33), 4.5, 0xFAF0D4, 0.80);
    DrawStar(NSMakePoint(37, 84), 3.5, 0x9CC4FF, 0.68);
    DrawStar(NSMakePoint(183, 126), 4.0, 0xFFB4AC, 0.68);

    DrawRadialGlow(NSMakePoint(110, 105), 58, 58, 0x030208, 0.42);
    [NSGraphicsContext.currentContext restoreGraphicsState];
}
@end

@interface PGSeamView : NSView
@end
@implementation PGSeamView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    NSGradient *seam = [[NSGradient alloc] initWithColorsAndLocations:
                        RGB(0xDFC48F, 0.08), 0.0,
                        RGB(0xDFC48F, 0.38), 0.25,
                        RGB(0xDFC48F, 0.38), 0.75,
                        RGB(0xDFC48F, 0.08), 1.0, nil];
    [seam drawInRect:b angle:90];
}
@end

@interface PGWorkspaceView : NSView
@property (weak) NSButton *playButton;
@end
@implementation PGWorkspaceView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    [NSGraphicsContext.currentContext saveGraphicsState];
    [NSBezierPath clipRect:b];
    NSGradient *bg = [[NSGradient alloc] initWithStartingColor:RGB(0x181820, 1) endingColor:RGB(0x111118, 1)];
    [bg drawFromPoint:NSMakePoint(0, 0) toPoint:NSMakePoint(0, NSHeight(b)) options:0];
    DrawRadialGlow(NSMakePoint(NSWidth(b) - 99, NSHeight(b) - 60), 165, 105, 0x2E63D9, 0.16);
    if (_playButton.enabled) {
        NSRect pf = [self convertRect:_playButton.bounds fromView:_playButton];
        DrawRadialGlow(NSMakePoint(NSMidX(pf), NSMidY(pf) + 2), NSWidth(pf) * 0.56, NSHeight(pf) * 1.15, 0x3B79F5, 0.30);
    }
    [NSGraphicsContext.currentContext restoreGraphicsState];
}
@end

@interface PGCardView : NSView
@property NSColor *fillColor, *borderColor;
@property CGFloat cornerRadius, topHighlightAlpha;
@property BOOL drawsShadow;
@property (weak) NSControl *focusTarget;
@end
@implementation PGCardView
- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return !_focusTarget && [super mouseDownCanMoveWindow]; }
- (void)mouseDown:(NSEvent *)event {
    if (_focusTarget && _focusTarget.enabled) [self.window makeFirstResponder:_focusTarget];
    else [super mouseDown:event];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:_cornerRadius yRadius:_cornerRadius];

    [NSGraphicsContext.currentContext saveGraphicsState];
    if (_drawsShadow) {
        NSShadow *shadow = [NSShadow new];
        shadow.shadowColor = RGB(0x030206, 0.42);
        shadow.shadowBlurRadius = 8;
        shadow.shadowOffset = NSMakeSize(0, -3);
        [shadow set];
    }
    [_fillColor setFill];
    [path fill];
    [NSGraphicsContext.currentContext restoreGraphicsState];

    if (_topHighlightAlpha > 0) {
        NSRect bar = NSMakeRect(NSMinX(r) + _cornerRadius, NSMinY(r) + 0.75,
                                NSWidth(r) - _cornerRadius * 2, 1.0);
        [NSGraphicsContext.currentContext saveGraphicsState];
        [NSBezierPath clipRect:bar];
        NSGradient *hl = [[NSGradient alloc] initWithColorsAndLocations:
                          RGB(0x9CC2FF, 0.0), 0.0,
                          RGB(0x9CC2FF, _topHighlightAlpha), 0.18,
                          RGB(0x9CC2FF, _topHighlightAlpha), 0.82,
                          RGB(0x9CC2FF, 0.0), 1.0, nil];
        [hl drawFromPoint:NSMakePoint(NSMinX(bar), NSMinY(bar))
                  toPoint:NSMakePoint(NSMaxX(bar), NSMinY(bar)) options:0];
        [NSGraphicsContext.currentContext restoreGraphicsState];
    }

    [_borderColor setStroke];
    path.lineWidth = 0.9;
    [path stroke];
}
@end

// The editable text is inset inside a larger rounded field.
@interface PGPathField : NSTextField
@end
@implementation PGPathField
- (NSRect)focusRingMaskBounds {
    NSView *well = self.superview;
    return well ? [self convertRect:well.bounds fromView:well] : self.bounds;
}
- (void)drawFocusRingMask {
    [[NSBezierPath bezierPathWithRoundedRect:self.focusRingMaskBounds xRadius:7 yRadius:7] fill];
}
@end

@interface PGHairlineView : NSView
@end
@implementation PGHairlineView
- (void)drawRect:(NSRect)dirtyRect {
    [RGB(0xFFFFFF, 0.09) setFill];
    NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver);
}
@end

@interface PGStatusBadge : NSView
@property NSColor *haloColor;
@end
@implementation PGStatusBadge
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (!_haloColor) return;
    NSRect b = self.bounds;
    NSPoint c = NSMakePoint(NSMidX(b), NSMidY(b));
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:
                     [_haloColor colorWithAlphaComponent:0.28], 0.0,
                     [_haloColor colorWithAlphaComponent:0.14], 0.62,
                     [_haloColor colorWithAlphaComponent:0.0], 1.0, nil];
    [g drawFromCenter:c radius:0 toCenter:c radius:NSWidth(b) * 0.5 options:0];
}
@end

typedef NS_ENUM(NSInteger, PGButtonStyle) {
    PGButtonStylePlay,
    PGButtonStyleSecondary,
    PGButtonStyleSubtle,
};

@interface PGButton : NSButton
@property PGButtonStyle style;
@property BOOL hovered;
@property NSTrackingArea *hoverArea;
@property (weak) NSView *glowHost;
@end
@implementation PGButton
- (BOOL)isFlipped { return YES; }
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsZero; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_hoverArea) return;
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect;
    _hoverArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_hoverArea];
}
- (void)mouseEntered:(NSEvent *)event { _hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { _hovered = NO; [self setNeedsDisplay:YES]; }
- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    [_glowHost setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    BOOL on = self.enabled;
    BOOL down = self.cell.isHighlighted && on;
    BOOL over = _hovered && on && !down;

    if (_style == PGButtonStylePlay) {
        NSRect r = NSInsetRect(b, 1.0, 1.0);
        CGFloat rad = 11;
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
        [NSGraphicsContext.currentContext saveGraphicsState];
        [path addClip];
        NSGradient *fill = on
            ? [[NSGradient alloc] initWithColorsAndLocations:
               RGB(down ? 0x3265CC : (over ? 0x4E88FA : 0x407CF2), 1), 0.0,
               RGB(down ? 0x1F439E : (over ? 0x2F5CC9 : 0x2650B8), 1), 0.52,
               RGB(down ? 0x152462 : (over ? 0x203587 : 0x1A2C74), 1), 1.0, nil]
            : [[NSGradient alloc] initWithStartingColor:RGB(0x232434, 1) endingColor:RGB(0x1B1C29, 1)];
        [fill drawFromPoint:NSMakePoint(NSMinX(r), NSMinY(r)) toPoint:NSMakePoint(NSMaxX(r), NSMaxY(r)) options:0];
        [NSGraphicsContext.currentContext restoreGraphicsState];

        if (on) {
            NSBezierPath *rim = [NSBezierPath bezierPath];
            [rim moveToPoint:NSMakePoint(NSMinX(r) + rad + 2, NSMinY(r) + 1.7)];
            [rim lineToPoint:NSMakePoint(NSMaxX(r) - rad - 2, NSMinY(r) + 1.7)];
            rim.lineWidth = 0.9;
            [RGB(0xC8E2FF, down ? 0.32 : 0.52) setStroke];
            [rim stroke];

            [NSGraphicsContext.currentContext saveGraphicsState];
            NSBezierPath *outer = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
            NSBezierPath *inner = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 1.2, 1.2) xRadius:rad - 1.2 yRadius:rad - 1.2];
            [outer appendBezierPath:inner];
            outer.windingRule = NSWindingRuleEvenOdd;
            [outer addClip];
            NSGradient *gold = [[NSGradient alloc] initWithColorsAndLocations:
                                RGB(0xF3E2BA, 0.95), 0.0,
                                RGB(0xC6A466, 0.95), 0.48,
                                RGB(0x7A5D2E, 0.95), 1.0, nil];
            [gold drawFromPoint:NSMakePoint(NSMinX(r), NSMinY(r)) toPoint:NSMakePoint(NSMaxX(r), NSMaxY(r)) options:0];
            [NSGraphicsContext.currentContext restoreGraphicsState];
        } else {
            [RGB(0x36364A, 1) setStroke];
            path.lineWidth = 1.0;
            [path stroke];
        }

        NSColor *fg = on ? NSColor.whiteColor : RGB(0x73748A, 1);
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:16.5 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: fg,
            NSKernAttributeName: @(0.15),
        };
        NSSize ts = [self.title sizeWithAttributes:attrs];
        CGFloat triW = 13, triH = 15, gap = 10;
        CGFloat totalW = triW + gap + ts.width;
        CGFloat sx = floor((NSWidth(b) - totalW) * 0.5);
        CGFloat cy = NSMidY(b);

        NSBezierPath *tri = [NSBezierPath bezierPath];
        [tri moveToPoint:NSMakePoint(sx, cy - triH * 0.5)];
        [tri lineToPoint:NSMakePoint(sx, cy + triH * 0.5)];
        [tri lineToPoint:NSMakePoint(sx + triW, cy)];
        [tri closePath];
        [fg setFill];
        [tri fill];

        [self.title drawAtPoint:NSMakePoint(sx + triW + gap, floor(cy - ts.height * 0.5) - 0.5) withAttributes:attrs];
        return;
    }

    BOOL secondary = (_style == PGButtonStyleSecondary);
    CGFloat rad = secondary ? 7.0 : 6.0;
    NSRect r = NSInsetRect(b, 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];

    [NSGraphicsContext.currentContext saveGraphicsState];
    [path addClip];
    if (on) {
        NSColor *top = secondary ? RGB(down ? 0x292837 : (over ? 0x3C3B4E : 0x343344), 1)
                                 : RGB(down ? 0x252433 : (over ? 0x353447 : 0x2D2C3D), 1);
        NSColor *bot = secondary ? RGB(down ? 0x1F1E2A : (over ? 0x2B2A39 : 0x242330), 1)
                                 : RGB(down ? 0x1D1C28 : (over ? 0x262535 : 0x22212E), 1);
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:top endingColor:bot];
        [g drawFromPoint:NSMakePoint(0, NSMinY(r)) toPoint:NSMakePoint(0, NSMaxY(r)) options:0];
    } else {
        [RGB(0x201F2A, 1) setFill];
        [path fill];
    }
    [NSGraphicsContext.currentContext restoreGraphicsState];

    if (on && secondary) {
        NSBezierPath *hl = [NSBezierPath bezierPath];
        [hl moveToPoint:NSMakePoint(NSMinX(r) + rad, NSMinY(r) + 0.9)];
        [hl lineToPoint:NSMakePoint(NSMaxX(r) - rad, NSMinY(r) + 0.9)];
        hl.lineWidth = 0.8;
        [RGB(0xFFFFFF, 0.16) setStroke];
        [hl stroke];
    }

    NSColor *stroke = on ? RGB(secondary ? 0x5F5B75 : 0x504D66, 1) : RGB(0x363547, 1);
    [stroke setStroke];
    path.lineWidth = 0.9;
    [path stroke];

    NSColor *textColor = on ? RGB(secondary ? 0xF5F1E9 : 0xECE7DF, 1) : RGB(0x6F6D82, 1);
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:secondary ? 12.75 : 11.25 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: textColor,
    };
    NSSize ts = [self.title sizeWithAttributes:attrs];
    [self.title drawAtPoint:NSMakePoint(floor((NSWidth(b) - ts.width) * 0.5),
                                        floor((NSHeight(b) - ts.height) * 0.5) - 0.5)
             withAttributes:attrs];
}
@end

@interface PGCheckbox : NSButton
@end
@implementation PGCheckbox
- (BOOL)isFlipped { return YES; }
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsZero; }
- (NSSize)intrinsicContentSize {
    NSDictionary *attrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:13.5 weight:NSFontWeightMedium] };
    NSSize ts = [self.title sizeWithAttributes:attrs];
    return NSMakeSize(ceil(20 + 10 + ts.width), 22);
}
- (void)drawRect:(NSRect)dirtyRect {
    BOOL checked = (self.state == NSControlStateValueOn);
    BOOL on = self.enabled;
    BOOL down = self.cell.isHighlighted && on;
    NSRect box = NSMakeRect(0.5, floor((NSHeight(self.bounds) - 20) * 0.5) + 0.5, 19.5, 19.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:5 yRadius:5];

    [NSGraphicsContext.currentContext saveGraphicsState];
    [path addClip];
    if (checked) {
        NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:
                         RGB(down ? 0x3162C4 : 0x407CF2, on ? 1 : 0.45), 0.0,
                         RGB(down ? 0x1E4099 : 0x2650B8, on ? 1 : 0.45), 0.52,
                         RGB(down ? 0x15245F : 0x1A2C74, on ? 1 : 0.45), 1.0, nil];
        [g drawFromPoint:NSMakePoint(NSMinX(box), NSMinY(box)) toPoint:NSMakePoint(NSMaxX(box), NSMaxY(box)) options:0];
    } else {
        [RGB(down ? 0x1B1A29 : 0x11111A, on ? 1 : 0.6) setFill];
        [path fill];
    }
    [NSGraphicsContext.currentContext restoreGraphicsState];

    [RGB(checked ? 0xC6DFFF : 0x4C4964, checked ? (on ? 0.65 : 0.3) : (on ? 1 : 0.5)) setStroke];
    path.lineWidth = 0.9;
    [path stroke];

    if (checked) {
        NSBezierPath *tick = [NSBezierPath bezierPath];
        [tick moveToPoint:NSMakePoint(NSMinX(box) + 4.8, NSMinY(box) + 9.9)];
        [tick lineToPoint:NSMakePoint(NSMinX(box) + 8.6, NSMinY(box) + 13.7)];
        [tick lineToPoint:NSMakePoint(NSMinX(box) + 14.9, NSMinY(box) + 6.1)];
        tick.lineWidth = 2.1;
        tick.lineCapStyle = NSLineCapStyleRound;
        tick.lineJoinStyle = NSLineJoinStyleRound;
        [[NSColor colorWithWhite:1 alpha:on ? 1 : 0.5] setStroke];
        [tick stroke];
    }

    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:13.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: RGB(0xF4EFE6, on ? 1 : 0.5),
    };
    NSSize ts = [self.title sizeWithAttributes:attrs];
    [self.title drawAtPoint:NSMakePoint(30, floor((NSHeight(self.bounds) - ts.height) * 0.5) - 0.5) withAttributes:attrs];
}
@end

static void AddSubviews(NSView *parent, NSArray<NSView *> *views) {
    for (NSView *view in views) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [parent addSubview:view];
    }
}

static NSTextField *WrappingLabel(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.textColor = color;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [label setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    return label;
}

typedef NS_ENUM(NSInteger, PGPadIconKind) {
    PGPadIconNone,
    PGPadIconDualSense,
    PGPadIconDualShock4,
    PGPadIconXbox,
    PGPadIconSwitchPro,
    PGPadIconGeneric,
};

static PGPadIconKind PGPadIconKindOf(GCController *pad) {
    GCExtendedGamepad *g = pad.extendedGamepad;
    if (!g) return PGPadIconNone;
    if ([g isKindOfClass:GCDualSenseGamepad.class]) return PGPadIconDualSense;
    if ([g isKindOfClass:GCDualShockGamepad.class]) return PGPadIconDualShock4;
    if ([g isKindOfClass:GCXboxGamepad.class]) return PGPadIconXbox;
    NSString *category = pad.productCategory ?: @"";
    NSString *vendor = pad.vendorName ?: @"";
    if ([category rangeOfString:@"Switch" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [vendor rangeOfString:@"Nintendo" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        return PGPadIconSwitchPro;
    }
    return PGPadIconGeneric;
}

static NSString *PGPadFamilyLabel(PGPadIconKind kind) {
    switch (kind) {
        case PGPadIconDualSense: return @"DualSense";
        case PGPadIconDualShock4: return @"DualShock 4";
        case PGPadIconXbox: return @"Xbox Controller";
        case PGPadIconSwitchPro: return @"Switch Pro Controller";
        case PGPadIconGeneric: return @"Controller";
        case PGPadIconNone: return @"No controller connected";
    }
}

static NSString *PGPadToolTip(GCController *pad, PGPadIconKind kind) {
    NSString *vendor = [pad.vendorName stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return vendor.length ? vendor : PGPadFamilyLabel(kind);
}

static void DrawThumbstick(NSPoint c, CGFloat r, NSColor *recess, NSColor *cap) {
    [recess setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - r, c.y - r, r * 2, r * 2)] fill];
    CGFloat inner = r * 0.54;
    [cap setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - inner, c.y - inner, inner * 2, inner * 2)] fill];
}

static void DrawDpad(NSPoint c, CGFloat arm, CGFloat thick, NSColor *color) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(c.x - arm, c.y - thick * 0.5, arm * 2, thick)
                                     xRadius:0.45 yRadius:0.45] fill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(c.x - thick * 0.5, c.y - arm, thick, arm * 2)
                                     xRadius:0.45 yRadius:0.45] fill];
}

static void DrawFaceDiamond(NSPoint c, CGFloat spread, CGFloat r, NSColor *color) {
    NSPoint pts[4] = {
        {c.x, c.y - spread}, {c.x + spread, c.y},
        {c.x, c.y + spread}, {c.x - spread, c.y},
    };
    [color setFill];
    for (int i = 0; i < 4; i++) {
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(pts[i].x - r, pts[i].y - r, r * 2, r * 2)] fill];
    }
}

typedef struct {
    CGFloat c1x, c1y, c2x, c2y, px, py;
} PGCubic;

// Traces a symmetric silhouette on a 36x24 canvas from right half-curves starting at (topX, topY).
static NSBezierPath *MirroredBody(CGFloat topX, CGFloat topY, const PGCubic *segs, size_t n) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(36.0 - topX, topY)];
    if (topX > 18.0) [p lineToPoint:NSMakePoint(topX, topY)];
    for (size_t i = 0; i < n; i++) {
        [p curveToPoint:NSMakePoint(segs[i].px, segs[i].py)
          controlPoint1:NSMakePoint(segs[i].c1x, segs[i].c1y)
          controlPoint2:NSMakePoint(segs[i].c2x, segs[i].c2y)];
    }
    CGFloat lastX = segs[n - 1].px, lastY = segs[n - 1].py;
    if (lastX > 18.0) [p lineToPoint:NSMakePoint(36.0 - lastX, lastY)];
    for (size_t i = n; i-- > 0;) {
        CGFloat prevX = (i == 0) ? topX : segs[i - 1].px;
        CGFloat prevY = (i == 0) ? topY : segs[i - 1].py;
        [p curveToPoint:NSMakePoint(36.0 - prevX, prevY)
          controlPoint1:NSMakePoint(36.0 - segs[i].c2x, segs[i].c2y)
          controlPoint2:NSMakePoint(36.0 - segs[i].c1x, segs[i].c1y)];
    }
    [p closePath];
    return p;
}

static NSBezierPath *PadBodyPath(PGPadIconKind kind) {
    static const PGCubic ds5[] = {
        {27.8, 4.2, 30.1, 5.2, 31.2, 7.6},
        {32.8, 11.2, 34.2, 16.4, 33.4, 19.6},
        {32.8, 21.8, 31.0, 22.4, 29.8, 21.6},
        {28.0, 20.6, 26.6, 17.6, 24.8, 16.4},
        {22.8, 16.4, 20.6, 16.9, 18.0, 16.9},
    };
    static const PGCubic ds4[] = {
        {27.2, 3.8, 30.8, 5.6, 31.6, 8.8},
        {32.6, 12.2, 33.6, 15.8, 32.8, 18.6},
        {32.1, 21.0, 29.7, 21.6, 28.2, 20.7},
        {26.6, 19.8, 25.8, 17.2, 24.6, 15.8},
        {22.6, 16.7, 20.6, 16.4, 18.0, 16.4},
    };
    static const PGCubic xbox[] = {
        {24.6, 3.4, 29.6, 4.8, 31.2, 8.0},
        {32.8, 11.4, 33.8, 15.6, 32.9, 18.8},
        {32.1, 21.4, 30.1, 22.2, 28.4, 21.3},
        {26.6, 20.2, 25.4, 17.6, 23.8, 16.7},
        {22.0, 16.0, 20.0, 16.0, 18.0, 16.0},
    };
    static const PGCubic sw[] = {
        {28.8, 4.2, 30.4, 5.8, 31.2, 8.6},
        {32.1, 12.2, 32.6, 16.0, 31.8, 18.8},
        {31.0, 21.1, 29.0, 21.4, 27.5, 20.6},
        {25.8, 19.6, 24.9, 17.2, 23.8, 16.3},
    };
    static const PGCubic generic[] = {
        {28.4, 4.8, 30.6, 6.4, 31.4, 9.2},
        {32.3, 12.4, 32.8, 15.8, 32.0, 18.4},
        {31.2, 20.7, 29.3, 21.2, 27.8, 20.4},
        {26.1, 19.4, 25.2, 17.0, 24.0, 16.2},
    };
    switch (kind) {
        case PGPadIconDualSense: return MirroredBody(24.4, 4.2, ds5, 5);
        case PGPadIconDualShock4: return MirroredBody(23.8, 4.6, ds4, 5);
        case PGPadIconXbox: return MirroredBody(18.0, 3.4, xbox, 5);
        case PGPadIconSwitchPro: return MirroredBody(25.5, 4.2, sw, 4);
        case PGPadIconGeneric:
        case PGPadIconNone: return MirroredBody(25.0, 4.8, generic, 4);
    }
}

static void DrawPadGlyph(PGPadIconKind kind, NSRect rect) {
    NSGraphicsContext *ctx = NSGraphicsContext.currentContext;
    [ctx saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:NSMinX(rect) yBy:NSMinY(rect)];
    [t scaleXBy:NSWidth(rect) / 36.0 yBy:NSHeight(rect) / 24.0];
    [t concat];

    NSBezierPath *body = PadBodyPath(kind);
    if (kind == PGPadIconNone) {
        body.lineWidth = 1.25;
        body.lineJoinStyle = NSLineJoinStyleRound;
        [RGB(0x8E89A3, 0.36) setStroke];
        [body stroke];
        DrawDpad(NSMakePoint(10.2, 10.6), 2.1, 1.05, RGB(0x8E89A3, 0.30));
        DrawFaceDiamond(NSMakePoint(25.8, 10.6), 1.85, 0.65, RGB(0x8E89A3, 0.30));
        [ctx restoreGraphicsState];
        return;
    }

    DrawRadialGlow(NSMakePoint(18.0, 12.5), 18.5, 11.5, 0x45E59A, 0.12);

    [ctx saveGraphicsState];
    [body addClip];
    NSGradient *fill = [[NSGradient alloc] initWithColorsAndLocations:
                        RGB(0xCBE7DA, 0.88), 0.0,
                        RGB(0x95C8B3, 0.78), 0.58,
                        RGB(0x74A894, 0.74), 1.0, nil];
    [fill drawFromPoint:NSMakePoint(0, 3) toPoint:NSMakePoint(0, 22) options:0];
    [ctx restoreGraphicsState];

    [RGB(0xE8FFF4, 0.28) setStroke];
    body.lineWidth = 0.7;
    [body stroke];

    NSColor *detail = RGB(0x0E101C, 0.88);
    NSColor *cap = RGB(0x527B6C, 0.78);
    NSColor *accent = RGB(0x5AF0AA, 0.85);

    switch (kind) {
        case PGPadIconDualSense: {
            NSBezierPath *tp = [NSBezierPath bezierPath];
            [tp moveToPoint:NSMakePoint(12.2, 4.3)];
            [tp lineToPoint:NSMakePoint(23.8, 4.3)];
            [tp lineToPoint:NSMakePoint(22.6, 9.7)];
            [tp lineToPoint:NSMakePoint(13.4, 9.7)];
            [tp closePath];
            [detail setFill];
            [tp fill];

            NSBezierPath *bar = [NSBezierPath bezierPath];
            [bar moveToPoint:NSMakePoint(12.1, 4.6)];
            [bar lineToPoint:NSMakePoint(13.2, 9.5)];
            [bar moveToPoint:NSMakePoint(23.9, 4.6)];
            [bar lineToPoint:NSMakePoint(22.8, 9.5)];
            bar.lineWidth = 0.85;
            bar.lineCapStyle = NSLineCapStyleRound;
            [accent setStroke];
            [bar stroke];

            DrawDpad(NSMakePoint(7.9, 9.4), 2.15, 1.1, detail);
            DrawFaceDiamond(NSMakePoint(28.1, 9.4), 1.85, 0.72, detail);
            DrawThumbstick(NSMakePoint(13.3, 14.3), 2.1, detail, cap);
            DrawThumbstick(NSMakePoint(22.7, 14.3), 2.1, detail, cap);
            [detail setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(16.9, 15.1, 2.2, 0.85) xRadius:0.4 yRadius:0.4] fill];
            break;
        }
        case PGPadIconDualShock4: {
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(12.8, 4.8, 10.4, 4.8)
                                                               xRadius:0.8 yRadius:0.8];
            [detail setFill];
            [tp fill];

            NSBezierPath *bar = [NSBezierPath bezierPath];
            [bar moveToPoint:NSMakePoint(14.0, 4.7)];
            [bar lineToPoint:NSMakePoint(22.0, 4.7)];
            bar.lineWidth = 0.95;
            bar.lineCapStyle = NSLineCapStyleRound;
            [accent setStroke];
            [bar stroke];

            DrawDpad(NSMakePoint(8.3, 9.4), 2.15, 1.1, detail);
            DrawFaceDiamond(NSMakePoint(27.7, 9.4), 1.85, 0.72, detail);
            DrawThumbstick(NSMakePoint(13.4, 14.2), 2.1, detail, cap);
            DrawThumbstick(NSMakePoint(22.6, 14.2), 2.1, detail, cap);
            [detail setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(17.25, 13.75, 1.5, 1.5)] fill];
            break;
        }
        case PGPadIconXbox: {
            [detail setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(16.1, 5.1, 3.8, 3.8)] fill];
            NSBezierPath *xMark = [NSBezierPath bezierPath];
            [xMark moveToPoint:NSMakePoint(17.1, 6.1)];
            [xMark lineToPoint:NSMakePoint(18.9, 7.9)];
            [xMark moveToPoint:NSMakePoint(18.9, 6.1)];
            [xMark lineToPoint:NSMakePoint(17.1, 7.9)];
            xMark.lineWidth = 0.75;
            xMark.lineCapStyle = NSLineCapStyleRound;
            [accent setStroke];
            [xMark stroke];

            [detail setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(14.6, 9.7, 1.2, 1.2)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(20.2, 9.7, 1.2, 1.2)] fill];

            DrawThumbstick(NSMakePoint(9.1, 9.5), 2.2, detail, cap);
            DrawDpad(NSMakePoint(13.1, 14.3), 2.05, 1.05, detail);
            DrawThumbstick(NSMakePoint(22.9, 14.3), 2.2, detail, cap);
            DrawFaceDiamond(NSMakePoint(26.9, 9.5), 1.85, 0.72, detail);
            break;
        }
        case PGPadIconSwitchPro: {
            [detail setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(14.0, 6.7, 1.5, 0.65) xRadius:0.3 yRadius:0.3] fill];
            DrawDpad(NSMakePoint(21.3, 7.0), 0.85, 0.55, detail);
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(15.2, 10.0, 1.35, 1.35) xRadius:0.25 yRadius:0.25] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(19.45, 10.0, 1.4, 1.4)] fill];

            DrawThumbstick(NSMakePoint(9.3, 9.3), 2.1, detail, cap);
            DrawDpad(NSMakePoint(13.3, 14.1), 1.95, 1.0, detail);
            DrawThumbstick(NSMakePoint(22.7, 14.1), 2.1, detail, cap);
            DrawFaceDiamond(NSMakePoint(26.7, 9.3), 1.8, 0.7, detail);
            break;
        }
        case PGPadIconGeneric:
        case PGPadIconNone:
            DrawDpad(NSMakePoint(9.5, 10.4), 2.15, 1.1, detail);
            DrawFaceDiamond(NSMakePoint(26.5, 10.4), 1.85, 0.72, detail);
            [detail setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(15.0, 10.0, 1.8, 0.9) xRadius:0.4 yRadius:0.4] fill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(19.2, 10.0, 1.8, 0.9) xRadius:0.4 yRadius:0.4] fill];
            break;
    }

    [ctx restoreGraphicsState];
}

static const NSUInteger MaxPadsPerRow = 4;
static const CGFloat PadIconW = 34;
static const CGFloat PadIconH = 23;
static const CGFloat PadGapX = 8;
static const CGFloat PadGapY = 6;

@interface PGPadIconView : NSView
@property (nonatomic) PGPadIconKind kind;
@end
@implementation PGPadIconView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect { DrawPadGlyph(_kind, self.bounds); }
@end

@interface PGControllerTrayView : NSView
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *kinds;
@property (nonatomic, readonly) NSArray<PGPadIconView *> *iconViews;
@end
@implementation PGControllerTrayView {
    NSMutableArray<PGPadIconView *> *_icons;
    NSArray<NSString *> *_tips;
}
- (BOOL)isFlipped { return YES; }
- (NSArray<PGPadIconView *> *)iconViews { return [_icons copy] ?: @[]; }
- (NSSize)intrinsicContentSize {
    NSUInteger count = MAX((NSUInteger)1, _kinds.count);
    NSUInteger rows = (count + MaxPadsPerRow - 1) / MaxPadsPerRow;
    NSUInteger cols = MIN(count, MaxPadsPerRow);
    return NSMakeSize(cols * PadIconW + (cols - 1) * PadGapX, rows * PadIconH + (rows - 1) * PadGapY);
}
- (void)addIcon:(PGPadIconKind)kind tip:(NSString *)tip {
    PGPadIconView *v = [PGPadIconView new];
    v.kind = kind;
    v.toolTip = tip;
    v.accessibilityElement = YES;
    v.accessibilityRole = NSAccessibilityImageRole;
    v.accessibilityLabel = tip;
    [self addSubview:v];
    [_icons addObject:v];
}
- (void)setKinds:(NSArray<NSNumber *> *)kinds tips:(NSArray<NSString *> *)tips {
    NSArray<NSNumber *> *nextKinds = kinds ?: @[];
    NSArray<NSString *> *nextTips = tips ?: @[];
    if (_icons && [_kinds isEqual:nextKinds] && [_tips isEqual:nextTips]) return;
    _kinds = [nextKinds copy];
    _tips = [nextTips copy];
    if (!_icons) _icons = [NSMutableArray array];
    for (NSView *v in _icons) [v removeFromSuperview];
    [_icons removeAllObjects];

    if (_kinds.count == 0) {
        NSString *empty = PGPadFamilyLabel(PGPadIconNone);
        [self addIcon:PGPadIconNone tip:empty];
        self.accessibilityLabel = empty;
    } else {
        NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:_kinds.count];
        for (NSUInteger i = 0; i < _kinds.count; i++) {
            PGPadIconKind k = (PGPadIconKind)_kinds[i].integerValue;
            NSString *tip = (i < _tips.count && _tips[i].length) ? _tips[i] : PGPadFamilyLabel(k);
            [self addIcon:k tip:tip];
            [names addObject:tip];
        }
        self.accessibilityLabel = [names componentsJoinedByString:@", "];
    }
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout:YES];
}
- (void)layout {
    [super layout];
    NSUInteger count = _icons.count;
    if (!count) return;
    NSUInteger rows = (count + MaxPadsPerRow - 1) / MaxPadsPerRow;
    CGFloat totalH = rows * PadIconH + (rows - 1) * PadGapY;
    CGFloat startY = floor((NSHeight(self.bounds) - totalH) * 0.5);
    for (NSUInteger r = 0; r < rows; r++) {
        NSUInteger first = r * MaxPadsPerRow;
        NSUInteger inRow = MIN(MaxPadsPerRow, count - first);
        CGFloat rowW = inRow * PadIconW + (inRow - 1) * PadGapX;
        CGFloat startX = floor((NSWidth(self.bounds) - rowW) * 0.5);
        CGFloat y = startY + r * (PadIconH + PadGapY);
        for (NSUInteger c = 0; c < inRow; c++) {
            _icons[first + c].frame = NSMakeRect(startX + c * (PadIconW + PadGapX), y, PadIconW, PadIconH);
        }
    }
}
@end

@interface PGLauncherApp : NSObject <NSApplicationDelegate, NSTextFieldDelegate>
@property NSUserDefaults *defaults;
@property NSWindow *window;
@property NSTextField *pathField, *gameStatusLabel;
@property NSImageView *gameIcon;
@property PGControllerTrayView *controllerTray;
@property NSButton *chooseButton, *useDefaultButton, *playButton, *directLaunchCheckbox;
@property PGStatusBadge *gameBadge;
@property PGWorkspaceView *workspace;
@property NSMutableArray<GCController *> *connectedControllers;
@property dispatch_queue_t work;
@property NSUInteger revision;
@property BOOL optionHeld, launching;
@end

@implementation PGLauncherApp

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if ((self = [super init])) {
        _defaults = defaults;
        _connectedControllers = [NSMutableArray array];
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

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return YES;
}

- (void)showSettings {
    BOOL first = !_window;
    NSWindow *window = [self loadWindow];
    if (first) [window center];
    [window makeKeyAndOrderFront:nil];
}

- (NSWindow *)loadWindow {
    if (_window) return _window;
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, WindowWidth, WindowMinHeight)
                                          styleMask:style backing:NSBackingStoreBuffered defer:NO];
    _window.title = Title;
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.movableByWindowBackground = YES;
    _window.backgroundColor = RGB(0x111118, 1);
    _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _window.releasedWhenClosed = NO;

    NSView *content = _window.contentView;
    content.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    PGSidebarView *sidebar = [PGSidebarView new];
    PGSeamView *seam = [PGSeamView new];
    _workspace = [PGWorkspaceView new];
    AddSubviews(content, @[sidebar, seam, _workspace]);

    NSImageView *icon = [NSImageView new];
    icon.image = NSApp.applicationIconImage;
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;

    NSTextField *name = [NSTextField labelWithString:Title];
    name.font = [NSFont systemFontOfSize:19.5 weight:NSFontWeightSemibold];
    name.textColor = RGB(0xF8F1E3, 1);
    name.alignment = NSTextAlignmentCenter;

    NSTextField *subtitle = WrappingLabel(@"Controller support for the\nnative Mac client",
                                          11.0, NSFontWeightRegular, RGB(0xABA5B8, 1));
    subtitle.alignment = NSTextAlignmentCenter;

    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSTextField *versionLabel = [NSTextField labelWithString:version.length ? [@"v" stringByAppendingString:version] : @""];
    versionLabel.font = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular];
    versionLabel.textColor = RGB(0x89839B, 1);

    PGCardView *statusCard = [PGCardView new];
    statusCard.fillColor = RGB(0x0C0B14, 0.66);
    statusCard.borderColor = RGB(0x3D3854, 1);
    statusCard.cornerRadius = 10;
    statusCard.topHighlightAlpha = 0.20;

    _gameBadge = [PGStatusBadge new];
    _gameIcon = [NSImageView new];
    _gameIcon.imageScaling = NSImageScaleProportionallyUpOrDown;
    AddSubviews(_gameBadge, @[_gameIcon]);

    _gameStatusLabel = WrappingLabel(@"Checking the game…", 12.0, NSFontWeightSemibold, RGB(0xF4EFE6, 1));

    PGHairlineView *statusRule = [PGHairlineView new];

    _controllerTray = [PGControllerTrayView new];
    [_controllerTray setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    [_controllerTray setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];

    AddSubviews(statusCard, @[_gameBadge, _gameStatusLabel, statusRule, _controllerTray]);
    AddSubviews(sidebar, @[icon, name, subtitle, statusCard, versionLabel]);

    NSTextField *locLabel = [NSTextField labelWithString:@"Game location"];
    locLabel.font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightSemibold];
    locLabel.textColor = RGB(0xF2ECE2, 1);

    PGButton *useDefault = [PGButton buttonWithTitle:@"Use Default" target:self action:@selector(useDefaultClicked:)];
    useDefault.style = PGButtonStyleSubtle;
    useDefault.bordered = NO;
    _useDefaultButton = useDefault;

    PGCardView *pathWell = [PGCardView new];
    pathWell.fillColor = RGB(0x0B0B12, 1);
    pathWell.borderColor = RGB(0x403D56, 1);
    pathWell.cornerRadius = 7;

    _pathField = [PGPathField new];
    _pathField.accessibilityLabel = locLabel.stringValue;
    _pathField.bordered = NO;
    _pathField.bezeled = NO;
    _pathField.drawsBackground = NO;
    _pathField.focusRingType = NSFocusRingTypeExterior;
    _pathField.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
    _pathField.textColor = RGB(0xECE7DF, 1);
    _pathField.usesSingleLineMode = YES;
    _pathField.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _pathField.placeholderAttributedString = [[NSAttributedString alloc]
        initWithString:PGDefaultGamePath().stringByAbbreviatingWithTildeInPath
            attributes:@{
                NSFontAttributeName: _pathField.font,
                NSForegroundColorAttributeName: RGB(0x706D84, 1),
            }];
    _pathField.stringValue = (SavedPath(_defaults) ?: PGDefaultGamePath()).stringByAbbreviatingWithTildeInPath;
    if (@available(macOS 14.0, *)) _pathField.contentType = NSTextContentTypeURL; // keeps AutoFill off the path field
    _pathField.delegate = self;
    [_pathField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    pathWell.focusTarget = _pathField;
    AddSubviews(pathWell, @[_pathField]);

    PGButton *choose = [PGButton buttonWithTitle:@"Choose…" target:self action:@selector(chooseGame:)];
    choose.style = PGButtonStyleSecondary;
    choose.bordered = NO;
    _chooseButton = choose;

    PGCardView *directCard = [PGCardView new];
    directCard.fillColor = RGB(0x1E1D29, 1);
    directCard.borderColor = RGB(0x38364C, 1);
    directCard.cornerRadius = 10;
    directCard.topHighlightAlpha = 0.22;
    directCard.drawsShadow = YES;

    PGCheckbox *direct = [[PGCheckbox alloc] initWithFrame:NSZeroRect];
    [direct setButtonType:NSButtonTypeSwitch];
    direct.title = @"Open the game directly next time";
    direct.target = self;
    direct.action = @selector(directChanged:);
    direct.bordered = NO;
    direct.state = DirectEnabled(_defaults) ? NSControlStateValueOn : NSControlStateValueOff;
    _directLaunchCheckbox = direct;

    NSTextField *help = WrappingLabel(@"Hold Option when opening this app\nto change settings.",
                                      11.75, NSFontWeightRegular, RGB(0xA4A0B6, 1));
    AddSubviews(directCard, @[_directLaunchCheckbox, help]);

    PGHairlineView *dockRule = [PGHairlineView new];

    PGButton *play = [PGButton buttonWithTitle:@"Play" target:self action:@selector(playClicked:)];
    play.style = PGButtonStylePlay;
    play.bordered = NO;
    play.keyEquivalent = @"\r";
    play.enabled = NO;
    play.glowHost = _workspace;
    _playButton = play;
    _workspace.playButton = play;

    AddSubviews(_workspace, @[locLabel, _useDefaultButton, pathWell, _chooseButton, directCard, dockRule, _playButton]);

    NSLayoutConstraint *preferredHeight = [content.heightAnchor constraintEqualToConstant:WindowMinHeight];
    preferredHeight.priority = NSLayoutPriorityDefaultLow;
    // Keep extra space above the card when the status text shrinks.
    NSLayoutConstraint *compactCard = [statusCard.heightAnchor constraintEqualToConstant:0];
    compactCard.priority = NSLayoutPriorityDefaultLow - 1;

    [NSLayoutConstraint activateConstraints:@[
        [content.widthAnchor constraintEqualToConstant:WindowWidth],
        [content.heightAnchor constraintGreaterThanOrEqualToConstant:WindowMinHeight],
        preferredHeight, compactCard,

        [sidebar.topAnchor constraintEqualToAnchor:content.topAnchor],
        [sidebar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [sidebar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [sidebar.widthAnchor constraintEqualToConstant:SidebarWidth],

        [seam.topAnchor constraintEqualToAnchor:content.topAnchor],
        [seam.leadingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
        [seam.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [seam.widthAnchor constraintEqualToConstant:1],

        [_workspace.topAnchor constraintEqualToAnchor:content.topAnchor],
        [_workspace.leadingAnchor constraintEqualToAnchor:seam.trailingAnchor],
        [_workspace.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [_workspace.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],

        [icon.centerXAnchor constraintEqualToAnchor:sidebar.centerXAnchor],
        [icon.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:44],
        [icon.widthAnchor constraintEqualToConstant:114],
        [icon.heightAnchor constraintEqualToConstant:114],

        [name.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:8],
        [name.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:12],
        [name.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-12],

        [subtitle.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:5],
        [subtitle.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:14],
        [subtitle.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-14],

        [statusCard.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:17],
        [statusCard.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-17],
        [statusCard.topAnchor constraintGreaterThanOrEqualToAnchor:subtitle.bottomAnchor constant:14],
        [statusCard.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-24],

        [versionLabel.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
        [versionLabel.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-5],

        [_gameBadge.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:10],
        [_gameBadge.topAnchor constraintEqualToAnchor:statusCard.topAnchor constant:11],
        [_gameBadge.widthAnchor constraintEqualToConstant:24],
        [_gameBadge.heightAnchor constraintEqualToConstant:24],

        [_gameIcon.centerXAnchor constraintEqualToAnchor:_gameBadge.centerXAnchor],
        [_gameIcon.centerYAnchor constraintEqualToAnchor:_gameBadge.centerYAnchor],
        [_gameIcon.widthAnchor constraintEqualToConstant:20],
        [_gameIcon.heightAnchor constraintEqualToConstant:20],

        [_gameStatusLabel.leadingAnchor constraintEqualToAnchor:_gameBadge.trailingAnchor constant:7],
        [_gameStatusLabel.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-12],
        [_gameStatusLabel.topAnchor constraintEqualToAnchor:statusCard.topAnchor constant:15],

        [statusRule.topAnchor constraintGreaterThanOrEqualToAnchor:_gameStatusLabel.bottomAnchor constant:10],
        [statusRule.topAnchor constraintGreaterThanOrEqualToAnchor:_gameBadge.bottomAnchor constant:11],
        [statusRule.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:11],
        [statusRule.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-11],
        [statusRule.heightAnchor constraintEqualToConstant:1],

        [_controllerTray.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:11],
        [_controllerTray.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-11],
        [_controllerTray.topAnchor constraintEqualToAnchor:statusRule.bottomAnchor constant:8],
        [_controllerTray.bottomAnchor constraintEqualToAnchor:statusCard.bottomAnchor constant:-8],

        [locLabel.leadingAnchor constraintEqualToAnchor:_workspace.leadingAnchor constant:28],
        [locLabel.centerYAnchor constraintEqualToAnchor:_useDefaultButton.centerYAnchor],

        [_useDefaultButton.topAnchor constraintEqualToAnchor:_workspace.topAnchor constant:44],
        [_useDefaultButton.trailingAnchor constraintEqualToAnchor:_workspace.trailingAnchor constant:-28],
        [_useDefaultButton.widthAnchor constraintEqualToConstant:88],
        [_useDefaultButton.heightAnchor constraintEqualToConstant:24],

        [pathWell.topAnchor constraintEqualToAnchor:_useDefaultButton.bottomAnchor constant:10],
        [pathWell.leadingAnchor constraintEqualToAnchor:_workspace.leadingAnchor constant:28],
        [pathWell.heightAnchor constraintEqualToConstant:35],

        [_pathField.leadingAnchor constraintEqualToAnchor:pathWell.leadingAnchor constant:11],
        [_pathField.trailingAnchor constraintEqualToAnchor:pathWell.trailingAnchor constant:-11],
        [_pathField.centerYAnchor constraintEqualToAnchor:pathWell.centerYAnchor],

        [_chooseButton.leadingAnchor constraintEqualToAnchor:pathWell.trailingAnchor constant:8],
        [_chooseButton.trailingAnchor constraintEqualToAnchor:_workspace.trailingAnchor constant:-28],
        [_chooseButton.centerYAnchor constraintEqualToAnchor:pathWell.centerYAnchor],
        [_chooseButton.widthAnchor constraintEqualToConstant:88],
        [_chooseButton.heightAnchor constraintEqualToConstant:35],

        [directCard.topAnchor constraintEqualToAnchor:pathWell.bottomAnchor constant:20],
        [directCard.leadingAnchor constraintEqualToAnchor:_workspace.leadingAnchor constant:28],
        [directCard.trailingAnchor constraintEqualToAnchor:_workspace.trailingAnchor constant:-28],

        [_directLaunchCheckbox.topAnchor constraintEqualToAnchor:directCard.topAnchor constant:14],
        [_directLaunchCheckbox.leadingAnchor constraintEqualToAnchor:directCard.leadingAnchor constant:19],
        [_directLaunchCheckbox.trailingAnchor constraintLessThanOrEqualToAnchor:directCard.trailingAnchor constant:-18],

        [help.topAnchor constraintEqualToAnchor:_directLaunchCheckbox.bottomAnchor constant:7],
        [help.leadingAnchor constraintEqualToAnchor:directCard.leadingAnchor constant:49],
        [help.trailingAnchor constraintEqualToAnchor:directCard.trailingAnchor constant:-18],
        [help.bottomAnchor constraintEqualToAnchor:directCard.bottomAnchor constant:-14],

        [dockRule.topAnchor constraintGreaterThanOrEqualToAnchor:directCard.bottomAnchor constant:18],
        [dockRule.leadingAnchor constraintEqualToAnchor:_workspace.leadingAnchor constant:28],
        [dockRule.trailingAnchor constraintEqualToAnchor:_workspace.trailingAnchor constant:-28],
        [dockRule.heightAnchor constraintEqualToConstant:1],

        [_playButton.topAnchor constraintEqualToAnchor:dockRule.bottomAnchor constant:18],
        [_playButton.leadingAnchor constraintEqualToAnchor:_workspace.leadingAnchor constant:28],
        [_playButton.trailingAnchor constraintEqualToAnchor:_workspace.trailingAnchor constant:-28],
        [_playButton.heightAnchor constraintEqualToConstant:45],
        [_playButton.bottomAnchor constraintEqualToAnchor:_workspace.bottomAnchor constant:-26],
    ]];

    _window.initialFirstResponder = _playButton;
    for (NSString *event in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(controllersChanged:) name:event object:nil];
    for (NSString *event in @[NSWorkspaceDidLaunchApplicationNotification, NSWorkspaceDidTerminateApplicationNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(appsChanged:) name:event object:nil];
    [self controllersChanged:nil];
    [self fitWindowHeight];
    return _window;
}

- (void)fitWindowHeight {
    if (!_window) return;
    [_window layoutIfNeeded];
    CGFloat target = MAX(WindowMinHeight, ceil(_window.contentView.fittingSize.height));
    NSRect frame = _window.frame;
    if (fabs(NSHeight(frame) - target) > 0.5) {
        frame.origin.y += NSHeight(frame) - target;
        frame.size.height = target;
        [_window setFrame:frame display:YES];
        [_window layoutIfNeeded];
    }
}

- (void)controllersChanged:(NSNotification *)note {
    if (!note) {
        [self showControllers:GCController.controllers];
        return;
    }
    if (![note.object isKindOfClass:GCController.class]) return;
    NSMutableArray<GCController *> *next = [_connectedControllers mutableCopy];
    if ([note.name isEqual:GCControllerDidDisconnectNotification]) {
        [next removeObjectIdenticalTo:note.object];
    } else if ([note.name isEqual:GCControllerDidConnectNotification] && ![next containsObject:note.object]) {
        [next addObject:note.object];
    }
    [self showControllers:next];
}

- (void)showControllers:(NSArray<GCController *> *)controllers {
    NSMutableArray<GCController *> *ordered = [NSMutableArray array];
    for (GCController *pad in _connectedControllers) {
        if ([controllers containsObject:pad] && pad.extendedGamepad && ![ordered containsObject:pad])
            [ordered addObject:pad];
    }
    for (GCController *pad in controllers) {
        if (pad.extendedGamepad && ![ordered containsObject:pad]) [ordered addObject:pad];
    }
    [_connectedControllers setArray:ordered];

    NSMutableArray<NSNumber *> *kinds = [NSMutableArray arrayWithCapacity:ordered.count];
    NSMutableArray<NSString *> *tips = [NSMutableArray arrayWithCapacity:ordered.count];
    for (GCController *pad in ordered) {
        PGPadIconKind kind = PGPadIconKindOf(pad);
        [kinds addObject:@(kind)];
        [tips addObject:PGPadToolTip(pad, kind)];
    }
    [_controllerTray setKinds:kinds tips:tips];
    [self fitWindowHeight];
}

- (void)appsChanged:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if ([app.bundleIdentifier isEqual:@POE_BUNDLE]) [self refreshStatus];
}

- (void)status:(NSString *)text icon:(NSString *)name color:(NSColor *)color {
    BOOL ready = [name isEqual:@"checkmark.circle.fill"];
    _gameStatusLabel.font = [NSFont systemFontOfSize:ready ? 12.0 : 11.25
                                              weight:ready ? NSFontWeightSemibold : NSFontWeightRegular];
    _gameStatusLabel.textColor = RGB(0xF4EFE6, 1);
    _gameStatusLabel.stringValue = text;

    NSColor *glyph = ready ? RGB(0x081C12, 1) : NSColor.whiteColor;
    if ([name isEqual:@"exclamationmark.triangle.fill"]) glyph = RGB(0x1B1105, 1);
    if ([name isEqual:@"ellipsis.circle"]) glyph = color;
    NSImage *sym = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    NSImageSymbolConfiguration *sizeCfg = [NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightSemibold];
    NSImageSymbolConfiguration *palCfg = [NSImageSymbolConfiguration configurationWithPaletteColors:@[glyph, color]];
    _gameIcon.image = [sym imageWithSymbolConfiguration:[sizeCfg configurationByApplyingConfiguration:palCfg]];
    _gameIcon.contentTintColor = color;
    _gameBadge.haloColor = [name isEqual:@"ellipsis.circle"] ? nil : color;
    [_gameBadge setNeedsDisplay:YES];
    [self fitWindowHeight];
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
    [self status:@"Checking the game…" icon:@"ellipsis.circle" color:RGB(0x8D89A0, 1)];
    // Discard stale edits before reading the game, and again after validation.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (revision != self.revision) return;
        dispatch_async(self.work, ^{
            NSString *error = PGCheckLaunch(path);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (revision != self.revision) return;
                if (error) [self status:error icon:@"xmark.circle.fill" color:RGB(0xE8535E, 1)];
                else if (PGGameIsRunning()) [self status:Running icon:@"info.circle.fill" color:RGB(0x4A8EF7, 1)];
                else {
                    [self status:@"Ready to play" icon:@"checkmark.circle.fill" color:RGB(0x38D98A, 1)];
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
    [self status:@"Starting Path of Exile 2…" icon:@"ellipsis.circle" color:RGB(0x8D89A0, 1)];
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
            [self status:error icon:@"exclamationmark.triangle.fill" color:RGB(0xF2A23C, 1)];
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
