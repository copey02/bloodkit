// ----------------------------------------------------------------------------
// The parts of the sidebar that no source list has: cards of pinned rows, the dashed places a dragged row can go to,
// and the button at the bottom.
// ----------------------------------------------------------------------------

#include "../bloodkit_ui_tokens.h"

static const CGFloat BKSidebarInset = 10.0;     // from the pane to the pill of a selected row
static const CGFloat BKSidebarCardGap = 8.0;
static const CGFloat BKSidebarCardHeight = 66.0;
static const CGFloat BKSidebarCardRadius = BK_RADIUS_SIDEBAR_CARD;
static const CGFloat BKSidebarCardIconMid = 18.0;  // from the top of a card
static const CGFloat BKSidebarCardNameEnd = 7.0;   // from the bottom
static const CGFloat BKSidebarCardFont = 12.0;
static const CGFloat BKSidebarRowRadius = BK_RADIUS_SIDEBAR_INNER;
static const CGFloat BKSidebarBadgeFont = 11.0;
static const CGFloat BKSidebarCardBadgeFont = 13.0;

typedef NS_ENUM(NSInteger, BKSidebarSlotLook) {
    BKSidebarSlotGap,  // the dragged row lands here
    BKSidebarSlotHint, // it could be dropped here
    BKSidebarSlotRing, // around the row it is dropped on
};

/// A dashed rounded outline. Core Animation draws it, so it costs nothing while it stands there.
@interface BKMacSidebarSlotView : NSView
@property (nonatomic, assign) BKSidebarSlotLook look;
@property (nonatomic, assign) CGFloat radius;
@property (nonatomic, copy) NSString *caption;
@property (nonatomic, readonly) CAShapeLayer *dashes;
@end
@implementation BKMacSidebarSlotView {
    NSTextField *_label;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
    _radius = BKSidebarRowRadius;
    _dashes = [CAShapeLayer layer];
    _dashes.lineWidth = 1.25;
    _dashes.lineDashPattern = @[@4, @3];
    [self.layer addSublayer:_dashes];
    _label = [NSTextField labelWithString:@""];
    _label.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium];
    _label.textColor = NSColor.secondaryLabelColor;
    _label.alignment = NSTextAlignmentCenter;
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_label];
    self.accessibilityElement = NO;
    return self;
}
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)setLook:(BKSidebarSlotLook)look { if (_look != look) { _look = look; self.needsDisplay = YES; } }
- (void)setCaption:(NSString *)caption {
    _caption = [caption copy];
    _label.stringValue = caption ?: @"";
    _label.hidden = caption.length == 0u;
    self.needsLayout = YES;
}
- (void)updateLayer {
    BOOL hint = self.look == BKSidebarSlotHint;
    NSColor *ink = hint ? NSColor.labelColor : NSColor.controlAccentColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _dashes.fillColor = [ink colorWithAlphaComponent:hint ? 0.05 : self.look == BKSidebarSlotRing ? 0.10 : 0.16].CGColor;
    _dashes.strokeColor = [ink colorWithAlphaComponent:hint ? 0.28 : self.look == BKSidebarSlotRing ? 0.95 : 0.65].CGColor;
    [CATransaction commit];
}
- (void)layout {
    [super layout];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _dashes.frame = self.bounds;
    NSRect r = NSInsetRect(self.bounds, 1.0, 1.0);
    CGFloat rad = fmax(0.0, fmin(self.radius, fmin(r.size.width, r.size.height) * 0.5));
    CGPathRef path = r.size.width > 0.0 && r.size.height > 0.0 ? CGPathCreateWithRoundedRect(r, rad, rad, NULL) : NULL;
    _dashes.path = path;
    CGPathRelease(path);
    [CATransaction commit];
    CGFloat h = _label.intrinsicContentSize.height;
    _label.frame = NSMakeRect(8.0, floor((self.bounds.size.height - h) * 0.5), fmax(0.0, self.bounds.size.width - 16.0), h);
}
@end

// Counts: digits of one width in a capsule. A row, a card and the picture of either under the pointer have the same one.

