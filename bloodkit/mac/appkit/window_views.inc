// ----------------------------------------------------------------------------
// Session-Relative Clock Origin (anchored once at host startup)
// ----------------------------------------------------------------------------

static double g_session_t0 = 0.0;

// ----------------------------------------------------------------------------
// Menu Action Dispatcher
// ----------------------------------------------------------------------------

@implementation BKFlippedView
- (BOOL)isFlipped { return YES; }
@end

// What the canvas keeps for a window that nobody sees, and for its rest. See canvas/pacing.inc and windows.inc.
#include "../metal/bk_gpu_probe.h"

@class BKAxElement;

@interface BKCanvasView () {
    @public
    BOOL _hiddenWindow;       // covered, in the Dock, hidden with the app, or the display sleeps
    BOOL _unseen;             // and nothing of its sheets and popovers shows either, when that was last looked at
    BOOL _owesMemoryWarning;  // the app hears of it when the window shows again
    dispatch_source_t _restTimer;
    float _linkMaxFps;        // the cap this canvas gave its display link

    // VoiceOver. A rotor holds its results weakly, so an element lives on in the next snapshot that has its node.
    NSMutableDictionary<NSNumber *, BKAxElement *> *_axById;
    NSArray<NSAccessibilityCustomRotor *> *_axRotors; // headings, links, errors
    NSData *_axNotes;       // BkAxNote
    NSData *_axNoteItems;   // BkContextMenuItem
    NSData *_axNoteStrings;

    NSString *_drawnSelection; // what the user selected in drawn text, see `bk_canvas_selection`

    NSArray<NSURL *> *_quickLookFiles; // what the open Quick Look panel shows
    NSArray<NSNumber *> *_quickLookIds;
}
- (NSArray<NSAccessibilityCustomRotor *> *)axRotors;
- (void)noteAx:(const BkContextMenuItem *)items count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len;
- (BOOL)quickLookTakesSpace:(NSEvent *)event;
- (void)quickLookSelectionChanged;
- (void)quickLookLetGo;
- (BOOL)nobodySees;
- (void)capDisplayLinkRate;
- (void)fitDrawableToSlot:(BkWindowSlot *)slot;
- (void)shrinkDrawable;
- (void)clearHostedTypingUndo;
- (void)beginSheet;
- (BOOL)drawnTextFocused;
- (void)pushImeCmd:(uint32_t)cmd;
- (void)takeKeysForSelection;
@end

@interface BKCanvasView (Services) <NSServicesMenuRequestor> // services_and_menus.inc
- (NSString *)selectedRowsText;
@end

static NSColor *bk_effective_tint(BkWindowSlot *slot);

/// After the app wrote another text into a field: the steps of what was typed there point into the old one, and Undo would
/// throw. They are the field editor's own, never the app's.
static void bk_forget_typing(NSText *editor) {
    if (![editor isKindOfClass:[NSTextView class]]) return;
    NSTextView *view = (NSTextView *)editor;
    [view breakUndoCoalescing];
    NSUndoManager *typing = view.undoManager;
    if (typing != view.window.undoManager) [typing removeAllActions];
}

static BOOL g_displays_asleep = NO;

static BOOL bk_window_is_fullscreen(NSWindow *win) { return (win.styleMask & NSWindowStyleMaskFullScreen) != 0; }

/// Tells the app of a new backing scale, once, whichever of AppKit's callbacks brings it.
static void bk_report_scale(BkWindowSlot *slot) {
    float scale = slot->backing_scale;
    BOOL first = slot->dpi_reported < 0.5f;
    if (!first && fabsf(slot->dpi_reported - scale) < 0.001f) return;
    slot->dpi_reported = scale;
    if (first) return; // the window is still being made
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_DPI_CHANGED, .x = slot->width_pt, .y = slot->height_pt,
                                       .dx = scale, .d = (uint32_t)slot->handle});
}

// Menu items the runtime adds to the app's own, see `UI_MENU_DEST_BASE` and `UI_MENU_PALETTE` in ui_palette.blood
#define BK_MENU_DESTINATIONS 0x42000000u
#define BK_MENU_PALETTE 0x43000001u

@interface BKCanvasView (Commands)
/// The full-window page over all others is open.
- (BOOL)coverIsOpen;
/// Lets the toolbar's items over the inspector go with its edge.
- (void)toolbarFollowsInspector;
/// Whether there is a search field in the toolbar to go to, and with `act` goes there.
- (BOOL)focusToolbarSearch:(BOOL)act;
/// The user picked another sidebar row, and the app has not heard of it yet.
- (BOOL)sidebarHasNewSelection;
@end

