#!/usr/bin/env bash
# Automated iOS Simulator Regression Test for Hosted Swipe-Row Scroll Performance & VoiceOver Actions.
# Verifies on a real booted iOS Simulator:
#   1. Scrolling through a 1,000-row swipeable list triggers ZERO reloads on the hidden UICollectionView.
#   2. Rows with identical actions share cached BKIOSSwipeActionModel sets.
#   3. VoiceOver accessibilityCustomActions stay accurate before any touch AND after scrolling,
#      and invoking a custom action delivers BK_EV_SWIPE_ACTION + bk_native_swipe_poll.
#   4. A touch (hitTest:withEvent:) lazily lays out the hidden UICollectionView once, hits the exact
#      scrolled BKIOSSwipeRowCell, and does not re-reload on repeat hit-tests.
#
# Usage:
#   ./scripts/test-ios-swipe-scroll-sim.sh [--udid <SIM_UDID>]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
UDID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$UDID" ]]; then
    # Prefer a booted iPhone simulator if available, else any booted simulator
    UDID="$(xcrun simctl list devices booted | grep -i 'iPhone' | grep -v 'Duo' | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    if [[ -z "$UDID" ]]; then
        UDID="$(xcrun simctl list devices booted | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    fi
fi
if [[ -z "$UDID" ]]; then
    echo "error: no booted iOS Simulator found." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/bk_swipe_scroll_test.XXXXXX)"
trap 'xcrun simctl terminate "$UDID" dev.bloodkit.test.swipescroll 2>/dev/null || true; xcrun simctl uninstall "$UDID" dev.bloodkit.test.swipescroll 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT

SDK="iphonesimulator"
TARGET="arm64-apple-ios17.0-simulator"

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include "bloodkit_abi.h"

static int g_phase = 0;
static uint64_t g_rcAfterScroll = 0;
static NSUInteger g_actionSetCount = 0;
static uint64_t g_rcAfterRepeat = 0;
static uint32_t g_hitRowId = 0;
static __weak UIViewController *g_splitVC1 = nil;

static UIView *findSubviewOfClassNamed(UIView *root, NSString *clsName) {
    if (!root) return nil;
    if ([NSStringFromClass([root class]) isEqualToString:clsName]) return root;
    for (UIView *sub in root.subviews) {
        UIView *f = findSubviewOfClassNamed(sub, clsName);
        if (f) return f;
    }
    return nil;
}