static NSFont *bk_sidebar_badge_font(CGFloat points) { return [NSFont monospacedDigitSystemFontOfSize:points weight:NSFontWeightSemibold]; }

/// As high as its line, and never narrower than it is high.
static NSSize bk_sidebar_badge_size(NSString *text, NSFont *font) {
    if (text.length == 0u) return NSZeroSize;
    NSSize s = [text sizeWithAttributes:@{ NSFontAttributeName: font }];
    CGFloat h = ceil(s.height) + 2.0;
    return NSMakeSize(fmax(h, ceil(s.width) + ceil(font.pointSize) + 1.0), h);
}

static BOOL bk_is_dark(NSAppearance *a);

/// `filled` stands for the accent behind it.
static void bk_sidebar_draw_badge(NSString *text, NSFont *font, NSColor *ink, BOOL filled, NSRect r) {
    if (text.length == 0u) return;
    // Where the sidebar is vibrant, its fills are opaque greys that only a vibrant view blends. This one lies over a card as well
    __block NSColor *fill = [NSColor colorWithWhite:1.0 alpha:0.22];
    if (!filled) {
        NSAppearance *plain = [NSAppearance appearanceNamed:bk_is_dark(NSAppearance.currentDrawingAppearance) ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        [plain performAsCurrentDrawingAppearance:^{ fill = [NSColor colorWithCGColor:NSColor.quaternaryLabelColor.CGColor]; }];
    }
    [fill setFill];
    CGFloat rad = r.size.height * 0.5;
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad] fill];
    NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: ink };
    NSSize s = [text sizeWithAttributes:attrs];
    [text drawAtPoint:NSMakePoint(NSMidX(r) - s.width * 0.5, NSMidY(r) - s.height * 0.5) withAttributes:attrs];
}

@interface BKMacSidebarBadgeCell : NSTextFieldCell
@end
@implementation BKMacSidebarBadgeCell
- (NSSize)cellSize { return bk_sidebar_badge_size(self.stringValue, self.font); }
- (NSSize)cellSizeForBounds:(NSRect)rect { (void)rect; return self.cellSize; }
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view {
    // On the accent AppKit tells the cells of a row, and a card gives its count white ink itself
    BOOL filled = self.backgroundStyle == NSBackgroundStyleEmphasized || [self.textColor isEqual:NSColor.whiteColor];
    (void)view;
    bk_sidebar_draw_badge(self.stringValue, self.font, filled ? NSColor.whiteColor : self.textColor, filled, frame);
}
@end

@interface BKMacSidebarBadge : NSTextField
+ (instancetype)badgeWithFont:(CGFloat)points;
@end
@implementation BKMacSidebarBadge
+ (Class)cellClass { return BKMacSidebarBadgeCell.class; }
+ (instancetype)badgeWithFont:(CGFloat)points {
    BKMacSidebarBadge *b = [self labelWithString:@""];
    b.font = bk_sidebar_badge_font(points);
    b.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSNumber *way in @[@(NSLayoutConstraintOrientationHorizontal), @(NSLayoutConstraintOrientationVertical)]) {
        [b setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:way.integerValue];
        [b setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:way.integerValue];
    }
    return b;
}
- (NSSize)intrinsicContentSize { return bk_sidebar_badge_size(self.stringValue, self.font); }
- (BOOL)allowsVibrancy { return NO; } // all of a vibrant label has one ink, and the digits would be lost in the capsule
- (void)setStringValue:(NSString *)s {
    [super setStringValue:s];
    [self invalidateIntrinsicContentSize];
}
@end

@class BKPulseGridView;

/// One pinned destination: its symbol and count above, its name in up to two lines below.
@interface BKMacSidebarCardView : NSView
@property (nonatomic, weak) BKMacHostedSidebarManager *bkManager;
@property (nonatomic, strong) BKMacSidebarNode *node;
@property (nonatomic, assign) BOOL selected;
@property (nonatomic, assign) BOOL hovered;
@property (nonatomic, assign) BOOL pressed;
@property (nonatomic, assign) BOOL dropTarget; // files are held over it
@property (nonatomic, assign) BOOL asked;      // its menu is open
@property (nonatomic, readonly) NSImageView *icon;
@property (nonatomic, readonly) NSTextField *title;
@property (nonatomic, readonly) NSTextField *count;
@property (nonatomic, readonly) BKPulseGridView *pulse; // in place of the icon while the destination works
- (void)refresh;
@end

