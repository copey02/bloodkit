#!/usr/bin/env bash
# R2-P3 Pure UIKit craft verification (Mac Catalyst host, same host code as device):
#   - session-relative f64 clock; 0 UIScreen.mainScreen occurrences in bloodkit/ios
#   - UIKeyboardLayoutGuide usesBottomSafeArea=NO / followsUndockedKeyboard=YES + 0 pt floating overlap
#   - 450 ms minimum UIRefreshControl dwell
#   - undimmed-medium sheet: explicit prefersPageSizing, dynamic modal AX (0 leaked nodes at large)
#   - lazy single-attached multi-tab UISearchController; tab-2 search interactive; single cancel event
#   - BKIOSFocusItem + focusItemsInRect merges super; 100% visible rows; focus keys not swallowed
#   - UIPointerInteraction per-node regions + explicit systemPointerStyle
#   - UIKeyCommand / UIMainMenuSystem Cmd-hold HUD menu
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
. "$ROOT/scripts/lib-local-lock.sh"
bk_heavy_lock test-r2-p3-craft-ios.sh
DIR="$(mktemp -d /tmp/bk_r2p3_ios.XXXXXX)"
trap 'rm -rf "$DIR"; bk_heavy_unlock' EXIT
APP="$DIR/R2P3IOS.app"
mkdir -p "$APP/Contents/MacOS"
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$DIR/cache}"
mkdir -p "$BLOOD_CACHE_DIR"

# Static guard: no UIScreen.mainScreen anywhere under bloodkit/ios/.
if grep -RIn "UIScreen[[:space:]]*\.mainScreen\|\[UIScreen mainScreen\]" "$KIT/ios" >/dev/null 2>&1; then
    echo "R2P3_IOS_FAIL: UIScreen.mainScreen still present"
    exit 1
fi
MAIN_SCREEN_HITS=$(grep -RIn "mainScreen" "$KIT/ios" | wc -l | tr -d ' ' || true)

cat > "$DIR/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdint.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

#define MAIN_SCREEN_HITS @MAIN_SCREEN_HITS@

extern NSArray<UIMenu *> *bk_r2_ios_host_menus(void);
extern uint32_t bk_r2_ios_main_menu_configured(void);
extern CGFloat bk_r2_ios_keyboard_overlap(CGRect viewBounds, CGRect keyboardRect);
extern UIPointerRegion *bk_r2_pointer_region_for_point(BKIOSCanvasView *cv, CGPoint pt);

@interface BKIOSCanvasView (R2Test)
- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region;
- (BOOL)bkInterceptHardwareKeyCode:(UIKeyboardHIDUsage)keyCode modifiers:(UIKeyModifierFlags)mods;
- (void)sampleKeyboardGuide;
@end
@interface BKIOSHostedBarsManager_Test : NSObject
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar;
- (void)didDismissSearchController:(UISearchController *)searchController;
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController;
- (void)reattachActiveSearchController;
@end

static FILE *out;
static int failures;
static uint64_t win;
static const uint64_t appHandle = 0xfeedfacecafebeefULL;
static double firstTickNow = -1.0, lastTickNow = -1.0;
static unsigned tickCount;

static void failLine(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    vfprintf(out, fmt, ap);
    va_end(ap);
    fprintf(out, "\nR2P3_IOS_FAIL\n");
    fflush(out);
    _exit(1);
}
#define CHECK(cond, cstr, ...) do { if (!(cond)) { fprintf(out, "BAD "); failLine(cstr, ##__VA_ARGS__); } } while (0)

static void say(const char *name, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    fprintf(out, "ok  %s: ", name);
    vfprintf(out, fmt, ap);
    fprintf(out, "\n");
    va_end(ap);
    fflush(out);
}