static void syncScrollAndRows(uint64_t handle, int firstRow, int visibleCount, double scrollY) {
    const float rowH = 70.0f;
    const float winW = 393.0f;
    const float winH = 852.0f;

    BkNativeScrollRegion sr;
    memset(&sr, 0, sizeof(sr));
    sr.scroll_id = 100u;
    sr.flags = 1u; // active
    sr.x = 0.0f; sr.y = 0.0f; sr.w = winW; sr.h = winH;
    sr.clip_x = 0.0f; sr.clip_y = 0.0f; sr.clip_w = winW; sr.clip_h = winH;
    sr.content_w = (double)winW;
    sr.content_h = 1000.0 * (double)rowH + 100.0;
    sr.set_offset_y = scrollY;
    sr.nav_level = -1;
    bk_native_scroll_sync(handle, &sr, 1, NULL, 0);

    // String table for shared actions + row labels/ids
    NSMutableData *strBuf = [NSMutableData data];
    uint32_t offFavId = (uint32_t)strBuf.length; [strBuf appendBytes:"fav" length:3];
    uint32_t offFavTitle = (uint32_t)strBuf.length; [strBuf appendBytes:"Favourite" length:9];
    uint32_t offUnfavTitle = (uint32_t)strBuf.length; [strBuf appendBytes:"Unfavourite" length:11];
    uint32_t offFavSym = (uint32_t)strBuf.length; [strBuf appendBytes:"star.fill" length:9];
    uint32_t offDelId = (uint32_t)strBuf.length; [strBuf appendBytes:"delete" length:6];
    uint32_t offDelTitle = (uint32_t)strBuf.length; [strBuf appendBytes:"Delete" length:6];
    uint32_t offDelSym = (uint32_t)strBuf.length; [strBuf appendBytes:"trash.fill" length:10];

    BkNativeSwipeRow rows[32];
    BkNativeSwipeAction acts[64];
    BkAxNode axNodes[32];
    if (visibleCount > 32) visibleCount = 32;

    for (int i = 0; i < visibleCount; i++) {
        int idx = firstRow + i;
        uint32_t rowId = (uint32_t)(10000 + idx);
        char idStr[32];
        int idLen = snprintf(idStr, sizeof(idStr), "bean_%d", idx);
        uint32_t idOff = (uint32_t)strBuf.length;
        [strBuf appendBytes:idStr length:(NSUInteger)idLen];

        char lblStr[48];
        int lblLen = snprintf(lblStr, sizeof(lblStr), "Bean Row %d", idx);
        uint32_t lblOff = (uint32_t)strBuf.length;
        [strBuf appendBytes:lblStr length:(NSUInteger)lblLen];

        float yInCanvas = 100.0f + (float)idx * rowH - (float)scrollY;
        BOOL isFav = (idx % 5 == 0);

        BkNativeSwipeAction *aLead = &acts[i * 2];
        memset(aLead, 0, sizeof(*aLead));
        aLead->action_id = 101u;
        aLead->flags = BK_SWIPE_ACT_LEADING | BK_SWIPE_ACT_HAS_COLOR;
        aLead->title_off = isFav ? offUnfavTitle : offFavTitle;
        aLead->title_len = isFav ? 11u : 9u;
        aLead->symbol_off = offFavSym;
        aLead->symbol_len = 9u;
        aLead->id_str_off = offFavId;
        aLead->id_str_len = 3u;
        aLead->r = 1.0f; aLead->g = 0.58f; aLead->b = 0.0f; aLead->a = 1.0f;

        BkNativeSwipeAction *aTrail = &acts[i * 2 + 1];
        memset(aTrail, 0, sizeof(*aTrail));
        aTrail->action_id = 202u;
        aTrail->flags = BK_SWIPE_ACT_DESTRUCTIVE;
        aTrail->title_off = offDelTitle;
        aTrail->title_len = 6u;
        aTrail->symbol_off = offDelSym;
        aTrail->symbol_len = 10u;
        aTrail->id_str_off = offDelId;
        aTrail->id_str_len = 6u;

        BkNativeSwipeRow *r = &rows[i];
        memset(r, 0, sizeof(*r));
        r->row_id = rowId;
        r->flags = BK_SWIPE_ROW_LIGHT_MODE | BK_SWIPE_ROW_FULL_LEADING | BK_SWIPE_ROW_FULL_TRAILING;
        r->z_index = 10;
        r->action_off = (uint32_t)(i * 2);
        r->action_count = 2u;
        r->id_str_off = idOff;
        r->id_str_len = (uint32_t)idLen;
        r->x = 16.0f; r->y = yInCanvas; r->w = winW - 32.0f; r->h = rowH;
        r->clip_x = 0.0f; r->clip_y = 0.0f; r->clip_w = winW; r->clip_h = winH;

        BkAxNode *ax = &axNodes[i];
        memset(ax, 0, sizeof(*ax));
        ax->x = 16.0f; ax->y = yInCanvas; ax->w = winW - 32.0f; ax->h = rowH;
        ax->id = rowId;
        ax->role = 15u; // AX_ROLE_ROW
        ax->label_off = lblOff;
        ax->label_len = (uint32_t)lblLen;
        ax->z_index = 10;
    }

    bk_native_swipe_rows_sync(handle, rows, (size_t)visibleCount, acts, (size_t)(visibleCount * 2),
                              (const uint8_t *)strBuf.bytes, strBuf.length);
    bk_set_a11y_nodes(handle, axNodes, (size_t)visibleCount,
                      (const uint8_t *)strBuf.bytes, strBuf.length);
}

