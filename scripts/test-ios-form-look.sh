#!/usr/bin/env bash
# Looks at the rows and forms of a real BloodKit iPhone app on this Mac, without a simulator (Mac Catalyst, in the
# background): nothing lies on a row's picture, sliders and the icons of link rows have the app's tint, no text is cut
# off at the largest text size, and VoiceOver reads each row once and can go to the rows below the screen.
#
#   ./scripts/test-ios-form-look.sh
#   ... --ref REV     test BloodKit as it was at that commit
#   ... --cost        also say how many instructions a form that scrolls takes a frame
#   ... --out DIR     keep log.txt and the pictures of the pages there
#
# The last line is FORM_LOOK_PASS or FORM_LOOK_FAIL.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
REF="" ; OUT="" ; MORE=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) REF="$2"; shift 2 ;;
        --cost) MORE+=(--form-look-cost); shift ;;
        --out) OUT="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

ID=dev.bloodkit.test.formlook
TMP_DIR="$(mktemp -d /tmp/bk_form_look.XXXXXX)"
BIN="$TMP_DIR/FormLook.app/Contents/MacOS/FormLook"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"
OUT="${OUT:-$TMP_DIR/out}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"; rm -f "$OUT/log.txt" "$OUT/pid.txt"

# 1. A workspace of its own: BloodKit from here or from REF, and the test app.
WS="$TMP_DIR/ws"; BK="$WS/bloodkit"
mkdir -p "$WS/formlook/src" "$(dirname "$BIN")"
if [[ -n "$REF" ]]; then
    git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"
else
    cp -R "$ROOT/bloodkit" "$BK"
fi
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "formlook"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/formlook/' "$ROOT/examples/rows100k/package.blood" > "$WS/formlook/package.blood"
# Keep the caller's path out of the sed replacement and the Blood string literal.
ln -s "$OUT" "$TMP_DIR/pictures"
sed "s|@PICTURE@|$TMP_DIR/pictures/picture.png|" "$ROOT/scripts/form-look/app.blood" > "$WS/formlook/src/app.blood"
"$ROOT/scripts/gen-entry.sh" "$WS/formlook" formlook FormLook "$ID" >/dev/null

# 2. Build it for this Mac as a Catalyst app.
TARGET=arm64-apple-ios17.4-macabi
IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
FLAGS=(-isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks" -L "$IOS/usr/lib")
cp "$BK/mac/shaders.metallib" "$BK/ios/shaders_ios.metallib"
echo "Building the test app from ${REF:-this copy} ..."
(cd "$WS" && "$BLOOD" build formlook.main --release --target "$TARGET" --emit staticlib -o "$TMP_DIR/libapp.a")
pids=()
# What the host tells VoiceOver goes through the harness, which writes it down.
for f in "$BK/mac/bloodkit_metal.m" "$BK/ios/bloodkit_uikit.m" "$BK/mac/bloodkit_audio.m" "$BK/mac/bloodkit_net.m" "$BK/mac/bloodkit_path.m" "$ROOT/scripts/form-look/harness.m"; do
    xcrun --sdk macosx clang -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wno-deprecated-declarations -Wno-unused-command-line-argument \
        $([[ "$f" == */harness.m ]] || echo -DUIAccessibilityPostNotification=form_look_tell) \
        "${FLAGS[@]}" -I"$BK/mac" -c "$f" -o "$TMP_DIR/$(basename "$f" .m).o" &
    pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
FW=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics ImageIO UniformTypeIdentifiers Security UserNotifications \
         LocalAuthentication AVFoundation AVFAudio CoreVideo CoreMedia IOSurface; do FW+=(-framework "$f"); done
xcrun --sdk macosx clang -target "$TARGET" -fobjc-arc -Wno-unused-command-line-argument "${FLAGS[@]}" "$TMP_DIR"/*.o "$TMP_DIR/libapp.a" "${FW[@]}" -Wl,-U,_bk_native_scroll_peek -o "$BIN"
cat > "$TMP_DIR/FormLook.app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>FormLook</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>FormLook</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string></array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array></dict></dict>
</dict></plist>
EOF
codesign --force --sign - "$TMP_DIR/FormLook.app" 2>/dev/null

# 3. Run it behind the other windows, and wait for its last line.
source "$ROOT/scripts/lib-catalyst.sh"
run_catalyst_log "$TMP_DIR/FormLook.app" "$OUT/log.txt" 120 FORM_LOOK_PASS: FORM_LOOK_FAIL: \
    --form-look-out "$OUT" ${MORE[@]+"${MORE[@]}"}