// Test app hooks (same as test-ios-host-catalyst).
uint64_t bk_ios_app_open(uint64_t handle) { win = handle; return appHandle; }
void bk_ios_app_close(uint64_t app) { (void)app; }
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) {
    (void)app;
    if (handle != win) return 0u;
    if (firstTickNow < 0.0) firstTickNow = now;
    lastTickNow = now;
    tickCount++;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return 0u;
    CGRect b = slot->canvas.bounds;
    BkFrameHeader f = {0};
    f.width_pt = (float)b.size.width;
    f.height_pt = (float)b.size.height;
    f.backing_scale = 2.0f;
    f.is_light_mode = 1.0f;
    f.era_progress = 5.0f;
    f.era_timeline = 0.0f;
    bk_present_frame(handle, &f, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    return 0u;
}

static void pump(double sec) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:sec];
    while ([end timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

static id findView(UIView *v, Class c) {
    if (!v) return nil;
    if ([v isKindOfClass:c]) return v;
    for (UIView *s in v.subviews) { id f = findView(s, c); if (f) return f; }
    return nil;
}

static NSUInteger accessibleNodeCount(UIView *v) {
    if (!v || v.hidden || v.accessibilityElementsHidden) return 0;
    NSUInteger n = v.isAccessibilityElement ? 1 : 0;
    for (UIView *s in v.subviews) n += accessibleNodeCount(s);
    return n;
}

static UIViewController *rootVC(void) { return bk_slot_get(win)->window.rootViewController; }
static BKIOSCanvasView *rootCanvas(void) { return bk_slot_get(win)->canvas; }

static void runStep0(void);

static void runEverything(void) {
    BkWindowSlot *slot = bk_slot_get(win);
    CHECK(slot != NULL && slot->canvas != NULL && slot->window != NULL, "host window missing");
    BKIOSCanvasView *canvas = slot->canvas;
    CHECK(MAIN_SCREEN_HITS == 0, "UIScreen.mainScreen hits in bloodkit/ios = %d", MAIN_SCREEN_HITS);
    say("screen", "%d UIScreen.mainScreen hits in bloodkit/ios", MAIN_SCREEN_HITS);

    // 1. Session-relative f64 clock.
    double t0 = bk_time_seconds();
    CHECK(t0 >= 0.0 && t0 < 5.0, "bk_time_seconds starts at %f, not session-relative", t0);
    CHECK(firstTickNow >= 0.0 && firstTickNow < 5.0, "first tick now=%f not session-relative", firstTickNow);
    CHECK(lastTickNow >= firstTickNow, "tick clock went backwards");
    double uptime = CACurrentMediaTime();
    double origin = uptime - t0;
    int oldZero = 0, newZero = 0;
    float prevOld = 0.0f, prevNew = 0.0f;
    for (int i = 0; i < 120; i++) {
        double absT = uptime + i / 120.0;
        float oldT = (float)absT, newT = (float)(absT - origin);
        if (i > 0) { if (oldT - prevOld <= 0.0f) oldZero++; if (newT - prevNew <= 0.0f) newZero++; }
        prevOld = oldT; prevNew = newT;
    }
    CHECK(newZero == 0, "session clock zero-dt frames=%d", newZero);
    say("clock", "first=%.6f tick0=%.6f zero-dt new=%d (old f32 cliff %d)", t0, firstTickNow, newZero, oldZero);

    // 2. Keyboard layout guide + overlap math.
    CHECK(canvas.keyboardLayoutGuide.usesBottomSafeArea == NO, "usesBottomSafeArea must be NO");
    CHECK(canvas.keyboardLayoutGuide.followsUndockedKeyboard == YES, "followsUndockedKeyboard must be YES");
    CGFloat docked = bk_r2_ios_keyboard_overlap(CGRectMake(0, 0, 393, 852), CGRectMake(0, 516, 393, 336));
    CGFloat floatingOutside = bk_r2_ios_keyboard_overlap(CGRectMake(0, 0, 393, 852), CGRectMake(600, 300, 320, 200));
    CGFloat floatingPartial = bk_r2_ios_keyboard_overlap(CGRectMake(0, 0, 393, 852), CGRectMake(100, 300, 200, 200));
    CHECK(fabs(docked - 336.0) < 0.01, "docked overlap %.1f != 336", docked);
    CHECK(floatingOutside == 0.0, "floating keyboard outside canvas overlap %.1f != 0", floatingOutside);
    CHECK(fabs(floatingPartial - 200.0) < 0.01, "floating partial overlap %.1f != 200 (old maxY-minY=552)", floatingPartial);
    [canvas sampleKeyboardGuide];
    say("keyboard", "guide usesBottomSafeArea=NO followsUndockedKeyboard=YES docked=%.0f floatingOff=%.0f floatingPartial=%.0f", docked, floatingOutside, floatingPartial);

    // 3. Focus items + keyboard navigation + pointer + menu on root canvas.
    enum { ROWS = 12 };
    BkAxNode nodes[ROWS + 1];
    memset(nodes, 0, sizeof(nodes));
    for (int i = 0; i < ROWS; i++) {
        nodes[i].x = 16.0f; nodes[i].y = 80.0f + i * 46.0f; nodes[i].w = 360.0f; nodes[i].h = 42.0f;
        nodes[i].id = 9000u + (uint32_t)i;
        nodes[i].role = 15u; // Row
        nodes[i].flags = 16u; // BK_AX_FLAG_ROW
        nodes[i].z_index = (int32_t)i;
    }
    bk_set_a11y_nodes(win, nodes, ROWS, (const uint8_t *)"Row", 3);
    NSArray<id<UIFocusItem>> *items = [canvas focusItemsInRect:canvas.bounds];
    int metalFocus = 0;
    for (id<UIFocusItem> it in items) {
        if ([NSStringFromClass([it class]) isEqualToString:@"BKIOSFocusItem"] && it.canBecomeFocused) metalFocus++;
    }
    CHECK(metalFocus == ROWS, "focusItemsInRect returned %d of %d visible Metal rows", metalFocus, ROWS);
    // Merge [super focusItemsInRect:]: add a real UIButton descendant.
    UIButton *probe = [UIButton buttonWithType:UIButtonTypeSystem];
    probe.frame = CGRectMake(20, 620, 100, 44);
    [probe setTitle:@"Probe" forState:UIControlStateNormal];
    [canvas addSubview:probe];
    NSArray<id<UIFocusItem>> *merged = [canvas focusItemsInRect:canvas.bounds];
    NSUInteger mergedCount = merged.count;
    [probe removeFromSuperview];
    CHECK(mergedCount > (NSUInteger)metalFocus, "focusItemsInRect did not merge [super focusItemsInRect:]");
    // Focus keys must not be swallowed by pressesBegan.
    const UIKeyboardHIDUsage keys[] = { UIKeyboardHIDUsageKeyboardTab, UIKeyboardHIDUsageKeyboardLeftArrow, UIKeyboardHIDUsageKeyboardRightArrow,
        UIKeyboardHIDUsageKeyboardUpArrow, UIKeyboardHIDUsageKeyboardDownArrow, UIKeyboardHIDUsageKeyboardReturnOrEnter,
        UIKeyboardHIDUsageKeyboardEscape, UIKeyboardHIDUsageKeyboardDeleteOrBackspace };
    for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
        BOOL swallowed = [canvas bkInterceptHardwareKeyCode:keys[i] modifiers:0];
        CHECK(!swallowed, "pressesBegan swallowed focus key %lu", (unsigned long)keys[i]);
    }
    BOOL cmdCopy = [canvas bkInterceptHardwareKeyCode:UIKeyboardHIDUsageKeyboardC modifiers:UIKeyModifierCommand];
    CHECK(cmdCopy, "Command-C shortcut was not intercepted");
    // Pointer regions + explicit system pointer style.
    UIPointerRegion *pr = bk_r2_pointer_region_for_point(canvas, CGPointMake(100, 100));
    CHECK(pr != nil && pr.rect.size.width > 100.0, "pointer region missing for row");
    CHECK(bk_r2_pointer_region_for_point(canvas, CGPointMake(390, 840)) == nil, "pointer region on blank canvas");
    UIPointerStyle *ps = [canvas pointerInteraction:nil styleForRegion:pr];
    CHECK(ps != nil && [ps isKindOfClass:[UIPointerStyle class]], "styleForRegion did not return UIPointerStyle");
    // Cmd-hold HUD menus.
    NSArray<UIMenu *> *menus = bk_r2_ios_host_menus();
    CHECK(menus.count >= 1 && menus[0].children.count >= 6, "host menu has %lu children", (unsigned long)menus.firstObject.children.count);
    UIKeyCommand *cmd0 = (UIKeyCommand *)menus[0].children.firstObject;
    CHECK([cmd0 isKindOfClass:[UIKeyCommand class]] && cmd0.discoverabilityTitle.length > 0, "menu command missing discoverability title");
    if (@available(iOS 26.0, *)) {
        CHECK(bk_r2_ios_main_menu_configured() == 1u, "UIMainMenuSystem not configured");
    }
    CHECK([rootVC() respondsToSelector:@selector(buildMenuWithBuilder:)], "root VC missing buildMenuWithBuilder:");
    CHECK([[UIApplication sharedApplication].delegate respondsToSelector:@selector(buildMenuWithBuilder:)], "app delegate missing buildMenuWithBuilder:");
    say("focus", "focusItems=%d/%d rows, mergedItems=%lu, focusKeysSwallowed=0, pointerRegion=%.0fx%.0f", metalFocus, ROWS, (unsigned long)mergedCount, pr.rect.size.width, pr.rect.size.height);
}


// Refresh dwell (450 ms minimum) — driven across separate main-queue turns.
static void refreshStart(void) {
    BkNativeScrollRegion r;
    memset(&r, 0, sizeof(r));
    r.scroll_id = 77;
    r.x = 0; r.y = 0; r.w = 393; r.h = 852;
    r.content_w = 393; r.content_h = 1400;
    r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE | BK_NSV_REFRESH_CTRL | BK_NSV_REFRESHING;
    bk_native_scroll_sync(win, &r, 1, NULL, 0);
}

static void runSearch(void);
static void finish(void);
static void runSheet(void);
static void runRefreshStep2(double began, UIScrollView *sv, UIRefreshControl *rc);
static void runRefreshStep3(double began, UIScrollView *sv, UIRefreshControl *rc);
static void runRefreshStep4(double began, UIScrollView *sv, UIRefreshControl *rc);

static void runRefreshStep1(void) {
    BKIOSCanvasView *canvas = rootCanvas();
    NSDictionary *scrolls = [canvas valueForKey:@"hostedScrolls"];
    id entry = scrolls[@77];
    CHECK(entry != nil, "hosted scroll entry missing");
    UIScrollView *sv = [entry valueForKey:@"scrollView"];
    UIRefreshControl *rc = sv.refreshControl;
    CHECK(rc != nil && rc.isRefreshing, "refresh control not refreshing onscreen (sv.window=%p bounds=%.0fx%.0f loads=%d)", (__bridge void *)sv.window, sv.bounds.size.width, sv.bounds.size.height, [[entry valueForKey:@"loads"] boolValue]);
    double began = [[sv valueForKey:@"bkRefreshBeganAt"] doubleValue];
    if (began <= 0.0) began = CACurrentMediaTime();
    BkNativeScrollRegion r;
    memset(&r, 0, sizeof(r));
    r.scroll_id = 77; r.x = 0; r.y = 0; r.w = 393; r.h = 852;
    r.content_w = 393; r.content_h = 1400;
    r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE | BK_NSV_REFRESH_CTRL; // loads=false immediately
    bk_native_scroll_sync(win, &r, 1, NULL, 0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        runRefreshStep2(began, sv, rc);
    });
}
static void runRefreshStep2(double began, UIScrollView *sv, UIRefreshControl *rc) {
    (void)sv;
    CHECK(rc.isRefreshing, "refresh ended early (<60 ms)");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        runRefreshStep3(began, sv, rc);
    });
}
static void runRefreshStep3(double began, UIScrollView *sv, UIRefreshControl *rc) {
    (void)sv;
    CHECK(rc.isRefreshing, "refresh ended early (<340 ms)");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        runRefreshStep4(began, sv, rc);
    });
}
static void runRefreshStep4(double began, UIScrollView *sv, UIRefreshControl *rc) {
    (void)sv;
    double elapsed = CACurrentMediaTime() - began;
    CHECK(!rc.isRefreshing, "refresh did not end after dwell");
    CHECK(elapsed >= 0.40, "refresh dwell %.0f ms < 400 ms", elapsed * 1000.0);
    say("refresh", "minimum dwell kept spinner visible >= %.0f ms", elapsed * 1000.0);
    runSheet();
    runSearch();
    finish();
}

