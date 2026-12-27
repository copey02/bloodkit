#!/usr/bin/env bash
# Automated iOS Simulator Regression Test for Tiled Scroll (iPhone):
#   1. Flick/scroll across 3,000 pt fills tiles synchronously ONLY at 256 pt tile boundaries
#      (zero 94%-empty displayLink spin; _displayLink stays paused!).
#   2. Decelerating onto an already-prefetched tile and calling scrollViewDidEndDecelerating:
#      NEVER evicts a visible tile.
#   3. didReceiveMemoryWarning clears hidden sub-surface tiles while preserving visible tiles.
#   4. A pressed row turns grey over its tile, and loses the grey again.
#
# Usage:
#   ./scripts/test-ios-tiled-scroll-sim.sh [--udid <SIM_UDID>]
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
    # Never touch independent BKCheck simulators!
    UDID="$(xcrun simctl list devices booted | grep -v 'BKCheck' | grep -i 'iPhone' | grep -v 'Duo' | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    if [[ -z "$UDID" ]]; then
        UDID="$(xcrun simctl list devices booted | grep -v 'BKCheck' | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    fi
fi
if [[ -z "$UDID" ]]; then
    echo "error: no booted iOS Simulator found." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/bk_ios_tiled_test.XXXXXX)"
trap 'xcrun simctl terminate "$UDID" dev.bloodkit.test.tiledscroll 2>/dev/null || true; xcrun simctl uninstall "$UDID" dev.bloodkit.test.tiledscroll 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT

SDK="iphonesimulator"
TARGET="arm64-apple-ios18.0-simulator"

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

static uint64_t g_handle = 0;
static uint32_t g_ticksTotal = 0;
static uint32_t g_tileWakeTicks = 0;
static uint32_t g_tilesCommitted = 0;
static int g_phase = 0;
static const uint32_t kScrollId = 4242u;

static UIView *findSubviewOfClassNamed(UIView *root, NSString *clsName) {
    if (!root) return nil;
    if ([NSStringFromClass([root class]) isEqualToString:clsName]) return root;
    for (UIView *sub in root.subviews) {
        UIView *f = findSubviewOfClassNamed(sub, clsName);
        if (f) return f;
    }
    return nil;
}

static void failAndExit(NSString *msg) {
    fprintf(stderr, "IOS_TILED_FAIL: %s\n", msg.UTF8String);
    fflush(stderr);
    exit(1);
}

static void syncTiledList(uint64_t handle, float w, float h, BOOL tileOnly) {
    if (!tileOnly) {
        BkNativeScrollRegion reg;
        memset(&reg, 0, sizeof(reg));
        reg.scroll_id = kScrollId;
        reg.x = 0.0f; reg.y = 0.0f; reg.w = w; reg.h = h;
        reg.clip_x = 0.0f; reg.clip_y = 0.0f; reg.clip_w = w; reg.clip_h = h;
        reg.content_w = w; reg.content_h = 20000.0f;
        reg.flags = BK_NSV_LIGHT_MODE | BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y;
        reg.z_index = 10;
        bk_native_scroll_sync(handle, &reg, 1, NULL, 0);

        BkAxNode rowNode;
        memset(&rowNode, 0, sizeof(rowNode));
        rowNode.id = 1001u;
        rowNode.role = 15u; // AX_ROLE_ROW
        rowNode.x = 16.0f; rowNode.y = 120.0f; rowNode.w = w - 32.0f; rowNode.h = 56.0f;
        rowNode.z_index = 20;
        const char *lbl = "Row #1";
        rowNode.label_off = 0; rowNode.label_len = (uint32_t)strlen(lbl);
        bk_set_a11y_nodes(handle, &rowNode, 1, (const uint8_t *)lbl, strlen(lbl));
    }

    BkScrollTileRequest reqs[16];
    uint32_t n = bk_scroll_tiles_begin(handle, kScrollId, 1u, w, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
    for (uint32_t i = 0; i < n; i++) {
        BkFrameHeader hdr;
        memset(&hdr, 0, sizeof(hdr));
        hdr.width_pt = reqs[i].width_pt;
        hdr.height_pt = reqs[i].height_pt;
        hdr.backing_scale = 3.0f;
        hdr.is_light_mode = 1.0f;
        hdr.era_progress = 5.0f;
        hdr.era_timeline = 1.0f;
        hdr.ui_layer_count[0] = 1u;

        BkUIInstance ui;
        memset(&ui, 0, sizeof(ui));
        ui.rect = (BkVec4){ 0.0f, 0.0f, reqs[i].width_pt * 3.0f, reqs[i].height_pt * 3.0f };
        ui.clip_rect = ui.rect;
        ui.fill_color = (BkVec4){ 0.95f, 0.96f, 0.98f, 1.0f };
        ui.fill_color_bottom = ui.fill_color;
        ui.params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
        ui.params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, 3.0f };

        (void)bk_scroll_tile_commit(handle, kScrollId, reqs[i].tile_x, reqs[i].tile_y, 1u,
                                    &hdr, &ui, 1, NULL, 0, NULL, 0, NULL, 0);
        g_tilesCommitted++;
    }
    bk_scroll_tiles_end(handle, kScrollId);

    if (!tileOnly) {
        BkFrameHeader fhdr;
        memset(&fhdr, 0, sizeof(fhdr));
        fhdr.width_pt = w; fhdr.height_pt = h; fhdr.backing_scale = 3.0f;
        fhdr.is_light_mode = 1.0f; fhdr.era_progress = 5.0f; fhdr.era_timeline = 1.0f;
        bk_present_frame(handle, &fhdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    }
}

static void runChecks(void);

uint64_t bk_ios_app_open(uint64_t win_handle) {
    g_handle = win_handle;
    bk_tiled_scroll_set_enabled(1u);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        runChecks();
    });
    return 1u;
}

