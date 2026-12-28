#!/usr/bin/env bash
# One matched UIKit/BloodKit pair per round, for the requested tile mode(s).
# BK_TILED_SCROLL=0 ./scripts/bench-ios-scenarios.sh --udid UUID [--runs 3] [--out DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BENCH_DIR="$ROOT/scripts/bench-ios-scenarios"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"

UDID=""
RUNS=3
TILES="${BK_TILED_SCROLL-1}"
OUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="$2"; shift 2 ;;
        --runs) RUNS="$2"; shift 2 ;;
        --tiles) TILES="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ ! "$UDID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ||
      ! "$RUNS" =~ ^[1-9][0-9]*$ || ! "$TILES" =~ ^(0|1|both)$ ]]; then
    echo "Usage: $0 --udid UUID [--runs N] [--tiles 0|1|both] [--out DIR]" >&2
    exit 2
fi
xcrun simctl spawn "$UDID" /usr/bin/true

BK_ID="dev.bloodkit.bench.scenarios.bk"
UI_ID="dev.bloodkit.bench.scenarios.uikit"

TMP_DIR="$(mktemp -d /tmp/bk_ios_scenarios.XXXXXX)"
cleanup() {
    xcrun simctl terminate "$UDID" "$BK_ID" >/dev/null 2>&1 || true
    xcrun simctl terminate "$UDID" "$UI_ID" >/dev/null 2>&1 || true
    xcrun simctl uninstall "$UDID" "$BK_ID" >/dev/null 2>&1 || true
    xcrun simctl uninstall "$UDID" "$UI_ID" >/dev/null 2>&1 || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

OUT="${OUT:-$ROOT/build/bench-ios-scenarios}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

TARGET="arm64-apple-ios17.4-simulator"
SDK="iphonesimulator"

# 1. Build BloodKit app (release) + shared driver.m
echo "Building BloodKit scenario benchmark app ($TARGET) ..."
WS="$TMP_DIR/ws"
mkdir -p "$WS/iosbench/src"
cp -R "$ROOT/bloodkit" "$WS/bloodkit"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "iosbench"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$BENCH_DIR/bloodkit_app/package.blood" "$WS/iosbench/package.blood"
cp "$BENCH_DIR/bloodkit_app/src/app.blood" "$WS/iosbench/src/app.blood"
"$ROOT/scripts/gen-entry.sh" "$WS/iosbench" iosbench IOSBenchBK "$BK_ID" >/dev/null

(cd "$WS" && "$BLOOD" build iosbench.main --release --target "$TARGET" --emit staticlib -o "$TMP_DIR/libapp.a")

BK="$WS/bloodkit"
OBJ_BK="$TMP_DIR/obj_bk"
mkdir -p "$OBJ_BK"
pids=()
for f in "$BK/mac/bloodkit_metal.m" "$BK/ios/bloodkit_uikit.m" "$BK/mac/bloodkit_audio.m" "$BK/mac/bloodkit_net.m" "$BK/mac/bloodkit_path.m" "$BK/mac/bloodkit_dev.m" "$BENCH_DIR/driver.m"; do
    xcrun --sdk "$SDK" clang -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror \
        -I"$BK/mac" -c "$f" -o "$OBJ_BK/$(basename "$f" .m).o" &
    pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done

BK_APP="$TMP_DIR/IOSBenchBK.app"
mkdir -p "$BK_APP"
FW=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics ImageIO UniformTypeIdentifiers Security UserNotifications \
         LocalAuthentication AVFoundation AVFAudio CoreVideo CoreMedia IOSurface; do
    FW+=(-framework "$f")
done
xcrun --sdk "$SDK" clang -target "$TARGET" -fobjc-arc -O2 -Wl,-dead_strip "$OBJ_BK"/*.o "$TMP_DIR/libapp.a" "${FW[@]}" -o "$BK_APP/IOSBenchBK"

cat > "$BK_APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>IOSBenchBK</string>
  <key>CFBundleIdentifier</key><string>$BK_ID</string>
  <key>CFBundleName</key><string>Items</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array></dict>
  </dict>
</dict></plist>
EOF
codesign --force --sign - "$BK_APP" 2>/dev/null

# 2. Build UIKit counterpart (-O2) + the exact same driver.m
echo "Building UIKit scenario benchmark app ($TARGET) ..."
UI_APP="$TMP_DIR/IOSBenchUIKit.app"
mkdir -p "$UI_APP"
xcrun --sdk "$SDK" clang -target "$TARGET" -fobjc-arc -O2 -Wl,-dead_strip -Wall -Wextra -Werror \
    "$BENCH_DIR/uikit_app/main.m" "$BENCH_DIR/driver.m" \
    -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics \
    -o "$UI_APP/IOSBenchUIKit"

cat > "$UI_APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>IOSBenchUIKit</string>
  <key>CFBundleIdentifier</key><string>$UI_ID</string>
  <key>CFBundleName</key><string>Items</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BenchSceneDelegate</string>
    </dict></array></dict>
  </dict>
</dict></plist>
EOF
codesign --force --sign - "$UI_APP" 2>/dev/null

# 3. Install both apps and run measurement suite
xcrun simctl install "$UDID" "$BK_APP"
xcrun simctl install "$UDID" "$UI_APP"

python3 "$BENCH_DIR/measure.py" \
    --udid "$UDID" \
    --bk-id "$BK_ID" \
    --uikit-id "$UI_ID" \
    --tiles "$TILES" \
    --runs "$RUNS" \
    --out "$OUT"