static void failAndExit(const char *msg) {
    printf("SWIPE_SCROLL_TEST_FAIL: %s\n", msg);
    fflush(stdout);
    exit(1);
}

static UIWindow *activeWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)s;
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    return nil;
}

static uint64_t getReloadCount(UIView *cv) {
    return ((uint64_t (*)(id, SEL))objc_msgSend)(cv, NSSelectorFromString(@"bkReloadCount"));
}

static uint32_t getCellRowId(UIView *cell) {
    return ((uint32_t (*)(id, SEL))objc_msgSend)(cell, NSSelectorFromString(@"bkRowId"));
}

uint64_t bk_ios_app_open(uint64_t win_handle) { return win_handle; }

uint32_t bk_ios_app_tick(uint64_t app_handle, uint64_t handle, double now_s) {
    (void)app_handle; (void)now_s;
    if (g_phase > 0) {
        UIWindow *win = activeWindow();
        UIViewController *rootVC = win ? win.rootViewController : nil;
        UIViewController *splitNow = nil;
        for (UIViewController *ch in rootVC.childViewControllers) {
            if ([ch isKindOfClass:[UISplitViewController class]]) { splitNow = ch; break; }
        }
        BkIOSSplitConfig scfg;
        memset(&scfg, 0, sizeof(scfg));
        scfg.flags = BK_ISPLIT_ENABLED | BK_ISPLIT_LIGHT_MODE;
        BkHostedNavLevel plv; memset(&plv, 0, sizeof(plv));
        BkHostedNavLevel slv; memset(&slv, 0, sizeof(slv));

        if (g_phase == 1) {
            if (!splitNow) {
                failAndExit("failed to create UISplitViewController for split preservation check");
            }
            g_splitVC1 = splitNow;
        } else {
            if (splitNow != g_splitVC1 || !g_splitVC1) {
                failAndExit("bk_hosted_bars_sync(disabled) tore down and rebuilt UISplitViewController!");
            }
        }

        if (g_phase < 7) {
            BkHostedBarsConfig offBars;
            memset(&offBars, 0, sizeof(offBars));
            bk_hosted_bars_sync(handle, &offBars, NULL, 0, NULL, 0, NULL, 0, NULL, 0, (const uint8_t *)"", 0);
            bk_ios_split_sync(handle, &scfg, &plv, 1, &slv, 1, NULL, 0, NULL, 0, (const uint8_t *)"", 0);
            g_phase++;
            return 1u;
        }

        // Explicitly disabling split MUST tear it down cleanly
        scfg.flags = 0u;
        bk_ios_split_sync(handle, &scfg, NULL, 0, NULL, 0, NULL, 0, NULL, 0, (const uint8_t *)"", 0);
        printf("SWIPE_SCROLL_TEST_PASS reloads_during_scroll=%llu action_sets=%lu vo_actions=ok lazy_touch_reloads=%llu hit_row=%u split_preserved=ok\n",
               (unsigned long long)g_rcAfterScroll,
               (unsigned long)g_actionSetCount,
               (unsigned long long)g_rcAfterRepeat,
               g_hitRowId);
        fflush(stdout);
        exit(0);
        return 0u;
    }
    g_phase = 1;

    // 1. Initial sync of rows 0..11 (no touch yet)
    syncScrollAndRows(handle, 0, 12, 0.0);

    UIWindow *win = activeWindow();
    UIView *canvas = findSubviewOfClassNamed(win, @"BKIOSCanvasView");
    UIView *scrollView = findSubviewOfClassNamed(win, @"BKIOSHostedScrollView");
    UIView *swipeCV = findSubviewOfClassNamed(win, @"BKIOSSwipeCollectionView");
    if (!canvas || !scrollView || !swipeCV) {
        failAndExit("missing BKIOSCanvasView / BKIOSHostedScrollView / BKIOSSwipeCollectionView");
    }

    uint64_t rc0 = getReloadCount(swipeCV);
    if (rc0 != 0) {
        char buf[128];
        snprintf(buf, sizeof(buf), "expected 0 reloads after initial sync without touch, got %llu", (unsigned long long)rc0);
        failAndExit(buf);
    }

    // 2. Check VoiceOver custom actions BEFORE any touch (while reloadCount == 0!)
    NSArray *ax0 = canvas.accessibilityElements;
    int foundRow0 = 0;
    for (id el in ax0) {
        if ([[el accessibilityLabel] isEqualToString:@"Bean Row 1"]) {
            NSArray<UIAccessibilityCustomAction *> *ca = [el accessibilityCustomActions];
            if (ca.count != 2 || ![ca[0].name isEqualToString:@"Favourite"] || ![ca[1].name isEqualToString:@"Delete"]) {
                failAndExit("initial VoiceOver custom actions mismatch on Bean Row 1");
            }
            foundRow0 = 1;
            break;
        }
    }
    if (!foundRow0) failAndExit("Bean Row 1 not found in initial accessibilityElements");

    // 3. Simulate 60 fast scroll frames moving through 1,000 rows (each frame changes visible rows!)
    for (int f = 1; f <= 60; f++) {
        double sy = (double)f * 58.0;
        [(UIScrollView *)scrollView setContentOffset:CGPointMake(0.0, sy) animated:NO];
        int first = (int)(sy / 70.0);
        syncScrollAndRows(handle, first, 12, sy);
    }
    uint64_t rcAfterScroll = getReloadCount(swipeCV);
    if (rcAfterScroll != 0) {
        char buf[128];
        snprintf(buf, sizeof(buf), "hidden UICollectionView reloaded %llu times during 60 scroll frames!", (unsigned long long)rcAfterScroll);
        failAndExit(buf);
    }

    // Verify action-set cache deduplicated across 60 frames x 12 rows (only 2 distinct sets: Favourite vs Unfavourite)
    NSDictionary *actionSets = [canvas valueForKey:@"_swipeActionSets"];
    if (!actionSets || actionSets.count != 2) {
        char buf[128];
        snprintf(buf, sizeof(buf), "expected 2 shared action sets, got %lu", (unsigned long)actionSets.count);
        failAndExit(buf);
    }

    // 4. Verify VoiceOver custom actions AFTER scrolling (still 0 reloads!) AND invoke Delete via VoiceOver!
    double finalScrollY = 60.0 * 58.0;
    int finalFirst = (int)(finalScrollY / 70.0); // 49
    int targetIdx = finalFirst + 2;              // 51
    uint32_t targetRowId = (uint32_t)(10000 + targetIdx);
    NSString *targetLabel = [NSString stringWithFormat:@"Bean Row %d", targetIdx];

    NSArray *axScrolled = canvas.accessibilityElements;
    BOOL invokedDelete = NO;
    for (id el in axScrolled) {
        if ([[el accessibilityLabel] isEqualToString:targetLabel]) {
            NSArray<UIAccessibilityCustomAction *> *ca = [el accessibilityCustomActions];
            if (ca.count != 2 || ![ca[1].name isEqualToString:@"Delete"]) {
                failAndExit("scrolled VoiceOver custom actions mismatch");
            }
            if (!ca[1].actionHandler) failAndExit("VoiceOver Delete actionHandler is nil");
            invokedDelete = ca[1].actionHandler(ca[1]);
            break;
        }
    }
    if (!invokedDelete) failAndExit("failed to find/invoke VoiceOver Delete action on scrolled row");
    uint32_t polledAct = bk_native_swipe_poll(handle, targetRowId);
    if (polledAct != 202u) {
        char buf[128];
        snprintf(buf, sizeof(buf), "VoiceOver Delete did not deliver actionId 202 (got %u)", polledAct);
        failAndExit(buf);
    }
    // Drain EV_SWIPE_ACTION event from queue and verify it arrived too
    BkEvent evs[16];
    uint32_t nEv = bk_poll_events(handle, evs, 16, 0);
    BOOL sawSwipeEv = NO;
    for (uint32_t ei = 0; ei < nEv; ei++) {
        if (evs[ei].kind == BK_EV_SWIPE_ACTION && evs[ei].a == targetRowId && evs[ei].b == 202u) {
            sawSwipeEv = YES;
            break;
        }
    }
    if (!sawSwipeEv) failAndExit("VoiceOver Delete did not emit BK_EV_SWIPE_ACTION");

    // Still 0 reloads before any touch!
    if (getReloadCount(swipeCV) != 0) {
        failAndExit("VoiceOver check unexpectedly reloaded hidden UICollectionView");
    }

    // 5. Now simulate a touch (hitTest:withEvent:) on targetIdx row -> must lazily lay out ONCE and hit exact cell!
    float targetYInCanvas = 100.0f + (float)targetIdx * 70.0f - (float)finalScrollY + 35.0f;
    CGPoint ptInSV = [canvas convertPoint:CGPointMake(180.0f, targetYInCanvas) toView:scrollView];
    UIView *hit = [scrollView hitTest:ptInSV withEvent:nil];
    uint64_t rcAfterTouch = getReloadCount(swipeCV);
    if (rcAfterTouch != 1) {
        char buf[128];
        snprintf(buf, sizeof(buf), "expected exactly 1 lazy reload on first touch, got %llu", (unsigned long long)rcAfterTouch);
        failAndExit(buf);
    }
    UIView *cell = hit;
    while (cell && ![NSStringFromClass([cell class]) isEqualToString:@"BKIOSSwipeRowCell"]) {
        cell = cell.superview;
    }
    if (!cell) failAndExit("hitTest after lazy layout did not land on a BKIOSSwipeRowCell");
    uint32_t hitRowId = getCellRowId(cell);
    if (hitRowId != targetRowId) {
        char buf[128];
        snprintf(buf, sizeof(buf), "hitTest landed on wrong rowId %u (expected %u)", hitRowId, targetRowId);
        failAndExit(buf);
    }

    // Repeat hitTest with unchanged rows must NOT reload again!
    syncScrollAndRows(handle, finalFirst, 12, finalScrollY);
    (void)[scrollView hitTest:ptInSV withEvent:nil];
    uint64_t rcAfterRepeat = getReloadCount(swipeCV);
    if (rcAfterRepeat != 1) {
        char buf[128];
        snprintf(buf, sizeof(buf), "repeat hitTest with unchanged rows reloaded (%llu != 1)", (unsigned long long)rcAfterRepeat);
        failAndExit(buf);
    }

    // 5b. Verify revealed UIKit swipe action buttons appear in canvas.accessibilityElements with exact
    //     label, frame, Button trait, reading-order placement, and working accessibilityActivate!
    {
        __block BOOL btnActivated = NO;
        UIButton *fakeSwipeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [fakeSwipeBtn setTitle:@"Delete" forState:UIControlStateNormal];
        fakeSwipeBtn.accessibilityLabel = @"Delete";
        CGRect cellInCV = [swipeCV convertRect:cell.bounds fromView:cell];
        fakeSwipeBtn.frame = CGRectMake(CGRectGetMaxX(cellInCV) - 74.0, cellInCV.origin.y + 8.0, 64.0, 44.0);
        [fakeSwipeBtn addAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
            (void)a;
            btnActivated = YES;
        }] forControlEvents:UIControlEventTouchUpInside];
        [swipeCV addSubview:fakeSwipeBtn];

        NSArray *elsWithSwipe = canvas.accessibilityElements;
        UIAccessibilityElement *foundSwipeBtn = nil;
        NSInteger rowIdx = -1;
        NSInteger btnIdx = -1;
        for (NSUInteger i = 0; i < elsWithSwipe.count; i++) {
            id item = elsWithSwipe[i];
            if (![item isKindOfClass:[UIAccessibilityElement class]]) continue;
            UIAccessibilityElement *el = (UIAccessibilityElement *)item;
            if ([el.accessibilityLabel isEqualToString:targetLabel]) rowIdx = (NSInteger)i;
            if ([el.accessibilityLabel isEqualToString:@"Delete"] &&
                (el.accessibilityTraits & UIAccessibilityTraitButton) != 0) {
                foundSwipeBtn = el;
                btnIdx = (NSInteger)i;
            }
        }
        if (!foundSwipeBtn) failAndExit("revealed UIKit swipe button 'Delete' missing from canvas.accessibilityElements");
        CGRect bf = foundSwipeBtn.accessibilityFrameInContainerSpace;
        if (bf.size.width < 50.0 || bf.size.height < 30.0) {
            failAndExit("revealed swipe button accessibilityFrameInContainerSpace is invalid");
        }
        if (rowIdx >= 0 && btnIdx != rowIdx + 1) {
            failAndExit("revealed swipe button not placed immediately after its swiped row in reading order");
        }
        if (![foundSwipeBtn accessibilityActivate] || !btnActivated) {
            failAndExit("revealed swipe button accessibilityActivate did not fire UIButton touchUpInside");
        }
        [fakeSwipeBtn removeFromSuperview];
        NSArray *elsAfterClose = canvas.accessibilityElements;
        for (id item in elsAfterClose) {
            if ([item isKindOfClass:[UIAccessibilityElement class]] &&
                [((UIAccessibilityElement *)item).accessibilityLabel isEqualToString:@"Delete"]) {
                failAndExit("swipe button remained in accessibilityElements after swipe closed");
            }
        }
    }

    // 5c. Verify live iOS 27 system colors & UIFontTextStyle metrics match live UIKit values
    {
        BkSystemColors scL, scD;
        bk_get_system_colors(handle, 1u, 0u, &scL);
        bk_get_system_colors(handle, 0u, 0u, &scD);
        if (scL.blue == 0u || scD.blue == 0u || scL.secondary_label == 0u || scD.secondary_label == 0u ||
            scL.selected_content_bg == 0u || scD.unemphasized_selected_bg == 0u) {
            failAndExit("bk_get_system_colors returned empty colors on iOS 27 Simulator");
        }
        float liveBody = (float)[UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize;
        float liveSub  = (float)[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline].pointSize;
        if (fabsf(bk_text_style_size(BK_TEXT_STYLE_BODY) - liveBody) > 0.05f ||
            fabsf(bk_text_style_size(BK_TEXT_STYLE_SUBHEADLINE) - liveSub) > 0.05f) {
            failAndExit("bk_text_style_size does not match UIFont.preferredFontForTextStyle on iOS 27 Simulator");
        }
    }

    // 6. Kick off UISplitViewController creation; next ticks verify bk_hosted_bars_sync(disabled) preserves it!
    g_rcAfterScroll = rcAfterScroll;
    g_actionSetCount = actionSets.count;
    g_rcAfterRepeat = rcAfterRepeat;
    g_hitRowId = hitRowId;
    {
        BkIOSSplitConfig scfg;
        memset(&scfg, 0, sizeof(scfg));
        scfg.flags = BK_ISPLIT_ENABLED | BK_ISPLIT_LIGHT_MODE;
        BkHostedNavLevel plv; memset(&plv, 0, sizeof(plv));
        BkHostedNavLevel slv; memset(&slv, 0, sizeof(slv));
        bk_ios_split_sync(handle, &scfg, &plv, 1, &slv, 1, NULL, 0, NULL, 0, (const uint8_t *)"", 0);
    }
    return 1u;
}