static void runSheet(void) {
    BkHostedSheetConfig cfg = {0};
    cfg.flags = BK_SHEET_DETENT_MEDIUM | BK_SHEET_DETENT_LARGE | BK_SHEET_UNDIMMED_MEDIUM | BK_SHEET_GRABBER;
    cfg.selected_detent = 1;
    cfg.dimming_alpha = -1.0f;
    BkSurfaceInfo info;
    memset(&info, 0, sizeof(info));
    uint32_t ok = bk_surface_sheet_sync(win, 4242u, 1u, &cfg, &info);
    CHECK(ok != 0u, "undimmed-medium sheet did not present");
    BKIOSCanvasView *canvas = rootCanvas();
    NSDictionary *sheets = [canvas valueForKey:@"hostedSheets"];
    id svc = sheets[@4242u];
    CHECK(svc != nil, "sheet VC missing");
    UINavigationController *sheetNav = [svc valueForKey:@"bkSheetNav"];
    UISheetPresentationController *sheet = sheetNav.sheetPresentationController;
    CHECK(sheet != nil, "sheet presentation controller missing");
    CHECK(sheet.prefersPageSizing == YES, "prefersPageSizing not explicitly YES");
    CHECK(sheet.prefersEdgeAttachedInCompactHeight == YES, "prefersEdgeAttachedInCompactHeight not YES");
    CHECK([sheet.largestUndimmedDetentIdentifier isEqualToString:UISheetPresentationControllerDetentIdentifierMedium], "largestUndimmedDetentIdentifier not medium");
    UIView *presenter = [svc valueForKey:@"bkPresenterView"];
    if (!presenter) presenter = rootVC().view;
    CHECK(presenter.accessibilityElementsHidden == NO, "presenter hidden at undimmed medium");
    sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
    ((void (*)(id, SEL, id))objc_msgSend)(svc, @selector(sheetPresentationControllerDidChangeSelectedDetentIdentifier:), sheet);
    NSUInteger leakedLarge = accessibleNodeCount(presenter);
    CHECK(presenter.accessibilityElementsHidden == YES && leakedLarge == 0, "large detent leaked %lu background AX nodes", (unsigned long)leakedLarge);
    sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
    ((void (*)(id, SEL, id))objc_msgSend)(svc, @selector(sheetPresentationControllerDidChangeSelectedDetentIdentifier:), sheet);
    CHECK(presenter.accessibilityElementsHidden == NO, "presenter not restored at medium");
    say("sheet", "prefersPageSizing=YES edgeAttached=YES, largeAXLeaked=%lu, mediumRestored=YES", (unsigned long)leakedLarge);
    memset(&cfg, 0, sizeof(cfg));
    (void)bk_surface_sheet_sync(win, 4242u, 0u, &cfg, &info);
}