/// Title and cards. It is the first row of the outline view, so it scrolls, slides and resizes with the list below it.
@interface BKMacSidebarPinnedGridView : NSView
@property (nonatomic, weak) BKMacHostedSidebarManager *bkManager;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) uint32_t selectedId;
@property (nonatomic, assign) NSInteger slotIndex;    // where the dragged card would go, -1 for nowhere
@property (nonatomic, assign) uint32_t draggedId;     // this card is under the pointer, not in the grid
@property (nonatomic, assign) BOOL dragging;          // keeps room for a card
@property (nonatomic, readonly) NSArray<BKMacSidebarCardView *> *cards;
@property (nonatomic, readonly) BKMacSidebarSlotView *slot;
- (void)setNodes:(NSArray<BKMacSidebarNode *> *)nodes animated:(BOOL)animated;
- (CGFloat)heightNow;
- (NSRect)frameOfPlace:(NSUInteger)index;
- (NSInteger)placeAtPoint:(NSPoint)p;
- (BKMacSidebarCardView *)cardAtPoint:(NSPoint)p;
- (BKMacSidebarCardView *)cardOf:(uint32_t)itemId;
- (void)arrange:(BOOL)animated;
@end

@interface BKMacSidebarPinsRowView : NSTableRowView
@property (nonatomic, weak) BKMacSidebarPinnedGridView *grid;
@end
@implementation BKMacSidebarPinsRowView
- (void)layout {
    [super layout];
    if (self.grid.superview == self) self.grid.frame = NSInsetRect(self.bounds, BKSidebarInset, 0.0);
}
- (void)drawSelectionInRect:(NSRect)r { (void)r; }
@end

/// The gap in the list that a dragged row leaves or falls into.
@interface BKMacSidebarSlotRowView : NSTableRowView
@property (nonatomic, readonly) BKMacSidebarSlotView *slot;
@end
@implementation BKMacSidebarSlotRowView
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _slot = [[BKMacSidebarSlotView alloc] initWithFrame:NSZeroRect];
    [self addSubview:_slot];
    self.accessibilityElement = NO;
    return self;
}
- (void)layout {
    [super layout];
    _slot.frame = NSInsetRect(self.bounds, BKSidebarInset, 1.0);
}
- (void)drawSelectionInRect:(NSRect)r { (void)r; }
@end

@interface BKMacHostedSidebarManager (Cards)
- (void)cardClicked:(BKMacSidebarNode *)node;
- (void)cardDragged:(BKMacSidebarCardView *)card from:(NSEvent *)down event:(NSEvent *)event;
- (NSMenu *)menuForNode:(BKMacSidebarNode *)node;
- (BOOL)canDrag:(BKMacSidebarNode *)node;
- (void)landNow;
@end

/// The pane's glass shows through a card.
static NSColor *bk_sidebar_card_fill(BOOL lit) { return lit ? NSColor.systemFillColor : NSColor.tertiarySystemFillColor; }

/// A symbol without a colour of its own has the ink of the words, on a card as in a row.
static NSColor *bk_sidebar_icon_ink(BKMacSidebarNode *node, BOOL filled) {
    return filled ? NSColor.whiteColor : node.hasTint ? node.tintColor : node.disabled ? NSColor.tertiaryLabelColor : NSColor.labelColor;
}