static BOOL bk_menu_is_close(NSMenuItem *item) {
    return [item.keyEquivalent isEqualToString:@"w"] && item.keyEquivalentModifierMask == NSEventModifierFlagCommand;
}
static BOOL bk_menu_is_typing(BkWindowSlot *slot);
static BOOL bk_menu_find(BkWindowSlot *slot, NSMenuItem *item, BOOL act);
static void bk_menu_flags_apply(BkWindowSlot *slot);
static void bk_palette_toggle(BkWindowSlot *slot);
static BOOL bk_palette_close(void);
static void bk_palette_close_with(uint64_t handle);
static uint64_t bk_palette_owner(NSWindow *window);

static void bk_queue_dropped_paths(BkWindowSlot *slot, NSArray<NSString *> *paths, uint32_t destination);

// QuickLookUI is not linked, so these stand for the parts of QLPreviewPanel that are used
@protocol BKQuickLookPanel <NSObject>
@property (assign) id dataSource;
@property (assign) id delegate;
@property (readonly) id currentController;
@property (readonly, getter=isVisible) BOOL visible;
- (void)updateController;
- (void)reloadData;
- (void)makeKeyAndOrderFront:(id)sender;
- (void)orderOut:(id)sender;
@end
@protocol BKQuickLookPanels <NSObject>
+ (id<BKQuickLookPanel>)sharedPreviewPanel;
+ (BOOL)sharedPreviewPanelExists;
@end
static Class bk_quick_look_class(BOOL load);
static id<BKQuickLookPanel> bk_quick_look_open_panel(void);

@interface BKMenuTarget : NSObject
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, assign) BOOL preferKeyWindow;
- (void)onMenuItem:(NSMenuItem *)sender;
@end

@implementation BKMenuTarget
/// The window a menu item acts on.
- (BkWindowSlot *)slot {
    BkWindowSlot *slot = NULL;
    if (self.preferKeyWindow) {
        NSWindow *kw = [NSApp keyWindow];
        while (kw.sheetParent) kw = kw.sheetParent;
        if ([kw isKindOfClass:[BKWindow class]]) {
            slot = bk_slot_get(((BKWindow *)kw).bkHandle);
        } else if (kw) {
            slot = bk_slot_get(bk_palette_owner(kw));
        }
    }
    if (!slot) slot = bk_slot_get(self.bkHandle);
    return slot ?: bk_app_slot();
}
- (void)onMenuItem:(NSMenuItem *)sender {
    BkWindowSlot *slot = [self slot];
    if ((uint32_t)sender.tag == BK_MENU_PALETTE) { bk_palette_toggle(slot); return; }
    // Cmd+W closes the window in front, and the palette is one
    if (bk_palette_close() && bk_menu_is_close(sender)) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_MENU_ACTION;
    ev.a = (uint32_t)sender.tag;
    bk_slot_push_event(slot, ev);
    [slot->canvas requestDisplayLinkWake:YES];
}
/// Edit > Find > Find…: the find bar of the text being edited, or else the toolbar's search field.
- (void)performTextFinderAction:(NSMenuItem *)sender { (void)bk_menu_find([self slot], sender, YES); }

/// An item the app turned off stays off, and Close (Cmd+W) is off while its window has a sheet, as in AppKit. An item whose
/// key has no Cmd is off while the user types: AppKit asks the menus first, and "j" or ^A would never get to the text.
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    BkWindowSlot *slot = [self slot];
    if (item.action == @selector(performTextFinderAction:)) return bk_menu_find(slot, item, NO);
    if ([item.representedObject isEqual:@NO]) return NO;
    BOOL sheet = slot && slot->window.attachedSheet != nil;
    if (bk_menu_is_close(item)) return !sheet;
    uint32_t kind = (uint32_t)item.tag & 0xFF000000u;
    if (kind == BK_MENU_DESTINATIONS || kind == (BK_MENU_PALETTE & 0xFF000000u)) return slot && !sheet && ![slot->canvas coverIsOpen];
    if (item.keyEquivalent.length == 0 || (item.keyEquivalentModifierMask & NSEventModifierFlagCommand) != 0) return YES;
    unichar key = [item.keyEquivalent characterAtIndex:0];
    if (key >= NSF1FunctionKey && key <= NSF35FunctionKey) return YES;
    // Chosen with the mouse, it takes nothing from the text
    NSEventType now = NSApp.currentEvent.type;
    if (now == NSEventTypeLeftMouseDown || now == NSEventTypeLeftMouseUp || now == NSEventTypeLeftMouseDragged) return YES;
    return !bk_menu_is_typing(slot);
}
@end