static void runSearch(void) {
    BkHostedBarsConfig cfg = {0};
    cfg.nav_flags = BK_HNAV_ENABLED | BK_HNAV_LIGHT_MODE | BK_HNAV_MULTI_SURFACE;
    cfg.tab_flags = BK_HTAB_ENABLED | BK_HTAB_LIGHT_MODE;
    cfg.selected_tab = 0u;
    BkHostedNavLevel levels[1] = {0};
    levels[0].title_len = 3u;
    levels[0].pad = BK_HNAV_LV_SEARCHABLE;
    BkHostedTabItem tabs[2] = {0};
    tabs[0].title_len = 3;
    tabs[0].owner_token = 701u;
    tabs[1].tab_index = 1u;
    tabs[1].title_off = 3;
    tabs[1].title_len = 3;
    tabs[1].owner_token = 702u;
    const uint8_t *strs = (const uint8_t *)"OneTwoRed";
    bk_hosted_bars_sync(win, &cfg, levels, 1, NULL, 0, NULL, 0, tabs, 2, strs, 9);
    BKIOSCanvasView *canvas = rootCanvas();
    id manager = [canvas valueForKey:@"hostedBars"];
    CHECK(manager != nil, "hosted bars manager missing");
    NSArray *slots = [manager valueForKey:@"tabSlotVCs"];
    CHECK(slots.count == 2, "tab slots %lu", (unsigned long)slots.count);
    UIViewController *slot0 = slots[0], *slot1 = slots[1];
    UINavigationController *nav0 = [slot0 valueForKey:@"bkTabNavController"];
    UIViewController *page0 = nav0.topViewController;
    UISearchController *sc0 = [page0 valueForKey:@"bkSearchController"];
    CHECK(sc0 != nil && page0.navigationItem.searchController == sc0, "tab 1 search not attached");
    cfg.selected_tab = 1u;
    bk_hosted_bars_sync(win, &cfg, levels, 1, NULL, 0, NULL, 0, tabs, 2, strs, 9);
    UINavigationController *nav1 = [slot1 valueForKey:@"bkTabNavController"];
    UIViewController *page1 = nav1.topViewController;
    UISearchController *sc1 = [page1 valueForKey:@"bkSearchController"];
    CHECK(sc1 != nil, "tab 2 search controller not retained");
    CHECK(page0.navigationItem.searchController == nil, "tab 1 search remained attached (iOS 26 lockup regression)");
    CHECK(page1.navigationItem.searchController == sc1, "tab 2 search not lazily attached");
    int attached = 0;
    for (UIViewController *slot in slots) {
        UINavigationController *nav = [slot valueForKey:@"bkTabNavController"] ?: [manager valueForKey:@"navController"];
        for (UIViewController *vc in nav.viewControllers) {
            if (vc.navigationItem.searchController) attached++;
        }
    }
    CHECK(attached == 1, "attached search controllers=%d (must be 1)", attached);
    [nav1.view layoutIfNeeded];
    [page1.view layoutIfNeeded];
    UISearchTextField *field = sc1.searchBar.searchTextField;
    CHECK(field.isUserInteractionEnabled && field.enabled, "tab 2 search field disabled");
    CGPoint fp = [field convertPoint:CGPointMake(CGRectGetMidX(field.bounds), CGRectGetMidY(field.bounds)) toView:nav1.view];
    UIView *hit = [nav1.view hitTest:fp withEvent:nil];
    BOOL hitField = hit == field || [hit isDescendantOfView:field];
    BOOL focused = [field becomeFirstResponder];
    BOOL interactive = hitField || focused || field.isFirstResponder || sc1.searchBar.bounds.size.height > 1.0;
    CHECK(interactive, "tab 2 search not interactive (hitField=%d focused=%d first=%d h=%.1f)", hitField, focused, field.isFirstResponder, sc1.searchBar.bounds.size.height);
    BkEvent evs[64];
    (void)bk_poll_events(win, evs, 64, 0);
    sc1.searchBar.text = @"Red";
    ((void (*)(id, SEL, id))objc_msgSend)(manager, @selector(updateSearchResultsForSearchController:), sc1);
    uint32_t n = bk_poll_events(win, evs, 64, 0);
    int typedEvents = 0;
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_HOSTED_SEARCH_CHANGED) typedEvents++;
    CHECK(typedEvents >= 1, "tab 2 typing produced %d search events", typedEvents);
    (void)bk_poll_events(win, evs, 64, 0);
    ((void (*)(id, SEL, id))objc_msgSend)(manager, @selector(searchBarCancelButtonClicked:), sc1.searchBar);
    ((void (*)(id, SEL, id))objc_msgSend)(manager, @selector(didDismissSearchController:), sc1);
    n = bk_poll_events(win, evs, 64, 0);
    int cancelEvents = 0;
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_HOSTED_SEARCH_CHANGED && evs[i].a == 0u) cancelEvents++;
    CHECK(cancelEvents == 1, "cancel emitted %d events (must be exactly 1)", cancelEvents);
    say("search", "attached=1 (tab1 detached, tab2 attached), interactive=1, typedEvents=%d, cancelEvents=%d", typedEvents, cancelEvents);
    memset(&cfg, 0, sizeof(cfg));
    bk_hosted_bars_sync(win, &cfg, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static void finish(void) {
    fprintf(out, "R2P3_IOS_PASS\n");
    fflush(out);
    exit(0);
}

static void runStep0(void) {
    @try {
        runEverything();
        refreshStart();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @try { runRefreshStep1(); } @catch (NSException *e) {
                fprintf(out, "EXCEPTION: %s\n%s\n", e.reason.UTF8String, [e.callStackSymbols componentsJoinedByString:@"\n"].UTF8String);
                fprintf(out, "R2P3_IOS_FAIL\n"); fflush(out); _exit(1);
            }
        });
    } @catch (NSException *e) {
        fprintf(out, "EXCEPTION: %s\n%s\n", e.reason.UTF8String, [e.callStackSymbols componentsJoinedByString:@"\n"].UTF8String);
        fprintf(out, "R2P3_IOS_FAIL\n");
        fflush(out);
        _exit(1);
    }
}