static BOOL bk_is_dark(NSAppearance *a) {
    return [[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
}

/// How the list and the cards move: fast, then settling.
static void bk_sidebar_pace(NSAnimationContext *ctx, BOOL slides) {
    ctx.duration = slides ? 0.26 : 0.0;
    ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22f :1.0f :0.36f :1.0f];
}

static BOOL bk_sidebar_works(BKMacSidebarNode *node) { return !node.picture && [node.symbol isEqualToString:@"bk.working"]; }

/// The size of a card's name, in two lines at most.
static NSSize bk_sidebar_card_name_size(NSString *name, NSFont *font, CGFloat width, BOOL *cut) {
    NSRect all = [name boundingRectWithSize:NSMakeSize(fmax(1.0, width), 1000.0) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{ NSFontAttributeName: font }];
    CGFloat two = ceil(2.0 * [name sizeWithAttributes:@{ NSFontAttributeName: font }].height);
    if (cut) *cut = all.size.height > two + 1.0;
    return NSMakeSize(ceil(fmin(all.size.width, width)), ceil(fmin(all.size.height, two)));
}

static NSImage *bk_sidebar_symbol(BKMacSidebarNode *node, CGFloat points) {
    if (node.picture) return node.picture;
    // The grid that moves is a view of its own. A picture under the pointer has a still sign
    NSString *name = [node.symbol isEqualToString:@"bk.working"] ? @"arrow.triangle.2.circlepath" : node.symbol;
    NSImage *img = name.length > 0u ? [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] : nil;
    return [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:points weight:NSFontWeightSemibold]] ?: img;
}

@implementation BKMacSidebarCardView {
    NSTrackingArea *_tracking;
    NSEvent *_down;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
    self.layer.cornerRadius = BKSidebarCardRadius;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _icon.imageScaling = NSImageScaleNone;
    _title = [NSTextField labelWithString:@""];
    // Two lines: a card is narrow for a name that a person wrote
    _title.font = [NSFont systemFontOfSize:BKSidebarCardFont weight:NSFontWeightSemibold];
    _title.lineBreakMode = NSLineBreakByWordWrapping;
    _title.cell.wraps = YES;
    _title.cell.truncatesLastVisibleLine = YES;
    _title.maximumNumberOfLines = 2;
    _count = [BKMacSidebarBadge badgeWithFont:BKSidebarCardBadgeFont];
    for (NSView *v in @[_icon, _title, _count]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        v.accessibilityElement = NO;
        if ([v isKindOfClass:NSControl.class]) ((NSControl *)v).cell.accessibilityElement = NO;
        [self addSubview:v];
    }
    [_title setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [NSLayoutConstraint activateConstraints:@[
        [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:11.0],
        [_icon.centerYAnchor constraintEqualToAnchor:self.topAnchor constant:BKSidebarCardIconMid],
        [_count.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-9.0],
        [_count.centerYAnchor constraintEqualToAnchor:_icon.centerYAnchor],
        [_count.leadingAnchor constraintGreaterThanOrEqualToAnchor:_icon.trailingAnchor constant:4.0],
        [_title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:11.0],
        [_title.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-9.0],
        [_title.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-BKSidebarCardNameEnd],
    ]];
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityButtonRole;
    return self;
}
- (BOOL)isFlipped { return YES; }
/// The name, symbol and count are controls, and would keep a click or the start of a drag for themselves.
- (NSView *)hitTest:(NSPoint)point { return !self.hidden && [super hitTest:point] ? self : nil; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (BOOL)allowsVibrancy { return YES; }
- (NSArray *)accessibilityChildren { return nil; } // the card says all of it
- (BOOL)wantsUpdateLayer { return YES; }
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc removeObserver:self];
    if (!self.window) return;
    for (NSNotificationName n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) {
        [nc addObserver:self selector:@selector(refresh) name:n object:self.window];
    }
    [self refresh];
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) return;
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect
                                               owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; self.hovered = NO; }