static BKMenuTarget *g_menu_target = nil;
static BKMenuTarget *g_ctxmenu_target = nil;
static NSMenu *g_ctxmenu = nil;        // the open context menu
static uint64_t g_ctxmenu_window = 0;  // and the window it belongs to
static BKMenuTarget *g_status_target = nil;

// ----------------------------------------------------------------------------
// Per-Region Behind-Window NSGlassEffectView / NSVisualEffectView Host
// (Rune-inspired: flipped, hitTest->nil, parked with hidden=YES: at alphaValue=0 alone it would go on sampling the desktop)
// ----------------------------------------------------------------------------

@interface BKGlassPoolEntry : NSObject
@property (nonatomic, strong) NSView *view;
@property (nonatomic, assign) uint32_t regionId;
@property (nonatomic, assign) uint32_t style;
@property (nonatomic, assign) uint32_t prefs; // bk_glass_prefs() when the view was made
@property (nonatomic, assign) CGRect lastFrame;
@property (nonatomic, assign) float lastRadius;
@property (nonatomic, assign) float lastAlpha;
@property (nonatomic, assign) BOOL usedThisFrame;
@end

@implementation BKGlassPoolEntry
@end

@implementation BKMaterialHostView
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)isAccessibilityElement { return NO; }
@end

/// The accessibility settings that decide what kind of view stands in for glass: bit 0 Reduce Transparency, bit 1 Increase
/// Contrast. Someone can turn them on while the glass is on screen.
static uint32_t bk_glass_prefs(void) {
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    return (ws.accessibilityDisplayShouldReduceTransparency ? 1u : 0u) | (ws.accessibilityDisplayShouldIncreaseContrast ? 2u : 0u);
}

/// What stands in for glass with those settings: opaque, with a hairline so that its edges don't get lost.
@interface BKMacSolidGlassView : NSView
@end
@implementation BKMacSolidGlassView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    self.layer.borderColor = NSColor.separatorColor.CGColor;
    self.layer.borderWidth = 0.5;
}
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; self.needsDisplay = YES; }
@end

/// Pre-macOS 26 NSVisualEffectView material mapping for the four glass styles
/// (0=Regular, 1=Clear, 2=Sidebar, 3=HUD). Regular/Clear never map to dark HUD.
NSVisualEffectMaterial bk_r2_mac_glass_fallback_material(uint32_t style) {
    if (style == 2) return NSVisualEffectMaterialSidebar;
    if (style == 3) return NSVisualEffectMaterialHUDWindow;
    return NSVisualEffectMaterialUnderWindowBackground;
}