uint32_t bk_ios_app_tick(uint64_t app_handle, uint64_t win_handle, double now_s) {
    (void)app_handle; (void)now_s;
    g_ticksTotal++;
    BkEvent evs[32];
    uint32_t nev = bk_poll_events(win_handle, evs, 32, 0u);
    BOOL allTileWake = (nev > 0u);
    for (uint32_t i = 0; i < nev; i++) {
        if (evs[i].kind != BK_EV_WAKE || evs[i].b != 1u) {
            allTileWake = NO;
            break;
        }
    }
    if (allTileWake) g_tileWakeTicks++;

    float w = 393.0f, h = 852.0f, s = 3.0f;
    bk_window_get_size(win_handle, &w, &h, &s);
    syncTiledList(win_handle, w, h, allTileWake);
    return 0u;
}

void bk_ios_app_close(uint64_t app_handle) { (void)app_handle; }

static void runChecks(void) {
    UIWindow *win = nil;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            win = ((UIWindowScene *)sc).windows.firstObject;
            if (win) break;
        }
    }
    if (!win) failAndExit(@"no UIWindow");
    UIView *canvas = findSubviewOfClassNamed(win, @"BKIOSCanvasView");
    UIScrollView *sv = (UIScrollView *)findSubviewOfClassNamed(win, @"BKIOSHostedScrollView");
    if (!canvas || !sv) failAndExit(@"missing BKIOSCanvasView or BKIOSHostedScrollView");

    NSDictionary *scrolls = [canvas valueForKey:@"_hostedScrolls"];
    id entry = scrolls[@(kScrollId)];
    if (!entry) failAndExit(@"missing BKIOSHostedScrollEntry");
    BKTiledScrollPool *pool = [entry valueForKey:@"tilePool"];
    if (!pool || pool.activeTileCount < 3u) {
        failAndExit([NSString stringWithFormat:@"initial tiles missing: count=%u", pool ? pool.activeTileCount : 0u]);
    }

    // 1. A pressed row turns grey at once, over the whole row and above its tile, and the grey goes away again
    BkAxNode row = { .id = 77u, .role = 15u, .flags = BK_AX_FLAG_PRESS_ROW, .z_index = 20, .x = 16.0f, .y = 122.0f, .w = 361.0f, .h = 52.0f,
                     .label_off = 0u, .label_len = 3u };
    bk_set_a11y_nodes(g_handle, &row, 1u, (const uint8_t *)"Row", 3u);
    ((void(*)(id, SEL, CGPoint))objc_msgSend)(canvas, NSSelectorFromString(@"showRowPressAtCanvasPoint:"), CGPointMake(120.0, 148.0));
    UIView *grey = [canvas valueForKey:@"_rowPress"], *tiles = [entry valueForKey:@"tileContainer"];
    CGRect at = grey ? [grey convertRect:grey.bounds toView:canvas] : CGRectNull;
    if (grey.superview != sv || grey.alpha < 0.99 || !CGRectEqualToRect(at, CGRectMake(16.0, 122.0, 361.0, 52.0)) ||
        [sv.subviews indexOfObject:grey] <= [sv.subviews indexOfObject:tiles]) {
        failAndExit([NSString stringWithFormat:@"a pressed row is not grey (view=%@ at=%@)", grey, NSStringFromCGRect(at)]);
    }
    ((void(*)(id, SEL, BOOL))objc_msgSend)(canvas, NSSelectorFromString(@"endRowPress:"), NO);
    if (grey.superview) failAndExit(@"the grey of a pressed row stayed");

    // 2. Wait for idle displayLink pause, then simulate 100 smooth 30pt scroll steps (3,000 pt total)
    CADisplayLink *dl = [canvas valueForKey:@"_displayLink"];
    if (g_phase == 0) {
        g_phase = 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.95 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            runChecks();
        });
        return;
    }

    if (!dl || !dl.paused) {
        failAndExit(@"expected _displayLink paused at idle before scroll");
    }

    uint32_t ticksBefore = g_ticksTotal;
    uint32_t wakeBefore = g_tileWakeTicks;
    uint32_t tilesBefore = g_tilesCommitted;

    for (int step = 1; step <= 100; step++) {
        sv.contentOffset = CGPointMake(0.0, (CGFloat)(step * 30.0));
        [canvas performSelector:@selector(scrollViewDidScroll:) withObject:sv];
    }

    uint32_t deltaTicks = g_ticksTotal - ticksBefore;
    uint32_t deltaWake = g_tileWakeTicks - wakeBefore;
    uint32_t deltaTiles = g_tilesCommitted - tilesBefore;

    // 3,000 pt / 256 pt = ~12 tiles -> ticks MUST be ~11-16 (NOT 100!), and _displayLink MUST stay paused!
    if (deltaTicks == 0u || deltaTicks > 24u) {
        failAndExit([NSString stringWithFormat:@"wasted ticks during 100-step 3000pt scroll: ticks=%u wake=%u tiles=%u (expected <=24)",
                     deltaTicks, deltaWake, deltaTiles]);
    }
    if (deltaWake != deltaTicks) {
        failAndExit([NSString stringWithFormat:@"expected all scroll ticks to be tile-only wakes (wake=%u vs ticks=%u)",
                     deltaWake, deltaTicks]);
    }
    if (!dl.paused) {
        failAndExit(@"_displayLink was unpaused during tiled scroll (would spin 120Hz for 0.75s!)");
    }

    // 3. Decelerate slightly further into already-prefetched tile and trigger scrollViewDidEndDecelerating:
    //    ALL visible tiles must remain present (0 evicted visible tiles)!
    sv.contentOffset = CGPointMake(0.0, 3040.0);
    [canvas performSelector:@selector(scrollViewDidScroll:) withObject:sv];
    [canvas performSelector:@selector(scrollViewDidEndDecelerating:) withObject:sv];

    CGRect visR = CGRectMake(sv.contentOffset.x, sv.contentOffset.y, sv.bounds.size.width, sv.bounds.size.height);
    uint32_t needsAfterStop = [pool checkNeedsFillForVisibleRect:visR contentSize:sv.contentSize scale:3.0
                                                            velX:0.0f velY:0.0f outDirtyY0:NULL outDirtyY1:NULL];
    if (needsAfterStop != 0u) {
        failAndExit([NSString stringWithFormat:@"scrollViewDidEndDecelerating evicted a visible tile! needs=%u active=%u",
                     needsAfterStop, pool.activeTileCount]);
    }

    // 4. Memory warning trims visible pool cleanly without evicting visible tiles; clearVisible=YES clears all
    [win.rootViewController didReceiveMemoryWarning];
    uint32_t needsAfterWarn = [pool checkNeedsFillForVisibleRect:visR contentSize:sv.contentSize scale:3.0
                                                            velX:0.0f velY:0.0f outDirtyY0:NULL outDirtyY1:NULL];
    if (needsAfterWarn != 0u) {
        failAndExit(@"didReceiveMemoryWarning evicted visible tiles on active surface!");
    }
    // In the background too, what is on screen stays (iOS takes its picture for the app switcher); a page nobody sees gives up all.
    SEL reclaim = NSSelectorFromString(@"reclaimTiledScrollMemory");
    ((void(*)(id, SEL))objc_msgSend)(canvas, reclaim);
    if ([pool checkNeedsFillForVisibleRect:visR contentSize:sv.contentSize scale:3.0 velX:0.0f velY:0.0f outDirtyY0:NULL outDirtyY1:NULL] != 0u) {
        failAndExit(@"background reclaim evicted visible tiles");
    }
    ((UIView *)canvas).hidden = YES;
    ((void(*)(id, SEL))objc_msgSend)(canvas, reclaim);
    if (pool.activeTileCount != 0u) {
        failAndExit([NSString stringWithFormat:@"reclaim of a hidden page left %u active tiles", pool.activeTileCount]);
    }

    fprintf(stderr, "IOS_TILED_PASS: tap_hl=ok steps=100 ticks=%u tile_wakes=%u tiles=%u dl_paused=1 trim_stop=ok mem_warn=ok\n",
            deltaTicks, deltaWake, deltaTiles);
    fflush(stderr);
    exit(0);
}
EOF