- (void)setHovered:(BOOL)v { if (_hovered != v) { _hovered = v; self.needsDisplay = YES; } }
- (void)setPressed:(BOOL)v { if (_pressed != v) { _pressed = v; self.needsDisplay = YES; } }
- (void)setDropTarget:(BOOL)v { if (_dropTarget != v) { _dropTarget = v; self.needsDisplay = YES; } }
- (void)setAsked:(BOOL)v { if (_asked != v) { _asked = v; self.needsDisplay = YES; } }
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
- (void)setSelected:(BOOL)v { if (_selected != v) { _selected = v; [self refresh]; } }
/// A window in the back shows its selection in grey, as a source list does.
- (BOOL)filled { return self.selected && self.window.isKeyWindow; }
/// The grid of a row, in the place of the icon. It is made for the first destination that works, and rests with the others.
- (void)showWorking:(BOOL)works filled:(BOOL)filled {
    if (works && !_pulse) {
        _pulse = [[BKPulseGridView alloc] initWithFrame:NSZeroRect];
        _pulse.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_pulse];
        [NSLayoutConstraint activateConstraints:@[
            [_pulse.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:11.0],
            [_pulse.centerYAnchor constraintEqualToAnchor:_icon.centerYAnchor],
            [_pulse.widthAnchor constraintEqualToConstant:16.0],
            [_pulse.heightAnchor constraintEqualToConstant:16.0],
        ]];
    }
    _icon.hidden = works;
    _pulse.backgroundStyle = filled ? NSBackgroundStyleEmphasized : NSBackgroundStyleNormal;
    if (_pulse && _pulse.hidden == works) _pulse.hidden = !works;
}
- (void)refresh {
    BKMacSidebarNode *n = self.node;
    BOOL filled = [self filled];
    NSString *name = n.label ?: @"", *badge = n.badge.length > 0u ? n.badge : (n.flags & BK_MSBL_IFLAG_COUNTS) != 0u ? @"0" : @"";
    if (![_title.stringValue isEqualToString:name]) _title.stringValue = name;
    if (![_count.stringValue isEqualToString:badge]) _count.stringValue = badge;
    _icon.image = bk_sidebar_symbol(n, 15.0);
    _icon.contentTintColor = bk_sidebar_icon_ink(n, filled);
    _title.textColor = filled ? NSColor.whiteColor : n.disabled ? NSColor.tertiaryLabelColor : NSColor.labelColor;
    _count.textColor = _title.textColor;
    CGFloat room = self.bounds.size.width - 20.0;
    BOOL cut = NO, works = bk_sidebar_works(n);
    if (room > 0.0) (void)bk_sidebar_card_name_size(name, _title.font, room, &cut);
    _title.preferredMaxLayoutWidth = fmax(0.0, room);
    self.toolTip = cut ? name : nil;
    [self showWorking:works filled:filled];
    self.accessibilityLabel = name;
    self.accessibilityValue = !works ? (badge.length > 0u ? badge : nil) : badge.length > 0u ? [badge stringByAppendingString:@", Working"] : @"Working";
    self.accessibilitySelected = self.selected;
    self.accessibilityEnabled = !n.disabled;
    self.needsDisplay = YES;
}
- (void)updateLayer {
    BOOL ring = self.dropTarget || (self.asked && !self.selected);
    NSColor *fill = [self filled] ? NSColor.controlAccentColor
        : self.selected ? NSColor.unemphasizedSelectedContentBackgroundColor
        : bk_sidebar_card_fill(self.hovered || self.dropTarget);
    if ([self filled] && (self.pressed || self.hovered)) fill = [fill blendedColorWithFraction:0.10 ofColor:NSColor.whiteColor] ?: fill;
    self.layer.backgroundColor = fill.CGColor;
    // The rim is what tells a card from the pane where the system asks for more contrast
    BOOL rim = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast;
    self.layer.borderWidth = ring ? 2.0 : rim ? 1.0 : 0.0;
    self.layer.borderColor = (ring ? NSColor.controlAccentColor : NSColor.separatorColor).CGColor;
    self.alphaValue = self.pressed && ![self filled] ? 0.82 : 1.0;
}
- (void)mouseDown:(NSEvent *)event {
    [self.bkManager landNow];
    if (self.node.disabled) return;
    _down = event;
    self.pressed = YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_down) return;
    NSPoint a = _down.locationInWindow, b = event.locationInWindow;
    if (hypot(a.x - b.x, a.y - b.y) < 4.0 || ![self.bkManager canDrag:self.node]) return;
    NSEvent *down = _down;
    _down = nil;
    self.pressed = self.hovered = NO;
    [self.bkManager cardDragged:self from:down event:event];
}
- (void)mouseUp:(NSEvent *)event {
    BOOL click = _down && NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
    _down = nil;
    self.pressed = NO;
    if (click) [self.bkManager cardClicked:self.node];
}
- (NSMenu *)menuForEvent:(NSEvent *)event { (void)event; return [self.bkManager menuForNode:self.node]; }
- (BOOL)accessibilityPerformPress {
    if (self.node.disabled) return NO;
    [self.bkManager cardClicked:self.node];
    return YES;
}
- (BOOL)accessibilityPerformShowMenu {
    NSMenu *menu = [self.bkManager menuForNode:self.node];
    return menu ? [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, NSMaxY(self.bounds)) inView:self] : NO;
}
@end