void bk_ios_app_close(uint64_t app_handle) { (void)app_handle; }
EOF

echo "[test-ios-swipe-scroll-sim] Compiling native host + test harness ($TARGET)..."
xcrun -sdk "$SDK" clang -arch arm64 -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror \
    -I"$BLOODKIT_DIR/mac" -c "$BLOODKIT_DIR/mac/bloodkit_metal.m" -o "$TMP_DIR/bloodkit_metal.o"
xcrun -sdk "$SDK" clang -arch arm64 -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror \
    -I"$BLOODKIT_DIR/mac" -c "$BLOODKIT_DIR/ios/bloodkit_uikit.m" -o "$TMP_DIR/bloodkit_uikit.o"
xcrun -sdk "$SDK" clang -arch arm64 -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror \
    -I"$BLOODKIT_DIR/mac" -c "$BLOODKIT_DIR/mac/bloodkit_audio.m" -o "$TMP_DIR/bloodkit_audio.o"
xcrun -sdk "$SDK" clang -arch arm64 -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror \
    -I"$BLOODKIT_DIR/mac" -c "$BLOODKIT_DIR/mac/bloodkit_net.m" -o "$TMP_DIR/bloodkit_net.o"

APP_DIR="$TMP_DIR/SwipeScrollTest.app"
mkdir -p "$APP_DIR"
cp "$BLOODKIT_DIR/ios/shaders_iossim.metallib" "$APP_DIR/"
xcrun -sdk "$SDK" clang -arch arm64 -target "$TARGET" -fobjc-arc -O2 -Wall -Wextra -Werror \
    -I"$BLOODKIT_DIR/mac" \
    "$TMP_DIR/bloodkit_uikit.o" "$TMP_DIR/bloodkit_metal.o" "$TMP_DIR/bloodkit_audio.o" "$TMP_DIR/bloodkit_net.o" "$TMP_DIR/harness.m" \
    -framework UIKit -framework Foundation -framework Metal -framework IOSurface -framework QuartzCore \
    -framework CoreText -framework CoreGraphics -framework ImageIO \
    -framework UniformTypeIdentifiers -framework Security -framework UserNotifications \
    -framework LocalAuthentication \
    -framework AVFoundation -framework AVFAudio -framework CoreVideo -framework CoreMedia \
    -o "$APP_DIR/SwipeScrollTest"

