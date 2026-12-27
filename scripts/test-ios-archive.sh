#!/bin/bash
# Tests `bk archive ios`: mistakes stop it before anything compiles, and a new app becomes a complete .xcarchive.
# Works offline, without an Apple account, a simulator or a window. Takes less than a minute.
#
# Usage: ./scripts/test-ios-archive.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(cd "$(mktemp -d /tmp/bk_archive_test.XXXXXX)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
export BLOOD_CACHE_DIR="$TMP/blood-cache" TMPDIR="$TMP"
unset CODESIGN_IDENTITY
PASSED=0

ok() { PASSED=$((PASSED + 1)); echo "ok    $1"; }
fail() { echo "FAIL  $1"; echo "BK_IOS_ARCHIVE_FAIL"; exit 1; }
same() { [[ "$2" == "$3" ]] || fail "$1: expected '$3', got '$2'"; ok "$1"; }  # same <name> <value> <expected>

png() {  # png <file> <width> <height> [rgba]
    /usr/bin/python3 -I - "$@" <<'PY'
import struct, sys, zlib
path, w, h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
alpha = len(sys.argv) > 4
def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
rows = (b"\0" + (b"\x14\x78\xc8" + b"\xff" * alpha) * w) * h
with open(path, "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6 if alpha else 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
PY
}

cd "$TMP"
"$ROOT/bin/bk" new "Field Notes" com.example.fieldnotes app > new.log
png icon.png 1024 1024
png alpha.png 1024 1024 rgba
png small.png 512 512
png wide.png 1024 512
sips -s format jpeg icon.png --out jpeg.png > sips.log 2>&1
echo "not a picture" > text.png
echo "<plist><dict>" > broken.plist
echo "word" > word.plist
echo '<plist version="1.0"><array/></plist>' > array.plist
cat > good.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- codesign itself refuses comments -->
    <key>com.apple.security.application-groups</key>
    <array><string>group.com.example.fieldnotes</string></array>
</dict>
</plist>
EOF
cd app

# --- Mistakes, with a compiler that tells when it was called ---

printf '#!/bin/bash\ntouch "%s"\nexit 1\n' "$TMP/compiled" > "$TMP/no-blood"
chmod +x "$TMP/no-blood"

refuse() {  # refuse <name> <text in the output> <arguments...>
    local name="$1" text="$2" rc=0
    shift 2
    BLOOD="$TMP/no-blood" ./bin/bk archive ios "$@" > "$TMP/refuse.log" 2>&1 || rc=$?
    if [[ "$rc" -eq 0 || "$(cat "$TMP/refuse.log")" != *"$text"* ]]; then
        cat "$TMP/refuse.log"
        fail "$name: exit code $rc, expected an error with '$text'"
    fi
    [[ ! -e "$TMP/compiled" ]] || fail "$name: it started to compile"
    [[ ! -e build ]] || fail "$name: it left a build folder"
    ok "$name"
}

V=(--version 1.2.3) B=(--build 42) I=(--icon "$TMP/icon.png")
refuse "no version" "needs --version" "${B[@]}" "${I[@]}"
refuse "no build number" "needs --build" "${V[@]}" "${I[@]}"
refuse "no icon" "placeholder icon" "${V[@]}" "${B[@]}"
refuse "version without a value" "--version requires a value" "${B[@]}" "${I[@]}" --version
refuse "version followed by an option" "--version requires a value" --version "${B[@]}" "${I[@]}"
refuse "empty version" "--version requires a value" --version "" "${B[@]}" "${I[@]}"
for bad in 1.2.3.4 v1.2 1.2-beta 1. .1 1..2 "1 2" $'1.2\n3' 1234567890.12345678; do
    refuse "version '$bad'" "error: --version needs" --version "$bad" "${B[@]}" "${I[@]}"
done
for bad in abc 1.2.3.4 7b 1,2 '<7>'; do
    refuse "build number '$bad'" "error: --build needs" "${V[@]}" --build "$bad" "${I[@]}"
done
refuse "missing icon" "there is no icon file" "${V[@]}" "${B[@]}" --icon "$TMP/nope.png"
refuse "small icon" "is 512x512" "${V[@]}" "${B[@]}" --icon "$TMP/small.png"
refuse "wide icon" "is 1024x512" "${V[@]}" "${B[@]}" --icon "$TMP/wide.png"
refuse "JPEG named .png" "is not a PNG" "${V[@]}" "${B[@]}" --icon "$TMP/jpeg.png"
refuse "text named .png" "is not a PNG" "${V[@]}" "${B[@]}" --icon "$TMP/text.png"
refuse "BloodKit's own icon" "placeholder icon" "${V[@]}" "${B[@]}" --icon "$ROOT/assets/icon.svg"
refuse "missing entitlements" "there is no entitlements file" "${V[@]}" "${B[@]}" "${I[@]}" --entitlements "$TMP/nope.plist"
for bad in broken word array; do
    refuse "entitlements: $bad" "is not a property list with a dictionary" \
        "${V[@]}" "${B[@]}" "${I[@]}" --entitlements "$TMP/$bad.plist"
done
refuse "simulator" "without --sim" "${V[@]}" "${B[@]}" "${I[@]}" --sim
refuse "run" "without --run" "${V[@]}" "${B[@]}" "${I[@]}" --run

# --- A whole archive ---

if ! ./bin/bk archive ios "${V[@]}" "${B[@]}" --icon ../icon.png --entitlements ../good.plist --accent 8B3DFF \
    --background-audio --out-dir ../out > "$TMP/archive.log" 2>&1; then
    cat "$TMP/archive.log"
    fail "archive"
fi
ok "archive"
ARCHIVE="$TMP/out/Field Notes.xcarchive"
BUNDLE="$ARCHIVE/Products/Applications/Field Notes.app"
BIN="$BUNDLE/Field Notes"
DSYM="$ARCHIVE/dSYMs/Field Notes.dSYM"
get() { plutil -extract "$2" raw "$1/Info.plist" 2>/dev/null || echo missing; }  # get <folder> <key>
list() { plutil -extract "$2" json -o - "$1/Info.plist"; }

same "only the archive in the output folder" "$(ls "$TMP/out")" "Field Notes.xcarchive"
same "archive layout" "$(ls "$ARCHIVE" | LC_ALL=C sort | tr '\n' ' ')" "Info.plist Products dSYMs "
plutil -lint -s "$ARCHIVE/Info.plist" "$BUNDLE/Info.plist"

same "ArchiveVersion" "$(get "$ARCHIVE" ArchiveVersion)" 2
same "CreationDate is a date" "$(plutil -type CreationDate "$ARCHIVE/Info.plist")" date
same "Name" "$(get "$ARCHIVE" Name)" "Field Notes"
same "SchemeName" "$(get "$ARCHIVE" SchemeName)" "Field Notes"
same "ApplicationPath" "$(get "$ARCHIVE" ApplicationProperties.ApplicationPath)" "Applications/Field Notes.app"
same "SigningIdentity" "$(get "$ARCHIVE" ApplicationProperties.SigningIdentity)" -
for key in CFBundleIdentifier=com.example.fieldnotes CFBundleShortVersionString=1.2.3 CFBundleVersion=42; do
    same "app: ${key%%=*}" "$(get "$BUNDLE" "${key%%=*}")" "${key#*=}"
    same "archive: ${key%%=*}" "$(get "$ARCHIVE" "ApplicationProperties.${key%%=*}")" "${key#*=}"
done

same "MinimumOSVersion" "$(get "$BUNDLE" MinimumOSVersion)" 17.4
same "Mach-O minos" "$(xcrun vtool -show-build "$BIN" | awk '$1 == "minos" { print $2 }')" 17.4
same "Mach-O platform" "$(xcrun vtool -show-build "$BIN" | awk '$1 == "platform" { print $2 }')" IOS
same "CFBundleSupportedPlatforms" "$(list "$BUNDLE" CFBundleSupportedPlatforms)" '["iPhoneOS"]'
same "UIRequiredDeviceCapabilities" "$(list "$BUNDLE" UIRequiredDeviceCapabilities)" '["arm64"]'
same "UIBackgroundModes" "$(list "$BUNDLE" UIBackgroundModes)" '["audio"]'
same "iPad orientations" "$(list "$BUNDLE" UISupportedInterfaceOrientations~ipad | tr -d '[]"' | tr , '\n' | sort | tr '\n' ' ')" \
    "UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown "

for key in DTXcode DTXcodeBuild DTSDKName DTSDKBuild DTPlatformName DTPlatformVersion DTPlatformBuild DTCompiler BuildMachineOSBuild; do
    value="$(get "$BUNDLE" "$key")"
    [[ -n "$value" && "$value" != missing && "$value" != *'$'* ]] || fail "$key is '$value'"
    ok "$key ($value)"
done
same "DTXcodeBuild is the active Xcode" "$(get "$BUNDLE" DTXcodeBuild)" "$(xcodebuild -version | awk '/^Build/ { print $3 }')"
same "DTSDKBuild is the active SDK" "$(get "$BUNDLE" DTSDKBuild)" "$(xcrun --sdk iphoneos --show-sdk-build-version)"
same "BuildMachineOSBuild is this Mac" "$(get "$BUNDLE" BuildMachineOSBuild)" "$(sw_vers -buildVersion)"

xcrun assetutil -I "$BUNDLE/Assets.car" > "$TMP/assets.json"
/usr/bin/python3 -I - "$TMP/assets.json" <<'PY' || fail "Assets.car"
import json, sys
with open(sys.argv[1]) as f:
    assets = json.load(f)
icons = {a["Idiom"] for a in assets if a.get("AssetType") == "Icon Image" and a["Name"] == "AppIcon" and a["PixelWidth"] == 1024}
assert icons == {"phone", "pad"}, icons
assert any(a.get("Name") == "AccentColor" for a in assets), "no accent colour"
assert assets[0]["PlatformVersion"] == "17.4", assets[0]
PY
ok "Assets.car has the icon for iPhone and iPad, and the accent colour"
for key in CFBundleIcons CFBundleIcons~ipad; do
    same "$key" "$(get "$BUNDLE" "$key.CFBundlePrimaryIcon.CFBundleIconName")" AppIcon
done
for icon in AppIcon60x60@2x.png AppIcon76x76@2x~ipad.png; do [[ -s "$BUNDLE/$icon" ]] || fail "no $icon"; done
ok "icon files beside the catalogue"

UUID="$(xcrun dwarfdump --uuid "$BIN" | awk '{ print $2 }')"
[[ -n "$UUID" ]] || fail "the app has no UUID"
same "dSYM UUID" "$(xcrun dwarfdump --uuid "$DSYM" | awk '{ print $2 }')" "$UUID"
xcrun dwarfdump --show-sources "$DSYM" > "$TMP/sources"
grep -q 'state\.blood' "$TMP/sources" || fail "the dSYM doesn't know the app's Blood source"
grep -q 'bloodkit_uikit\.m' "$TMP/sources" || fail "the dSYM doesn't know the native host"
ok "dSYM has the lines of Blood and native code"
xcrun nm -ap "$BIN" > "$TMP/symbols"
if grep -q ' OSO ' "$TMP/symbols"; then fail "the app still points at object files on this Mac"; fi
ok "app has no debug map"

same "PrivacyInfo.xcprivacy" "$(plutil -convert json -o - "$BUNDLE/PrivacyInfo.xcprivacy" | /usr/bin/python3 -I -c '
import json, sys
types = json.load(sys.stdin)["NSPrivacyAccessedAPITypes"]
print(*sorted(t["NSPrivacyAccessedAPIType"][28:] + "=" + "+".join(t["NSPrivacyAccessedAPITypeReasons"]) for t in types))')" \
    "FileTimestamp=C617.1+3B52.1 UserDefaults=CA92.1"
# A new use of these APIs, in BloodKit or Blood, needs a reason in the manifest
xcrun nm -u "$BIN" > "$TMP/imports"
if grep -E '_(mach_absolute_time|f?statv?fs|f?getattrlist(at|bulk)?|NSURLVolume.*|NSFileSystem(Free)?Size|NSFile(Creation|Modification)Date|NSURL(Creation|ContentModification)DateKey)$' "$TMP/imports"; then
    fail "the app uses an API that the privacy manifest doesn't declare"
fi
strings -a "$BIN" > "$TMP/strings"
if grep -xE 'systemUptime|activeInputModes|fileModificationDate' "$TMP/strings"; then
    fail "the app uses a method that the privacy manifest doesn't declare"
fi
ok "no API outside the privacy manifest"

codesign --verify --strict "$BUNDLE" || fail "signature"
ok "signature"
codesign -d --entitlements - --xml "$BUNDLE" > "$TMP/signed.plist" 2>/dev/null
same "entitlements" "$(plutil -convert json -o - "$TMP/signed.plist")" "$(plutil -convert json -o - "$TMP/good.plist")"

# --- The same app again ---

touch "$ARCHIVE/old"
if BLOOD="$TMP/no-blood" ./bin/bk archive ios "${V[@]}" "${B[@]}" "${I[@]}" --out-dir ../out > "$TMP/failed.log" 2>&1; then
    fail "a compiler that fails made an archive"
fi
[[ -e "$ARCHIVE/old" && -x "$BIN" ]] || fail "a build that failed removed the older archive"
ok "a build that fails keeps the older archive"

# Without the options it can do without
if ! ./bin/bk archive ios --version 2.0 --build 43 --icon ../alpha.png --out-dir ../out > "$TMP/archive.log" 2>&1; then
    cat "$TMP/archive.log"
    fail "second archive"
fi
[[ "$(cat "$TMP/archive.log")" == *"has an alpha channel"* ]] || fail "no warning about the alpha channel"
ok "warning about an icon with an alpha channel"
[[ ! -e "$ARCHIVE/old" ]] || fail "the older archive wasn't replaced"
same "the new archive replaces the older one" "$(get "$ARCHIVE" ApplicationProperties.CFBundleShortVersionString)" 2.0
same "icon without an accent colour" "$(get "$BUNDLE" CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName)" AppIcon
same "no entitlements by default" "$(codesign -d --entitlements - --xml "$BUNDLE" 2>/dev/null)" ""
same "nothing left in the temporary folder" "$(ls -d "$TMP"/bk_archive.* 2>/dev/null || true)" ""
same "no build folder in the app" "$(ls -d build 2>/dev/null || true)" ""

# A plain build takes the versions too, and keeps its defaults
./bin/bk build ios --device > "$TMP/build.log" 2>&1 || { cat "$TMP/build.log"; fail "build ios --device"; }
same "build: default version" "$(get "build/ios-device/Field Notes.app" CFBundleShortVersionString)" 1.0
same "build: default build number" "$(get "build/ios-device/Field Notes.app" CFBundleVersion)" 1
./bin/bk build ios --version 3.1 --build 9 > "$TMP/build.log" 2>&1 || { cat "$TMP/build.log"; fail "build ios"; }
same "build: version" "$(get "build/ios-sim/Field Notes.app" CFBundleShortVersionString)" 3.1
same "build: build number" "$(get "build/ios-sim/Field Notes.app" CFBundleVersion)" 9

echo "BK_IOS_ARCHIVE_PASS ($PASSED checks)"
