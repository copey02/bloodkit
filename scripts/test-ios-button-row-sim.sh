#!/usr/bin/env bash
# The host's measure of the buttons of s.button_row on an iPhone simulator, where the text size can change while the app runs
# (on Mac Catalyst it cannot): after a change it must say what an app says that starts with that size, or the texts are cut.
# It changes the simulator's text size and sets it back.
#   ./scripts/test-ios-button-row-sim.sh --udid UDID
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ "${1:-}" == "--udid" && -n "${2:-}" ]] || { echo "usage: $0 --udid UDID" >&2; exit 2; }
UDID="$2" ID=dev.bloodkit.test.buttonrow TARGET=arm64-apple-ios17.0-simulator
T="$(mktemp -d /tmp/bk_button_row.XXXXXX)"
WAS="$(xcrun simctl ui "$UDID" content_size)"
trap 'xcrun simctl ui "$UDID" content_size "$WAS" || true; xcrun simctl terminate "$UDID" $ID >/dev/null 2>&1 || true; xcrun simctl uninstall "$UDID" $ID >/dev/null 2>&1 || true; rm -rf "$T"' EXIT

cat > "$T/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#include "bloodkit_abi.h"

/// "name width x height" of each button, `kind` as bk_row_button_size has it.
static void measure(void) {
    NSString *at = UIApplication.sharedApplication.preferredContentSizeCategory;
    NSArray *all = @[@[@"Ag", @"", @0], @[@"Share", @"square.and.arrow.up", @0], @[@"Play", @"play.fill", @1], @[@"", @"star", @0],
                     @[@"Play", @"play.fill", @3], @[@"Share", @"square.and.arrow.up", @2], @[@"Download", @"arrow.down.circle", @2], @[@"Queue", @"", @2]];
    for (NSArray *b in all) {
        const char *t = [b[0] UTF8String], *s = [b[1] UTF8String];
        float w = 0, h = 0;
        bk_row_button_size((const uint8_t *)t, strlen(t), (const uint8_t *)s, strlen(s), [b[2] unsignedIntValue], &w, &h);
        fprintf(stderr, "%s %s,%s,%s %.0f x %.0f\n", at.UTF8String, t, s, [b[2] stringValue].UTF8String, w, h);
    }
    fprintf(stderr, "END\n");
}
uint64_t bk_ios_app_open(uint64_t handle) {
    (void)handle;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ measure(); });
    [NSNotificationCenter.defaultCenter addObserverForName:UIContentSizeCategoryDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        (void)n;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ measure(); });
    }];
    return 1;
}
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) { (void)app; (void)handle; (void)now; return 0; }
void bk_ios_app_close(uint64_t app) { (void)app; }
EOF

APP="$T/ButtonRow.app"
mkdir -p "$APP"
FW=()
for f in UIKit Foundation Metal IOSurface QuartzCore CoreGraphics CoreText ImageIO CoreHaptics UserNotifications UniformTypeIdentifiers \
         LocalAuthentication AVFoundation CoreMedia CoreVideo Security; do FW+=(-framework "$f"); done
xcrun --sdk iphonesimulator clang -target $TARGET -std=gnu23 -fobjc-arc -O2 -Wno-deprecated-declarations -I"$ROOT/bloodkit/mac" \
    "$ROOT/bloodkit/mac/bloodkit_metal.m" "$ROOT/bloodkit/ios/bloodkit_uikit.m" "$ROOT/bloodkit/mac/bloodkit_net.m" "$T/harness.m" "${FW[@]}" -o "$APP/ButtonRow"
cp "$ROOT/bloodkit/ios/shaders_iossim.metallib" "$APP/shaders.metallib"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>ButtonRow</string><key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>ButtonRow</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string><key>LSRequiresIPhoneOS</key><true/><key>UILaunchScreen</key><dict/></dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
xcrun simctl install "$UDID" "$APP"

# start LOG: a new app writes what it measures to LOG
start() { xcrun simctl launch --terminate-running-process --console "$UDID" $ID > "$1" 2>&1 & }
# measured LOG SIZE: what LOG says last, once that is at SIZE
measured() {
    local last
    for _ in $(seq 1 150); do
        # Only the app's own lines: simctl and the system write theirs in between and after them
        last="$(tr -d '\r' < "$1" | grep -aoE '(UICTContentSizeCategory[A-Za-z]* .*|END)$' | tail -n 9 || true)"
        [[ "$(grep -c "^UICTContentSizeCategory$2 " <<< "$last" || true)" == 8 && "$last" == *END ]] && { echo "$last"; return; }
        sleep 0.2
    done
    cat "$1" >&2; echo "BUTTON_ROW_FAIL: the app did not measure at $2" >&2; return 1
}
SIZES=(extra-extra-extra-large:XXXL accessibility-extra-large:AccessibilityXL large:L)
xcrun simctl ui "$UDID" content_size large
start "$T/changed.txt"; measured "$T/changed.txt" L > /dev/null
for s in "${SIZES[@]}"; do
    xcrun simctl ui "$UDID" content_size "${s%:*}"
    measured "$T/changed.txt" "${s#*:}" > "$T/changed-${s#*:}"
done
for s in "${SIZES[@]}"; do
    xcrun simctl ui "$UDID" content_size "${s%:*}"
    start "$T/fresh.txt"; measured "$T/fresh.txt" "${s#*:}" > "$T/fresh"
    diff "$T/fresh" "$T/changed-${s#*:}" || { echo "BUTTON_ROW_FAIL: after a change to ${s%:*} buttons are measured differently"; exit 1; }
    echo "ok   ${s%:*}: $(sed 's/^UICT[A-Za-z]* //; /END/d' "$T/fresh" | tr '\n' ';')"
done
echo "BUTTON_ROW_PASS"