APP_DIR="$TMP_DIR/TiledScrollTest.app"
mkdir -p "$APP_DIR"
cp "$BLOODKIT_DIR/ios/shaders_iossim.metallib" "$APP_DIR/"
cat > "$APP_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>TiledScrollTest</string>
  <key>CFBundleIdentifier</key><string>dev.bloodkit.test.tiledscroll</string>
  <key>CFBundleName</key><string>TiledScrollTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UIApplicationSceneManifest</key>
  <dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key>
    <dict>
      <key>UIWindowSceneSessionRoleApplication</key>
      <array>
        <dict>
          <key>UISceneConfigurationName</key><string>Default Configuration</string>
          <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
        </dict>
      </array>
    </dict>
  </dict>
  <key>UILaunchScreen</key><dict/>
</dict>
</plist>
EOF

SDK_PATH="$(xcrun --sdk "$SDK" --show-sdk-path)"
xcrun --sdk "$SDK" clang -arch arm64 -target "$TARGET" -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions \
    -isysroot "$SDK_PATH" \
    -I"$BLOODKIT_DIR/mac" -I"$BLOODKIT_DIR/ios" \
    "$TMP_DIR/harness.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
    "$BLOODKIT_DIR/ios/bloodkit_uikit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    -framework UIKit -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework CoreImage -framework CoreVideo -framework IOSurface \
    -framework AVFoundation -framework AVFAudio -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework ImageIO \
    -framework CoreMedia -framework Security -framework LocalAuthentication \
    -o "$APP_DIR/TiledScrollTest"

xcrun simctl install "$UDID" "$APP_DIR"
xcrun simctl terminate "$UDID" dev.bloodkit.test.tiledscroll 2>/dev/null || true

LOG_FILE="$TMP_DIR/run.log"
xcrun simctl launch --console-pty "$UDID" dev.bloodkit.test.tiledscroll > "$LOG_FILE" 2>&1 &
LPID=$!
PASSED=0
for _ in $(seq 1 40); do
    if grep -q "IOS_TILED_PASS:" "$LOG_FILE" 2>/dev/null; then
        PASSED=1
        break
    fi
    if grep -q "IOS_TILED_FAIL:" "$LOG_FILE" 2>/dev/null; then
        break
    fi
    sleep 0.25
done
kill "$LPID" 2>/dev/null || true
wait "$LPID" 2>/dev/null || true

cat "$LOG_FILE"
if [[ "$PASSED" -ne 1 ]]; then
    echo "FAIL: iOS tiled scroll regression test did not pass!" >&2
    exit 1
fi
echo "ALL_IOS_TILED_SCROLL_TESTS_PASSED"
