#!/usr/bin/env bash
# Exercise real UIKit stacks on the Mac. Poll explicitly so a second sync can race the unread Back.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
DIR="$(mktemp -d /tmp/bk_dynamic_tabs.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
# Pass --ref REV to exercise an earlier host with this same harness.
if [[ "${1:-}" == --ref && $# == 2 ]]; then
    git -C "$ROOT" archive "$2" bloodkit/ios bloodkit/mac | tar -x -C "$DIR"
    KIT="$DIR/bloodkit"
elif [[ $# != 0 ]]; then
    echo "usage: $0 [--ref REV]" >&2
    exit 2
fi
APP="$DIR/DynamicTabs.app"
mkdir -p "$APP/Contents/MacOS"

cat > "$DIR/harness.m" <<'EOF'
#include "bloodkit_uikit.m"

static uint64_t win;
static FILE *out;
static unsigned failures;
static BKIOSHostedBarsManager *bars(void) { return bk_slot_get(win)->canvas.hostedBars; }
static void check(BOOL ok, const char *what) {
    if (!ok) { failures++; fprintf(out, "  FAIL %s\n", what); fflush(out); }
}
static void later(dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), b);
}

static uint32_t token(char name) { return 0x80000000u + name; }
static void show(const char *order, unsigned selected, BOOL split, BOOL pushed, BOOL rename) {
    size_t count = strlen(order);
    BkHostedBarsConfig cfg = {.selected_tab = selected};
    if (count > 1) cfg.tab_flags = BK_HTAB_ENABLED | BK_HTAB_LIGHT_MODE;
    if (!split) cfg.nav_flags = BK_HNAV_ENABLED | BK_HNAV_LIGHT_MODE | BK_HNAV_MULTI_SURFACE;
    BkHostedTabItem tabs[3] = {0};
    for (unsigned i = 0; i < count; i++) {
        tabs[i].tab_index = i;
        tabs[i].title_off = order[i] - 'A';
        tabs[i].title_len = 1;
#if HAS_TOKEN
        tabs[i].owner_token = token(order[i]);
#endif
    }
    BkHostedNavLevel levels[] = {{.title_len = 1}, {.title_off = 1, .title_len = 1}};
    const uint8_t *names = (const uint8_t *)(rename ? "XYZ" : "ABC");
    bk_hosted_bars_sync(win, &cfg, levels, split ? 0 : pushed + 1, NULL, 0, NULL, 0, tabs, count, names, 3);
    BkIOSSplitConfig columns = {0};
    if (split) columns.flags = BK_ISPLIT_ENABLED | BK_ISPLIT_LIGHT_MODE | (pushed ? BK_ISPLIT_SHOW_SECONDARY : 0);
    bk_ios_split_sync(win, &columns, levels, 1, levels + 1, 1, NULL, 0, NULL, 0, names, 3);
}

static void poll(BOOL split, unsigned expectedA, unsigned expectedB) {
    BkEvent events[64];
    unsigned pops[2] = {0};
    for (size_t n; (n = bk_poll_events(win, events, 64, 0));) {
        for (size_t i = 0; i < n; i++) {
            BkEvent ev = events[i];
            check(ev.kind != BK_EV_HOSTED_TAB_SELECTED, "no synthetic selection");
            if (ev.kind == BK_EV_HOSTED_NAV_ACTION && ev.b == 2) {
                check(ev.a == 0 && ev.c == (split ? BK_ISPLIT_COL_SECONDARY : 0), "depth and column");
                if (ev.mods == token('A')) pops[0]++;
                else if (ev.mods == token('B')) pops[1]++;
                else check(NO, "missing or unexpected owner token");
            }
        }
    }
    check(pops[0] == expectedA && pops[1] == expectedB, "one Back per popped page on the right tab");
}

typedef struct { const char *before, *after; BOOL split, nextSplit, popB; } Case;
static const Case cases[] = {
    {"ABC", "AB", NO, NO}, {"ABC", "AB", YES, YES},
    {"AB", "ABC", NO, YES}, {"AB", "ABC", YES, NO},
    {"AB", "BA", NO, NO}, {"AB", "BA", YES, YES},
    {"AB", "A", NO, NO}, {"AB", "A", YES, YES},
    {"AB", "A", YES, NO}, {"AB", "A", NO, YES},
    {"AB", "B", NO, NO}, {"AB", "B", YES, YES},
    {"AB", "B", NO, NO, YES}, {"AB", "B", YES, YES, YES},
};

// Hold the decision open without asking Catalyst to synthesize a touch on a hidden stack.
@interface DraggingNav : BKIOSNavigationController
@end
@implementation DraggingNav
- (id<UIViewControllerTransitionCoordinator>)transitionCoordinator { return (id)self; }
- (BOOL)isInteractive { return YES; }
@end

// A's delegate has already queued Back. B is off screen and has yet to report its own.
static void bothTabs(void) {
    unsigned start = failures;
    show("AB", 1, NO, YES, NO);
    later(^{
        UINavigationController *b = [bars() activeNavController];
        show("AB", 0, NO, YES, NO);
        later(^{
            UINavigationController *a = [bars() activeNavController];
            poll(NO, 0, 0);
            check([b popViewControllerAnimated:NO] != nil, "hidden B goes back");
            check([a popViewControllerAnimated:NO] != nil, "visible A goes back");
            [bars() tellPops]; // as on touch, before UIKit necessarily calls didShow
            check(bk_event_is_unread(bk_slot_get(win), bk_own(a).bkPopEvent), "A already queued Back");
            show("ABC", 0, NO, YES, NO);
            check(a.parentViewController && b.parentViewController, "wait for both tabs");
            poll(NO, 1, 1);
            show("ABC", 0, NO, NO, NO);
            check(a.parentViewController && b.parentViewController && bars().tabSlotVCs.count == 3, "both retained");
            check(a.viewControllers.count == 1 && b.viewControllers.count == 1, "both at root");
            poll(NO, 0, 0);
            fprintf(out, "2 -> 3, Back in both tabs  %s\n", failures == start ? "PASS" : "FAIL");
            fprintf(out, failures ? "DYNAMIC_TABS_FAIL\n" : "DYNAMIC_TABS_PASS\n");
            fclose(out);
            exit(failures != 0);
        });
    });
}

// Deliver the UIKit delegate callbacks, then let the tab list change before polling.
static void queuedTabTaps(void) {
    unsigned start = failures;
    show("AB", 0, NO, YES, NO);
    later(^{
        BKIOSHostedBarsManager *manager = bars();
        BKIOSHostedTabSlotVC *a = manager.tabSlotVCs[0], *b = manager.tabSlotVCs[1];
        poll(NO, 0, 0);
        for (unsigned i = 0; i < 64; i++) bk_slot_push_event(bk_slot_get(win), (BkEvent){.kind = BK_EV_WAKE});
        [manager tabBarController:manager.tabController didSelectViewController:b];
        BkEvent events[64];
        check(bk_poll_events(win, events, 64, 0) == 64 && events[63].kind == BK_EV_WAKE, "tap waits for next poll");
        show("BA", 0, NO, YES, NO);
        [manager tabBarController:manager.tabController didSelectViewController:b]; // same tap, B has moved to index 0
        // Both taps have index 1. Place the first inside the 40 ms deduplication window.
        manager.lastTabEventTime = CACurrentMediaTime();
        [manager tabBarController:manager.tabController didSelectViewController:a];
        [manager tabBarController:manager.tabController didSelectViewController:a]; // duplicate callback
        show("B", 0, NO, YES, NO);
        unsigned taps = 0;
        for (size_t n; (n = bk_poll_events(win, events, 64, 0));) {
            for (size_t i = 0; i < n; i++) {
                BkEvent ev = events[i];
                if (ev.kind != BK_EV_HOSTED_TAB_SELECTED) continue;
                if (ev.mods == token('B')) check(taps == 0 && !(ev.b & BK_HTAB_EV_RESELECTED), "B moves without a second tap");
                check(ev.a == 1 && ev.b == 0, "original index and flags");
                check(ev.mods == token(taps ? 'A' : 'B'), "selection keeps owner after reorder and removal");
                taps++;
            }
        }
        check(taps == 2, "two owners at the same index both send a tap");
        fprintf(out, "queued selections through reorder and removal  %s\n", failures == start ? "PASS" : "FAIL");
        later(^{ bothTabs(); });
    });
}

static void selectionChanges(void) {
    unsigned start = failures;
    show("AB", 0, NO, YES, NO);
    later(^{
        UINavigationController *a = [bars() activeNavController];
        poll(NO, 0, 0);
        check([a popViewControllerAnimated:NO] != nil, "Back on A before programmatic selection");
        [bars() tellPops];
        show("AB", 1, NO, YES, NO);
        poll(NO, 1, 0);
        later(^{
            UINavigationController *b = [bars() activeNavController];
            check(b != a && b.viewControllers.count == 2, "programmatic switch keeps B pushed");
            show("AB", 0, NO, NO, NO);
            later(^{
                check([bars() activeNavController] == a, "A selected before removal");
                show("B", 0, NO, YES, NO);
                later(^{
                    UINavigationController *root = [bars() activeNavController];
                    check([root popViewControllerAnimated:NO] != nil, "Back on B after selected A was removed");
                    [bars() tellPops];
                    poll(NO, 0, 1);
                    fprintf(out, "programmatic selection and selected tab removal  %s\n", failures == start ? "PASS" : "FAIL");
                    queuedTabTaps();
                });
            });
        });
    });
}

static void runCase(unsigned i) {
    if (i == sizeof(cases) / sizeof(*cases)) {
        selectionChanges();
        return;
    }
    Case c = cases[i];
    BOOL tabbed = strlen(c.after) > 1;
    unsigned start = failures, selected = c.after[0] == 'A' && tabbed ? 1 : 0;
    BOOL keepB = c.after[selected] == 'B' && !c.popB;
    fprintf(out, "%s -> %s, %s -> %s, Back on %c\n", c.before, c.after, c.split ? "split" : "compact",
            c.nextSplit ? "split" : "compact", c.popB ? 'B' : 'A');
    fflush(out);
    show(c.before, 0, c.split, YES, NO);
    later(^{
        BKIOSHostedTabSlotVC *a = bars().tabSlotVCs.firstObject;
        BKIOSSplitHolder *holder = a.bkSplitHolder;
        UINavigationController *nav = c.split ? holder.primaryNav : a.bkTabNavController;
        UIViewController *stack = c.split ? (UIViewController *)holder.splitVC : nav;
        check(nav.viewControllers.count == 2 && stack.parentViewController == a, "A pushed");
        if (c.split) check(holder.splitVC.isCollapsed && nav.topViewController == holder.secondaryNav, "collapsed detail up");
        // Titles are presentation, never identity.
        show(c.before, 0, c.split, YES, YES);
        check(bars().tabSlotVCs.firstObject == a && stack.parentViewController == a, "rename keeps slot and stack");
        show(c.before, 1, c.split, YES, YES);
        later(^{
            BKIOSHostedTabSlotVC *b = bars().tabSlotVCs[1];
            check(bars().tabController.selectedViewController == b && b != a, "B visible");
            poll(c.split, 0, 0);
            if (i == 0) {
                Class original = object_setClass(nav, DraggingNav.class);
#if HAS_ACCESSORY_GENERATIONS
                check(bk_accessory_generations(win) != 0, "initial bar bindings published");
#endif
                show(c.after, selected, c.nextSplit, YES, NO);
#if HAS_ACCESSORY_GENERATIONS
                check(!bk_accessory_generations(win), "a deferred tab rebuild leaves the bar binding alone");
#endif
                object_setClass(nav, original);
                check(stack.parentViewController == a, "wait for undecided Back in hidden tab");
                poll(c.split, 0, 0);
            }
            UINavigationController *back = c.popB ? (c.split ? b.bkSplitHolder.primaryNav : b.bkTabNavController) : nav;
            check([back popViewControllerAnimated:NO] != nil, "Back commits");
            if (!c.popB) poll(c.split, 0, 0);
            CALayer *slide = [CALayer layer];
            slide.speed = 0;
            if (!tabbed) holder.slideLayer = slide;
            UIViewController *otherStack = b.childViewControllers.firstObject;
            for (int pass = 0; pass < 2; pass++) {
                show(c.after, selected, c.nextSplit, YES, NO);
                check(bars().tabSlotVCs.firstObject == a && stack.parentViewController == a &&
                      bars().tabSlotVCs.count == strlen(c.before), "old stacks stay put until poll");
                check(otherStack && otherStack.parentViewController == b, "paired split sync leaves B alone");
            }
            poll(c.split, !c.popB, c.popB);
            show(c.after, selected, c.nextSplit, keepB, NO);
            if (tabbed) {
                check([bars() activeTabSlotVC] == b && bars().tabSlotVCs[1 - selected] == a, "slots follow tokens");
                check(stack.parentViewController == a, "hidden A keeps its stack");
            } else {
                check(!stack.parentViewController && !stack.viewIfLoaded.superview && !a.childViewControllers.count &&
                      !a.bkSplitHolder && !a.bkTabNavController && !b.childViewControllers.count, "old children detached");
                if (holder) check(!holder.slideLayer && slide.speed == 1, "split slide ended");
            }
            __weak BKIOSSplitHolder *oldHolder = holder;
            later(^{
                if (tabbed) {
                    check(bars().tabSlotVCs.count == strlen(c.after), "new count");
                    check(bars().tabController.selectedViewController == [bars() activeTabSlotVC], "B still selected");
                } else check(!bars().tabController && !oldHolder, "tabs disabled and split holder released");
                UINavigationController *other = c.nextSplit ? [bars() activeSplitHolder].primaryNav : [bars() activeNavController];
                check(other.viewControllers.count == 1 + keepB, "selected path after Back");
                if (tabbed) show(c.after, 1 - selected, c.nextSplit, NO, NO);
                later(^{
                    UINavigationController *root = c.nextSplit ? [bars() activeSplitHolder].primaryNav : [bars() activeNavController];
                    check(root.parentViewController && root.viewControllers.count == 1 + (!tabbed && keepB), "restored path");
                    poll(c.split, 0, 0);
                    if (!tabbed && keepB) {
                        check([root popViewControllerAnimated:NO] != nil, "sole survivor goes back");
                        [bars() tellPops];
                        poll(c.nextSplit, 0, 1);
                    }
                    fprintf(out, failures == start ? "  PASS\n" : "  FAIL\n");
                    runCase(i + 1);
                });
            });
        });
    });
}

// AppKit puts the line under the title bar nowhere (NaN) for a split view that has one column, and Core Animation throws.
static void (*place)(CALayer *, SEL, CGRect);
static void placeSomewhere(CALayer *l, SEL s, CGRect r) { if (!isnan(r.origin.x) && !isnan(r.size.width)) place(l, s, r); }

uint64_t bk_ios_app_open(uint64_t handle) {
    win = handle;
    out = fopen([NSUserDefaults.standardUserDefaults stringForKey:@"log"].UTF8String, "w");
    later(^{
        [UIView setAnimationsEnabled:NO];
        place = (void (*)(CALayer *, SEL, CGRect))method_setImplementation(
            class_getInstanceMethod(CALayer.class, @selector(setFrame:)), (IMP)placeSomewhere);
        bk_slot_get(win)->canvas.window.rootViewController.traitOverrides.horizontalSizeClass = UIUserInterfaceSizeClassCompact;
        later(^{ runCase(0); });
    });
    return handle;
}
void bk_ios_app_close(uint64_t app) {}
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) { return 0; }
EOF
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.bloodkit.dynamic-tabs</string>
  <key>CFBundleExecutable</key><string>DynamicTabs</string>
  <key>CFBundleName</key><string>DynamicTabs</string>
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

HAS_TOKEN=0
if grep -q 'uint32_t owner_token;' "$KIT/mac/bloodkit_abi.h"; then HAS_TOKEN=1; fi
HAS_ACCESSORY_GENERATIONS=0
if grep -q 'bk_accessory_generations(' "$KIT/mac/bloodkit_abi.h"; then HAS_ACCESSORY_GENERATIONS=1; fi
SDK="$(xcrun --sdk macosx --show-sdk-path)"
FRAMEWORKS=()
for f in UIKit Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVKit AudioToolbox \
         UniformTypeIdentifiers UserNotifications ImageIO CoreMedia MediaPlayer Security LocalAuthentication CoreHaptics \
         SafariServices PhotosUI Photos StoreKit; do FRAMEWORKS+=(-framework "$f"); done
xcrun --sdk macosx clang -target arm64-apple-ios26.0-macabi -std=gnu23 -DHAS_TOKEN="$HAS_TOKEN" -fobjc-arc -Wno-deprecated-declarations \
    -DHAS_ACCESSORY_GENERATIONS="$HAS_ACCESSORY_GENERATIONS" \
    -isystem "$SDK/System/iOSSupport/usr/include" -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -L"$SDK/System/iOSSupport/usr/lib" -I"$KIT/mac" -I"$KIT/ios" \
    "$DIR/harness.m" "$KIT/mac/bloodkit_metal.m" "$KIT/mac/bloodkit_audio.m" \
    "${FRAMEWORKS[@]}" -o "$APP/Contents/MacOS/DynamicTabs"
codesign -s - -f "$APP" 2>/dev/null
source "$ROOT/scripts/lib-catalyst.sh"
run_catalyst_log "$APP" "$DIR/log" 90 'DYNAMIC_TABS_PASS$' 'DYNAMIC_TABS_FAIL$' \
    -log "$DIR/log" -ApplePersistenceIgnoreState YES