@implementation BKMacSidebarPinnedGridView {
    NSTextField *_heading;
    NSMutableArray<BKMacSidebarCardView *> *_cards;
    double _arrangedWidth;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _cards = [NSMutableArray array];
    _slotIndex = -1;
    _heading = [NSTextField labelWithString:@""];
    _heading.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
    _heading.textColor = NSColor.secondaryLabelColor;
    _heading.lineBreakMode = NSLineBreakByTruncatingTail;
    if (@available(macOS 26.0, *)) _heading.cell.accessibilityRole = NSAccessibilityHeadingRole;
    [self addSubview:_heading];
    _slot = [[BKMacSidebarSlotView alloc] initWithFrame:NSZeroRect];
    _slot.radius = BKSidebarCardRadius;
    _slot.hidden = YES;
    [self addSubview:_slot];
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityGroupRole;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (NSArray<BKMacSidebarCardView *> *)cards { return _cards; }
- (void)setTitle:(NSString *)title {
    _title = [title copy];
    _heading.stringValue = title ?: @"";
    self.accessibilityLabel = title;
}
- (void)setSelectedId:(uint32_t)itemId {
    _selectedId = itemId;
    for (BKMacSidebarCardView *c in _cards) c.selected = itemId != 0u && c.node.itemId == itemId;
}
/// Those that stay slide to their new places. A new one is in its place at once.
- (void)setNodes:(NSArray<BKMacSidebarNode *> *)nodes animated:(BOOL)animated {
    NSMutableArray<BKMacSidebarCardView *> *next = [NSMutableArray arrayWithCapacity:nodes.count];
    for (BKMacSidebarNode *n in nodes) {
        BKMacSidebarCardView *card = [self cardOf:n.itemId];
        if (!card) {
            card = [[BKMacSidebarCardView alloc] initWithFrame:[self frameOfPlace:next.count]];
            card.bkManager = self.bkManager;
            [self addSubview:card];
        }
        card.node = n;
        card.selected = self.selectedId != 0u && n.itemId == self.selectedId;
        [card refresh];
        [next addObject:card];
    }
    for (BKMacSidebarCardView *old in _cards) if (![next containsObject:old]) [old removeFromSuperview];
    _cards = next;
    if (!animated || self.dragging || !self.window || bk_reduce_motion_enabled()) {
        [self arrange:NO];
        return;
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        bk_sidebar_pace(ctx, YES);
        [self arrange:YES];
    }];
}
- (BKMacSidebarCardView *)cardOf:(uint32_t)itemId {
    for (BKMacSidebarCardView *c in _cards) if (c.node.itemId == itemId) return c;
    return nil;
}
- (CGFloat)top { return self.title.length > 0u ? 24.0 : 4.0; }
- (NSUInteger)places {
    NSUInteger n = _cards.count;
    if (self.draggedId != 0u && [self cardOf:self.draggedId]) n--;
    if (self.slotIndex >= 0) n++;
    return self.dragging ? MAX(n, 1u) : n;
}
- (CGFloat)heightNow {
    NSUInteger rows = ([self places] + 1u) / 2u;
    return rows == 0u ? 1.0 : [self top] + (CGFloat)rows * (BKSidebarCardHeight + BKSidebarCardGap) + 2.0;
}
- (NSRect)frameOfPlace:(NSUInteger)index {
    CGFloat w = fmax(20.0, floor((self.bounds.size.width - BKSidebarCardGap) * 0.5));
    BOOL right = (index % 2u == 1u) != (self.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft);
    return NSMakeRect(right ? self.bounds.size.width - w : 0.0, [self top] + (CGFloat)(index / 2u) * (BKSidebarCardHeight + BKSidebarCardGap), w, BKSidebarCardHeight);
}
/// The place a card dropped at `p` gets. The places stand still while the cards move, so a card that makes way can't come
/// under the pointer and go back.
- (NSInteger)placeAtPoint:(NSPoint)p {
    NSInteger most = (NSInteger)_cards.count - (self.draggedId != 0u && [self cardOf:self.draggedId] ? 1 : 0);
    NSInteger row = (NSInteger)floor((p.y - [self top] + BKSidebarCardGap * 0.5) / (BKSidebarCardHeight + BKSidebarCardGap));
    BOOL second = (p.x > NSMidX(self.bounds)) != (self.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft);
    return MIN(most, MAX(0, row) * 2 + (second ? 1 : 0));
}
- (BKMacSidebarCardView *)cardAtPoint:(NSPoint)p {
    for (BKMacSidebarCardView *c in _cards) if (!c.hidden && NSPointInRect(p, c.frame)) return c;
    return nil;
}
- (void)arrange:(BOOL)animated {
    BOOL slides = animated && !bk_reduce_motion_enabled() && self.window != nil;
    NSUInteger at = 0u;
    BOOL empty = self.slotIndex < 0 && [self places] > 0u && self.dragging && (_cards.count == 0u || (_cards.count == 1u && _cards[0].node.itemId == self.draggedId));
    NSInteger slotAt = empty ? 0 : self.slotIndex;
    for (BKMacSidebarCardView *c in _cards) {
        BOOL gone = self.draggedId != 0u && c.node.itemId == self.draggedId;
        c.hidden = gone;
        if (gone) continue;
        if ((NSInteger)at == slotAt) at++;
        NSRect f = [self frameOfPlace:at++];
        if (NSEqualRects(c.frame, f)) continue;
        if (slides) c.animator.frame = f; else c.frame = f;
    }
    BOOL shown = slotAt >= 0;
    _slot.look = empty ? BKSidebarSlotHint : BKSidebarSlotGap;
    if (shown) {
        NSRect f = [self frameOfPlace:(NSUInteger)slotAt];
        // It appears in its place and only then follows the pointer
        if (slides && !_slot.hidden) _slot.animator.frame = f; else _slot.frame = f;
    }
    _slot.hidden = !shown;
}
- (void)layout {
    [super layout];
    BOOL rtl = self.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    _heading.alignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
    _heading.frame = NSMakeRect(2.0, 4.0, fmax(0.0, self.bounds.size.width - 4.0), 15.0);
    if (fabs(_arrangedWidth - self.bounds.size.width) > 0.1) {
        _arrangedWidth = self.bounds.size.width;
        [self arrange:NO];
        for (BKMacSidebarCardView *c in _cards) [c refresh];
    }
}
@end

/// The app's button under the list, such as New List.
@interface BKMacSidebarFooterView : NSView
@property (nonatomic, readonly) NSButton *button;
@end
@implementation BKMacSidebarFooterView {
    NSBox *_line;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _line = [[NSBox alloc] initWithFrame:NSZeroRect];
    _line.boxType = NSBoxSeparator;
    _button = [NSButton buttonWithTitle:@"" target:nil action:nil];
    _button.bezelStyle = NSBezelStyleAccessoryBarAction;
    _button.showsBorderOnlyWhileMouseInside = YES;
    _button.imagePosition = NSImageLeading;
    _button.imageHugsTitle = YES;
    _button.font = [NSFont systemFontOfSize:13.0];
    _button.lineBreakMode = NSLineBreakByTruncatingTail;
    for (NSView *v in @[_line, _button]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:v];
    }
    [_button setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [NSLayoutConstraint activateConstraints:@[
        [_line.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_line.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:BKSidebarInset],
        [_line.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-BKSidebarInset],
        [_button.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:BKSidebarInset],
        [_button.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-BKSidebarInset],
        [_button.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.heightAnchor constraintEqualToConstant:42.0],
    ]];
    return self;
}
@end