static NSView *bk_make_glass_subview_with_prefs(uint32_t style, uint32_t prefs) {
    if (prefs != 0u) {
        NSView *solid = [[BKMacSolidGlassView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
        solid.wantsLayer = YES;
        [solid updateLayer];
        solid.alphaValue = 0.0;
        solid.hidden = YES;
        return solid;
    }
    NSView *v = nil;
    if (style == 0 || style == 1) {
        Class glassCls = NSClassFromString(@"NSGlassEffectView");
        if (glassCls) {
            v = [[glassCls alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
            v.wantsLayer = YES;
            @try {
                [v setValue:@(style == 1 ? 1 : 0) forKey:@"style"];
            } @catch (NSException *ex) {
                (void)ex;
            }
        }
    }
    if (!v) {
        NSVisualEffectView *ve = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
        ve.wantsLayer = YES;
        ve.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        ve.state = NSVisualEffectStateFollowsWindowActiveState;
        ve.material = bk_r2_mac_glass_fallback_material(style);
        v = ve;
    }
    // Parked until a frame gives it a place and an alpha
    v.alphaValue = 0.0;
    v.hidden = YES;
    return v;
}

NSView *bk_make_glass_subview(uint32_t style) {
    return bk_make_glass_subview_with_prefs(style, bk_glass_prefs());
}

NSView *bk_r2_make_glass_subview_for_test(uint32_t style, uint32_t reduceTransparency) {
    return bk_make_glass_subview_with_prefs(style, reduceTransparency != 0u ? 1u : 0u);
}

static void bk_apply_glass_radius(NSView *v, float radius_pt) {
    Class glassCls = NSClassFromString(@"NSGlassEffectView");
    if (glassCls && [v isKindOfClass:glassCls]) {
        @try {
            [v setValue:@(radius_pt) forKey:@"cornerRadius"];
            return;
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
    if (v.layer) {
        v.layer.cornerRadius = radius_pt;
        v.layer.cornerCurve = kCACornerCurveContinuous;
        v.layer.masksToBounds = YES;
    }
}

// ----------------------------------------------------------------------------
// Lazy VoiceOver NSAccessibility Element
// ----------------------------------------------------------------------------

static NSAccessibilityRole bk_ax_role(uint32_t r) {
    switch (r) {
        case 1: return NSAccessibilityButtonRole;
        case 2: return NSAccessibilityCheckBoxRole;
        case 3: return NSAccessibilityCheckBoxRole;
        case 4: return NSAccessibilityRadioButtonRole;
        case 5: return NSAccessibilitySliderRole;
        case 6: return NSAccessibilityTextFieldRole;
        case 7: return NSAccessibilityTextAreaRole;
        case 8: return NSAccessibilityRadioButtonRole;
        case 9: return NSAccessibilityPopUpButtonRole;
        case 10: return NSAccessibilityIncrementorRole;
        case 11: return NSAccessibilityProgressIndicatorRole;
        case 12: return NSAccessibilityListRole;
        case 13: return NSAccessibilityStaticTextRole;
        case 14: return NSAccessibilityToolbarRole;
        case 15: return NSAccessibilityRowRole;
        case 17: return NSAccessibilityLinkRole;
        case 16: return @"AXHeading"; // as SwiftUI's section headers. NSAccessibilityHeadingRole needs macOS 26
        default: return NSAccessibilityGroupRole;
    }
}

@interface BKAxElement : NSAccessibilityElement
@property (nonatomic, weak) BKCanvasView *canvas;
@property (nonatomic, assign) CGRect rectPt;
@property (nonatomic, copy) NSString *bkLabel;
@property (nonatomic, copy) NSString *bkValue;
@property (nonatomic, assign) uint32_t bkId;
@property (nonatomic, assign) uint32_t bkRole;
@property (nonatomic, assign) uint32_t bkFlags;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) uint32_t bkKinds; // BK_AX_NOTE_*
@property (nonatomic, copy) NSArray<NSAccessibilityCustomAction *> *bkCustomActions;
@end

@implementation BKAxElement
- (NSAccessibilityRole)accessibilityRole { return bk_ax_role((self.bkKinds & BK_AX_NOTE_LINK) != 0u ? 17u : self.bkRole); }
- (NSArray<NSAccessibilityCustomRotor *> *)accessibilityCustomRotors { return [self.canvas axRotors] ?: @[]; }
- (NSString *)accessibilityLabel { return self.bkLabel; }
- (id)accessibilityValue { return self.bkValue.length > 0 ? self.bkValue : nil; }
- (BOOL)isAccessibilityEnabled { return (self.bkFlags & 1u) == 0; }
- (BOOL)isAccessibilitySelected { return (self.bkFlags & 2u) != 0; }
- (BOOL)isAccessibilityFocused { return (self.bkFlags & 4u) != 0; }
- (NSRect)accessibilityFrame {
    BKCanvasView *cv = self.canvas;
    if (!cv || !cv.window) return NSZeroRect;
    NSRect inWin = [cv convertRect:self.rectPt toView:nil];
    return [cv.window convertRectToScreen:inWin];
}
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (selector == @selector(accessibilityPerformIncrement) ||
        selector == @selector(accessibilityPerformDecrement)) {
        // Only enabled sliders (5) and steppers (10) expose AXIncrement / AXDecrement
        return (self.bkFlags & 1u) == 0 && (self.bkRole == 5u || self.bkRole == 10u);
    }
    if (selector == @selector(accessibilityPerformShowMenu)) return (self.bkFlags & BK_AX_FLAG_HAS_MENU) != 0 && (self.bkFlags & 1u) == 0;
    if (selector == @selector(accessibilityPerformPress)) {
        // Static text (13), headings (16), text inputs (6/7), progress (11), toolbars (14), and disabled nodes must not offer AXPress
        if ((self.bkFlags & 1u) != 0) return NO;
        if (self.bkRole == 13u || self.bkRole == 16u || self.bkRole == 6u || self.bkRole == 7u ||
            self.bkRole == 11u || self.bkRole == 14u) return NO;
        return YES;
    }
    return [super isAccessibilitySelectorAllowed:selector];
}
- (BOOL)accessibilityPerformPress {
    if (![self isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)]) return NO;
    BKCanvasView *cv = self.canvas;
    if (!cv || (self.bkFlags & 1u) != 0) return NO;
    BkWindowSlot *slot = bk_slot_get(cv.bkHandle);
    if (!slot) return NO;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_PRESS;
    ev.a = self.bkId;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    [cv requestDisplayLinkWake:YES];
    return YES;
}
- (BOOL)accessibilityPerformShowMenu {
    if (![self isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)]) return NO;
    BKCanvasView *cv = self.canvas;
    BkWindowSlot *slot = cv ? bk_slot_get(cv.bkHandle) : NULL;
    if (!slot) return NO;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_SHOW_MENU;
    ev.a = self.bkId;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    [cv requestDisplayLinkWake:YES];
    return YES;
}
- (BOOL)accessibilityPerformIncrement {
    if (![self isAccessibilitySelectorAllowed:@selector(accessibilityPerformIncrement)]) return NO;
    BKCanvasView *cv = self.canvas;
    if (!cv || (self.bkFlags & 1u) != 0) return NO;
    BkWindowSlot *slot = bk_slot_get(cv.bkHandle);
    if (!slot) return NO;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_INCREMENT;
    ev.a = self.bkId;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    [cv requestDisplayLinkWake:YES];
    return YES;
}
- (BOOL)accessibilityPerformDecrement {
    if (![self isAccessibilitySelectorAllowed:@selector(accessibilityPerformDecrement)]) return NO;
    BKCanvasView *cv = self.canvas;
    if (!cv || (self.bkFlags & 1u) != 0) return NO;
    BkWindowSlot *slot = bk_slot_get(cv.bkHandle);
    if (!slot) return NO;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_DECREMENT;
    ev.a = self.bkId;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    [cv requestDisplayLinkWake:YES];
    return YES;
}
- (NSArray<NSAccessibilityCustomAction *> *)accessibilityCustomActions {
    return self.bkCustomActions.count > 0 ? self.bkCustomActions : [super accessibilityCustomActions];
}
@end

// ----------------------------------------------------------------------------
// BKWindow (Frameless Full-Size Unified Titlebar + Top-Strip Event Forwarding)
// ----------------------------------------------------------------------------

static BOOL bk_is_tab(NSEvent *event) { return event.type == NSEventTypeKeyDown && event.keyCode == 48; }

// Non-activating HUD / floating utility panel: never activates the app or makes itself main.
// Clicking it over another app leaves NSApp.isActive == NO and the existing key window untouched.
@interface BKPanel : NSPanel
@property (nonatomic, assign) uint64_t bkHandle;
@end
@implementation BKPanel
- (BOOL)canBecomeMainWindow { return NO; }
@end

@implementation BKWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }

// AppKit tells nobody of a window that comes back under others, and its sheet may wait for it.
- (void)orderFront:(id)sender {
    [super orderFront:sender];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) [slot->canvas beginSheet];
}

