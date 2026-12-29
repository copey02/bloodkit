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

@interface BKCanvasView () {
    @public
    BOOL _hiddenWindow;       // covered, in the Dock, hidden with the app, or the display sleeps
    BOOL _unseen;             // and nothing of its sheets and popovers shows either, when that was last looked at
    BOOL _owesMemoryWarning;  // the app hears of it when the window shows again
    dispatch_source_t _restTimer;
    float _linkMaxFps;        // the cap this canvas gave its display link
}
- (BOOL)nobodySees;
- (void)capDisplayLinkRate;
- (void)clearHostedTypingUndo;
- (void)beginSheet;
- (BOOL)drawnTextFocused;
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
        }
    }
    if (!slot) slot = bk_slot_get(self.bkHandle);
    return slot ?: bk_app_slot();
}
- (void)onMenuItem:(NSMenuItem *)sender {
    BkWindowSlot *slot = [self slot];
    BkEvent ev = {0};
    ev.kind = BK_EV_MENU_ACTION;
    ev.a = (uint32_t)sender.tag;
    bk_slot_push_event(slot, ev);
    [slot->canvas requestDisplayLinkWake:YES];
}
/// An item the app turned off stays off, and Close (Cmd+W) is off while its window has a sheet, as in AppKit.
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if ([item.representedObject isEqual:@NO]) return NO;
    BOOL isClose = [item.keyEquivalent isEqualToString:@"w"] && item.keyEquivalentModifierMask == NSEventModifierFlagCommand;
    BkWindowSlot *slot = isClose ? [self slot] : NULL;
    return !(slot && slot->window.attachedSheet);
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

/// Pre-macOS 26 NSVisualEffectView material mapping for the four glass styles
/// (0=Regular, 1=Clear, 2=Sidebar, 3=HUD). Regular/Clear never map to dark HUD.
NSVisualEffectMaterial bk_r2_mac_glass_fallback_material(uint32_t style) {
    if (style == 2) return NSVisualEffectMaterialSidebar;
    if (style == 3) return NSVisualEffectMaterialHUDWindow;
    return NSVisualEffectMaterialUnderWindowBackground;
}

static NSView *bk_make_glass_subview_with_rt(uint32_t style, BOOL reduceTransparency) {
    // Reduce Transparency (and Increase Contrast mirroring it on macOS 26/27): use an opaque
    // solid fallback with a hairline boundary so window edges never collapse.
    if (reduceTransparency) {
        NSView *solid = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
        solid.wantsLayer = YES;
        solid.layer.backgroundColor = [NSColor windowBackgroundColor].CGColor;
        solid.layer.borderColor = [NSColor separatorColor].CGColor;
        solid.layer.borderWidth = 0.5;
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
    return bk_make_glass_subview_with_rt(style, [NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceTransparency ? YES : NO);
}

NSView *bk_r2_make_glass_subview_for_test(uint32_t style, uint32_t reduceTransparency) {
    return bk_make_glass_subview_with_rt(style, reduceTransparency != 0u);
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
@property (nonatomic, copy) NSArray<NSAccessibilityCustomAction *> *bkCustomActions;
@end

@implementation BKAxElement
- (NSAccessibilityRole)accessibilityRole { return bk_ax_role(self.bkRole); }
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
- (NSSelectionDirection)keyViewSelectionDirection { return self.bkGoesBack ? NSSelectingPrevious : super.keyViewSelectionDirection; }

// The focus is on the canvas, which lies on top of the split view, or in the toolbar's search field: neither is inside
// the split view. So the window names its controller as the one that shows and hides panes. AppKit then calls the button
// and the menu item after what they do: Hide Sidebar while it is open.
- (id)supplementalTargetForAction:(SEL)action sender:(id)sender {
    if (action == @selector(toggleSidebar:) || action == @selector(toggleInspector:)) {
        NSViewController *split = self.contentViewController.childViewControllers.firstObject;
        if ([split isKindOfClass:NSSplitViewController.class]) return split;
    }
    return [super supplementalTargetForAction:action sender:sender];
}

- (void)sendEvent:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && bk_is_tab(event)) [slot->canvas linkKeyViews];
    if (event.type == NSEventTypeLeftMouseDown) {
        NSView *cv = self.contentView;
        if (cv) {
            NSPoint pt = [cv convertPoint:event.locationInWindow fromView:nil];
            // Let native traffic lights handle their own clicks; forward rest of top strip to canvas
            NSButton *closeBtn = [self standardWindowButton:NSWindowCloseButton];
            NSButton *zoomBtn = [self standardWindowButton:NSWindowZoomButton];
            if (pt.y < 44.0 && closeBtn && zoomBtn) {
                NSRect cr = [cv convertRect:closeBtn.bounds fromView:closeBtn];
                NSRect zr = [cv convertRect:zoomBtn.bounds fromView:zoomBtn];
                NSRect stoplights = NSUnionRect(cr, zr);
                stoplights = NSInsetRect(stoplights, -4.0, -4.0);
                if (!NSPointInRect(pt, stoplights) && event.clickCount == 1) {
                    // Still allow double-click on empty titlebar or direct canvas handling
                }
            }
        }
    }
    [super sendEvent:event];
    slot = bk_slot_get(self.bkHandle);
    if (slot && bk_is_tab(event)) [slot->canvas revealControlWithKeys];
}
@end