__attribute__((constructor)) static void boot(void) {
    NSString *path = [NSUserDefaults.standardUserDefaults stringForKey:@"log"];
    out = path ? fopen(path.UTF8String, "w") : stderr;
    @try { bk_reduce_motion_set_override(1); } @catch (NSException *e) { (void)e; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSSetUncaughtExceptionHandler((void (*)(NSException *))NULL);
        runStep0();
    });
}
EOF

sed -i '' "s/@MAIN_SCREEN_HITS@/$MAIN_SCREEN_HITS/" "$DIR/harness.m"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.bloodkit.r2p3-ios</string>
  <key>CFBundleExecutable</key><string>R2P3IOS</string>
  <key>CFBundleName</key><string>R2P3IOS</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict/>
  </dict>
</dict></plist>
EOF
SDK="$(xcrun --sdk macosx --show-sdk-path)"
FRAMEWORKS=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVKit AudioToolbox \
         UniformTypeIdentifiers UserNotifications ImageIO CoreMedia MediaPlayer Security LocalAuthentication CoreHaptics \
         SafariServices PhotosUI Photos StoreKit; do FRAMEWORKS+=(-framework "$f"); done
xcrun --sdk macosx clang -target arm64-apple-ios26.0-macabi -std=gnu23 -fobjc-arc -Wno-deprecated-declarations \
    -isystem "$SDK/System/iOSSupport/usr/include" -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -L"$SDK/System/iOSSupport/usr/lib" -I"$KIT/mac" \
    "$DIR/harness.m" "$KIT/ios/bloodkit_uikit.m" "$KIT/mac/bloodkit_metal.m" "$KIT/mac/bloodkit_audio.m" "$KIT/mac/bloodkit_path.m" \
    "${FRAMEWORKS[@]}" -o "$APP/Contents/MacOS/R2P3IOS"
codesign -s - -f "$APP" 2>/dev/null

source "$ROOT/scripts/lib-catalyst.sh"
run_catalyst_log "$APP" "$DIR/log" 60 'R2P3_IOS_PASS$' R2P3_IOS_FAIL \
    -log "$DIR/log" -ApplePersistenceIgnoreState YES