- (void)selectKeyViewPrecedingView:(NSView *)view {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    NSView *before = slot ? [slot->canvas keyViewBefore:view] : nil;
    if (!before) { [super selectKeyViewPrecedingView:view]; return; }
    self.bkGoesBack = YES;
    [self makeFirstResponder:before];
    self.bkGoesBack = NO;
}
/// Escape that nothing in the window took, such as with the keyboard in the sidebar: the page is asked what it closes.
- (void)cancelOperation:(id)sender {
    (void)sender;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && !self.attachedSheet) [slot->canvas pushImeCmd:BK_IME_CMD_ESCAPE];
}
- (NSSelectionDirection)keyViewSelectionDirection { return self.bkGoesBack ? NSSelectingPrevious : super.keyViewSelectionDirection; }

// The focus is on the canvas, which lies on top of the split view, or in the toolbar's search field: neither is inside
// the split view. So the window names its controller as the one that shows and hides panes. AppKit then calls the button
// and the menu item after what they do: Hide Sidebar while it is open.
- (id)supplementalTargetForAction:(SEL)action sender:(id)sender {
    if (action == @selector(toggleSidebar:) || action == @selector(toggleInspector:)) {
        NSViewController *split = self.contentViewController.childViewControllers.firstObject;
        // A split view controller without an inspector says that it doesn't respond to toggleInspector:, and AppKit throws for a
        // target that doesn't, as when a sheet closes onto a page without one.
        if ([split isKindOfClass:NSSplitViewController.class] && [split respondsToSelector:action]) return split;
    }
    return [super supplementalTargetForAction:action sender:sender];
}

- (void)sendEvent:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && bk_is_tab(event)) [slot->canvas linkKeyViews];
    [super sendEvent:event];
    slot = bk_slot_get(self.bkHandle);
    if (slot && bk_is_tab(event)) [slot->canvas revealControlWithKeys];
}
@end