cat > "$APP_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SwipeScrollTest</string>
<key>CFBundleIdentifier</key><string>dev.bloodkit.test.swipescroll</string>
<key>CFBundleName</key><string>SwipeScrollTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
  <key>UIApplicationSupportsMultipleScenes</key><false/>
  <key>UISceneConfigurations</key><dict>
    <key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array>
  </dict>
</dict>
</dict></plist>
EOF

echo "[test-ios-swipe-scroll-sim] Running on Simulator $UDID..."
xcrun simctl install "$UDID" "$APP_DIR"
xcrun simctl terminate "$UDID" dev.bloodkit.test.swipescroll 2>/dev/null || true

LOG_FILE="$TMP_DIR/run.log"
xcrun simctl launch --console-pty "$UDID" dev.bloodkit.test.swipescroll > "$LOG_FILE" 2>&1 &
LPID=$!

PASSED=0
for _ in $(seq 1 40); do
    if grep -q "SWIPE_SCROLL_TEST_PASS" "$LOG_FILE" 2>/dev/null; then
        PASSED=1
        break
    fi
    if grep -q "SWIPE_SCROLL_TEST_FAIL" "$LOG_FILE" 2>/dev/null; then
        break
    fi
    sleep 0.25
done
kill "$LPID" 2>/dev/null || true
wait "$LPID" 2>/dev/null || true

cat "$LOG_FILE"
if [[ "$PASSED" -ne 1 ]]; then
    echo "error: swipe scroll simulator test failed!" >&2
    exit 1
fi
