# Sourced by the test scripts that run the iPhone host on this Mac without a simulator (Mac Catalyst).

# build_catalyst WS PKG NAME BUNDLE_ID HARNESS.m : builds the app PKG of the workspace WS, with the harness linked in, to
# WS/NAME.app. WS has copies of bloodkit and scripts.
build_catalyst() {
    local WS="$1" PKG="$2" NAME="$3" ID="$4" HARNESS="$5"
    local BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
    local BK="$WS/bloodkit" TARGET=arm64-apple-ios17.4-macabi OBJ="$WS/obj" APP="$WS/$NAME.app"
    local IOS; IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    local FLAGS=(-isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks" -L "$IOS/usr/lib") FW=() pids=() f p
    mkdir -p "$OBJ" "$APP/Contents/MacOS"
    "$WS/scripts/gen-entry.sh" "$WS/$PKG" "$PKG" "$NAME" "$ID"
    cp "$BK/mac/shaders.metallib" "$BK/ios/shaders_ios.metallib"
    (cd "$WS" && "$BLOOD" build "$PKG.main" --release --target "$TARGET" --emit staticlib -o "$WS/libapp.a")
    for f in "$BK/mac/bloodkit_metal.m" "$BK/ios/bloodkit_uikit.m" "$BK/mac/bloodkit_audio.m" "$BK/mac/bloodkit_net.m" "$BK/mac/bloodkit_path.m" "$HARNESS"; do
        xcrun --sdk macosx clang -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wno-deprecated-declarations -Wno-unused-command-line-argument \
            "${FLAGS[@]}" -I"$BK/mac" -c "$f" -o "$OBJ/$(basename "$f" .m).o" &
        pids+=($!)
    done
    for p in "${pids[@]}"; do wait "$p"; done
    for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics ImageIO UniformTypeIdentifiers Security UserNotifications \
             LocalAuthentication AVFoundation AVFAudio CoreVideo CoreMedia IOSurface; do FW+=(-framework "$f"); done
    xcrun --sdk macosx clang -target "$TARGET" -fobjc-arc -Wno-unused-command-line-argument "${FLAGS[@]}" "$OBJ"/*.o "$WS/libapp.a" "${FW[@]}" -o "$APP/Contents/MacOS/$NAME"
    cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array></dict></dict>
</dict></plist>
PLIST
    codesign --force --sign - "$APP" 2>/dev/null
}

# Each test builds its own copy. The tiled tests rename the bundle, keeping
# the executable name. WorkTest stays open after logging its result.
stop_catalyst_test() {
    local app="$1" name="${1##*/}" pid exe
    name="${2:-${name%.app}}"
    for pid in $(pgrep -x "$name" 2>/dev/null); do
        exe="$(ps -ww -o comm= -p "$pid" 2>/dev/null)" || continue
        if [[ "$exe" -ef "$app/Contents/MacOS/$name" ]]; then kill "$pid" 2>/dev/null || true; fi
    done
}

# Start only. The tiled tests need all their copies running before they wait.
start_catalyst_test() {
    local app="$1" args reply
    shift
    if command -v cua-driver >/dev/null; then
        # launch_app starts a fresh instance in the background. Encode --out and
        # other caller-provided paths as arguments, including quotes and spaces.
        args="$(/usr/bin/python3 -c 'import json, sys
print(json.dumps(dict(name=sys.argv[1], creates_new_application_instance=True,
                      session="bktest", additional_arguments=sys.argv[2:])))' "$app" "$@")" || return 1
        if ! reply="$(cua-driver call launch_app "$args")"; then
            echo "Could not launch $app: $reply" >&2
            return 1
        fi
        # The fixture can pass its own checks even when it took focus.
        if [[ "$(plutil -extract self_activation_suppressed raw -o - - <<<"$reply" 2>/dev/null)" == false ]]; then
            echo "$app took focus during a background test." >&2
            return 1
        fi
    else
        open -g -n "$app" --args "$@" || return 1
    fi
}

wait_catalyst_test() {
    local app="$1" log="$2" limit="$3" pass="$4" fail="$5" i
    for ((i=0; i<limit; i++)); do
        grep -Eq "^($pass|$fail)" "$log" 2>/dev/null && break
        sleep 1
    done
    cat "$log" 2>/dev/null || true
    if grep -Eq "^$fail" "$log" 2>/dev/null; then return 1; fi
    if ! grep -Eq "^$pass" "$log" 2>/dev/null; then
        echo "No result from $app after $limit seconds." >&2
        return 1
    fi
}

# run_catalyst_log APP LOG LIMIT PASS FAIL [ARG...] waits for a harness result.
# Handle signals in the caller's shell, before its EXIT trap removes the bundle
# that identifies this copy of the app.
run_catalyst_log() {
    local app="$1" log="$2" limit="$3" pass="$4" fail="$5" result=0
    shift 5
    rm -f "$log" || return 1
    trap 'stop_catalyst_test "$app"; exit 1' HUP INT TERM
    start_catalyst_test "$app" "$@" && wait_catalyst_test "$app" "$log" "$limit" "$pass" "$fail" || result=$?
    stop_catalyst_test "$app"
    trap - HUP INT TERM
    return "$result"
}

# run_catalyst APP LOG PREFIX SECONDS [ARG...] for harnesses that take --test-out.
run_catalyst() {
    local app="$1" log="$2" prefix="$3" limit="$4"
    shift 4
    run_catalyst_log "$app" "$log" "$limit" "${prefix}PASS$" "${prefix}FAIL" --test-out "$log" "$@"
}
