#!/bin/bash
# Tests `bk archive ios`: mistakes stop it before anything compiles, and a new app becomes a complete .xcarchive.
# Works offline, without an Apple account, a simulator or a window.
#
# Usage: ./scripts/test-ios-archive.sh [--quick]
#   --quick   builds one archive, and one with --small. Without it, also an app without the options, one named like a file in its bundle,
#             one with a dot in front, and plain builds.
set -euo pipefail

QUICK=0
case "${1:-}" in
    "") ;;
    --quick) QUICK=1 ;;
    *) echo "Usage: $0 [--quick]" >&2; exit 2 ;;
esac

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

# Keep the real version probe for device metadata. No distribution request can reach Apple.
mkdir "$TMP/tools"
cat > "$TMP/tools/xcodebuild" <<'PY'
#!/usr/bin/python3 -I
import os, pathlib, plistlib, shutil, sys

args = sys.argv[1:]
tmp = pathlib.Path(os.environ["TMPDIR"])
(tmp / "called-xcodebuild").touch()
if args == ["-version"]:
    os.execv("/usr/bin/xcodebuild", ["xcodebuild", "-version"])
with (tmp / "calls").open("a") as calls:
    calls.write("exportArchive\n")
assert args[0] == "-exportArchive"
def option(flag):
    assert args.count(flag) == 1
    return args[args.index(flag) + 1]

archive = pathlib.Path(option("-archivePath"))
assert archive == tmp / "out/Field Notes.xcarchive" and (archive / "Info.plist").is_file()
out = pathlib.Path(option("-exportPath"))
assert out.parent.parent == archive.parent and out.parent.name.startswith(".bk-archive.")
options = pathlib.Path(option("-exportOptionsPlist"))
shutil.copyfile(options, tmp / "ExportOptions.plist")
settings = plistlib.loads(options.read_bytes())
assert settings["method"] == "app-store-connect" and settings["teamID"] == "TEAM123456"
assert settings["signingStyle"] == "automatic"
mode = settings["destination"]
if "-allowProvisioningUpdates" in args:
    (tmp / "updates").touch()
if any(a.startswith("-authentication") for a in args):
    key = pathlib.Path(option("-authenticationKeyPath"))
    assert key.is_absolute() and key == tmp / "secret path.p8"
    assert option("-authenticationKeyID") == "TESTKEY789"
    assert option("-authenticationKeyIssuerID") == "11111111-2222-3333-4444-555555555555"
    (tmp / "auth").touch()
    # Xcode prints UTF-8 even when the calling shell uses an ASCII locale.
    assert os.environ["LC_ALL"] == "en_US.US-ASCII"
    sys.stdout.reconfigure(encoding="utf-8")
    # Simulate noisy diagnostics on both streams, including a synthetic key.
    print(*args, flush=True)
    print(*args, "synthetic-private-material", file=sys.stderr)
    if os.environ.get("EXPORT_RESULT") == "fail":
        print("error: exportArchive No profiles for “com.example.fieldnotes” were found", flush=True)
        print("    Check", key, "and", option("-authenticationKeyID"), file=sys.stderr)
        print("    -----BEGIN PRIVATE KEY-----", file=sys.stderr)
        print("    synthetic-private-material", file=sys.stderr)
        print("    -----END PRIVATE KEY-----", file=sys.stderr)
        print("\tIssuer:", option("-authenticationKeyIssuerID"), file=sys.stderr)
        print("unrelated output", file=sys.stderr)
        print("    unrelated detail", file=sys.stderr)
        print("xcodebuild: error: Invalid key at ../alias key.p8", file=sys.stderr)
        print("    Check alias key.p8 and", key.name, file=sys.stderr)
    else:
        print("error: transient diagnostic for “Field Notes” on success", flush=True)
out.mkdir(exist_ok=True)
(out / "DistributionSummary.plist").touch()
result = os.environ.get("EXPORT_RESULT")
if mode == "export" and result != "missing":
    (out / "Xcode Output.ipa").write_text("partial" if result == "fail" else "new IPA")
if result == "fail":
    sys.exit(1)
PY
chmod +x "$TMP/tools/xcodebuild"
export PATH="$TMP/tools:$PATH"
[[ "$(PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH" command -v xcodebuild)" == "$TMP/tools/xcodebuild" ]] \
    || fail "cannot intercept xcodebuild"

KEY="$TMP/secret path.p8"
echo "synthetic-private-material" > "$KEY"
ln -s "$KEY" "../alias key.p8"
AUTH=(--auth-key-path "$KEY" --auth-key-id TESTKEY789 --auth-issuer-id 11111111-2222-3333-4444-555555555555)
private() {
    local rc=0
    LC_ALL=C grep -aFrq -e "alias key.p8" -e "secret path.p8" -e "${AUTH[3]}" -e "${AUTH[5]}" -e "synthetic-private-material" -- "$@" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "API key detail leaked or could not check output"
}

# --- Mistakes, with a compiler that tells when it was called ---

printf '#!/bin/bash\ntouch "%s"\nexit 1\n' "$TMP/compiled" > "$TMP/no-blood"
chmod +x "$TMP/no-blood"

refuse() {  # refuse <name> <text in the output> <arguments...>
    local name="$1" text="$2" rc=0
    shift 2
    BLOOD="$TMP/no-blood" ./bin/bk archive ios "$@" > "$TMP/refuse.log" 2>&1 || rc=$?
    if [[ "$*" == *--auth-* ]]; then private "$TMP/refuse.log"; fi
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
refuse "small dev build" "without --dev" "${V[@]}" "${B[@]}" "${I[@]}" --small --dev
refuse "run" "without --run" "${V[@]}" "${B[@]}" "${I[@]}" --run

VALID=("${V[@]}" "${B[@]}" "${I[@]}")
# Never let a quoted setting supply distribution flags to an archive-only command.
mv bk.json "$TMP/bk.json"
printf '"$ROOT/scripts/build-ios.sh" --app "$ROOT/field_notes" --name "Field Notes" --bundle-id com.example.fieldnotes' > "$TMP/run-ios.sh"
for separator in LF CR; do
    if [[ "$separator" == LF ]]; then newline=$'\n'; else newline=$'\r'; fi
    cp "$TMP/run-ios.sh" scripts/run-ios.sh
    printf ' --display-name "Field Notes%s--upload%s--team%sTEAM123456"\n' "$newline" "$newline" "$newline" >> scripts/run-ios.sh
    refuse "inherited $separator in display name" "must not contain CR or LF" "${VALID[@]}"
done
rm scripts/run-ios.sh
mv "$TMP/bk.json" bk.json
[[ ! -e "$TMP/called-xcodebuild" ]] || fail "malformed settings reached xcodebuild"
ok "malformed settings stop before any xcodebuild call"

refuse "export without team" "--export needs --team" "${VALID[@]}" --export
refuse "upload without team" "--upload needs --team" "${VALID[@]}" --upload
for team in TEAM123 "Apple Team" TEAM-12345 TEAM1234567; do
    refuse "invalid team '$team'" "10-character alphanumeric team ID" "${VALID[@]}" --export --team "$team"
done
refuse "both destinations" "either --export or --upload" "${VALID[@]}" --export --upload --team TEAM123456
refuse "no implicit export" "require --export or --upload" "${VALID[@]}" --team TEAM123456
refuse "no implicit provisioning" "require --export or --upload" "${VALID[@]}" --allow-provisioning-updates
for skip in 0 2 4; do
    partial=("${AUTH[@]}")
    unset 'partial[skip]' 'partial[skip+1]'
    refuse "missing ${AUTH[skip]}" "together" "${VALID[@]}" --export --team TEAM123456 "${partial[@]}"
done
refuse "key ID cannot inject an Xcode flag" "requires a value" "${VALID[@]}" --export --team TEAM123456 \
    "${AUTH[@]}" --auth-key-id -allowProvisioningUpdates
refuse "missing key" "readable key file" "${VALID[@]}" --upload --team TEAM123456 --auth-key-path "$TMP/missing secret path.p8" "${AUTH[@]:2}"
echo '<plist version="1.0"><dict><key>NSPrivacyAccessedAPITypes</key><string>bad</string></dict></plist>' > "$TMP/types.plist"
for bad in missing broken array types; do
    refuse "privacy manifest: $bad" "error: --privacy-manifest" "${VALID[@]}" --privacy-manifest "$TMP/$bad.plist"
done

echo '<plist version="1.0"><dict><key>NSPrivacyTracking</key><string>yes</string></dict></plist>' > "$TMP/tracking.plist"
refuse "tracking must be boolean" "boolean for NSPrivacyTracking" "${VALID[@]}" --privacy-manifest "$TMP/tracking.plist"

# Resources: names the bundle has already, in any spelling macOS takes for the same, and things that can't be copied
mkdir -p "$TMP/res/folder" "$TMP/res/loop" "$TMP/res/dangling" "$TMP/res/pipe" "$TMP/res/key" "$TMP/res/key-link" "$TMP/res/key-copy" "$TMP/res/two"
echo "data" > "$TMP/res/data.bin"
echo "data" > "$TMP/res/two/DATA.bin"
echo "inner" > "$TMP/res/folder/inner.txt"
ln -s "$TMP/res/data.bin" "$TMP/res/link.bin"
ln -s "$TMP/res/folder" "$TMP/res/linked"
ln -s . "$TMP/res/loop/up"
ln -s "$TMP/nowhere" "$TMP/res/dangling/gone"
mkfifo "$TMP/res/pipe/fifo"
for name in info.plist "Field Notes" "FIELD NOTES" Assets.CAR AppIcon9.png _codesignature; do
    echo "x" > "$TMP/res/two/$name"
    refuse "resource called $name" "the app's bundle has its own" "${VALID[@]}" --resource "$TMP/res/two/$name"
    rm "$TMP/res/two/$name"
done
for spelling in $'Caf\xc3\xa9' $'Cafe\xcc\x81' $'CAF\xc3\x89'; do
    echo "x" > "$TMP/res/two/$spelling"
    refuse "resource spelled like the program: $spelling" "the app's bundle has its own" "${VALID[@]}" --name $'Caf\xc3\xa9' --resource "$TMP/res/two/$spelling"
    rm "$TMP/res/two/$spelling"
done
refuse "two resources of one name" "two resources called" "${VALID[@]}" --resource "$TMP/res/data.bin" --resource "$TMP/res/two/DATA.bin"
refuse "missing resource" "there is no resource at" "${VALID[@]}" --resource "$TMP/res/nope"
refuse "resource with a line break" "control characters" "${VALID[@]}" --resource "$TMP/res/a"$'\n'"b"
refuse "resource called .." "is no name" "${VALID[@]}" --resource "$TMP/res/folder/.."
refuse "resource with a link to its own folder" "a folder it is in" "${VALID[@]}" --resource "$TMP/res/loop"
refuse "resource with a link to nothing" "a link to nothing" "${VALID[@]}" --resource "$TMP/res/dangling"
refuse "resource with a pipe" "other than files and folders" "${VALID[@]}" --resource "$TMP/res/pipe"
refuse "resource around the output" "in each other" "${VALID[@]}" --resource "$TMP"
# The key of App Store Connect, itself, by a link and as a copy
cp "$KEY" "$TMP/res/key/a"
ln "$KEY" "$TMP/res/key-link/hard"
ln -s "../../alias key.p8" "$TMP/res/key-copy/soft"
for where in key key-link key-copy; do
    refuse "API key inside a resource: $where" "key is in a --resource" "${VALID[@]}" --export --team TEAM123456 "${AUTH[@]}" --resource "$TMP/res/folder" --resource "$TMP/res/$where"
done
refuse "API key as a resource" "key is in a --resource" "${VALID[@]}" --upload --team TEAM123456 "${AUTH[@]}" --resource "../alias key.p8"

# --- A whole archive ---

cp bk.json "$TMP/bk.json"
sed 's/^{$/{ "languages": ["en", "de", "zh-Hans"],/' "$TMP/bk.json" > bk.json
if ! ./bin/bk archive ios "${V[@]}" "${B[@]}" --icon ../icon.png --entitlements ../good.plist --accent 8B3DFF \
    --background-audio --out-dir ../out > "$TMP/archive.log" 2>&1; then
    cat "$TMP/archive.log"
    fail "archive"
fi
mv "$TMP/bk.json" bk.json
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

[[ ! -e "$TMP/calls" ]] || fail "archive-only or invalid input invoked distribution"
ok "archive-only and invalid input never distribute"
same "no non-exempt encryption by default" "$(get "$BUNDLE" ITSAppUsesNonExemptEncryption)" false
same "ArchiveVersion" "$(get "$ARCHIVE" ArchiveVersion)" 2
same "CreationDate is a date" "$(plutil -type CreationDate "$ARCHIVE/Info.plist")" date
same "Name" "$(get "$ARCHIVE" Name)" "Field Notes"
same "inherited display name keeps spaces" "$(get "$BUNDLE" CFBundleDisplayName)" "Field Notes"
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
same "CFBundleDevelopmentRegion" "$(get "$BUNDLE" CFBundleDevelopmentRegion)" en
same "CFBundleLocalizations" "$(list "$BUNDLE" CFBundleLocalizations)" '["en","de","zh-Hans"]'
same "no mixed localizations" "$(get "$BUNDLE" CFBundleAllowMixedLocalizations)" missing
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
# Only the symbols of this starter that are on Apple's list of APIs that need a reason, as far as a binary shows them.
# It catches a new one in BloodKit or Blood. It says nothing about the privacy of an app: what it collects, or its own code.
xcrun nm -u "$BIN" > "$TMP/imports"
if grep -E '_(mach_absolute_time|f?statv?fs|f?getattrlist(at|bulk)?|NSURLVolume.*|NSFileSystem(Free)?Size|NSFile(Creation|Modification)Date|NSURL(Creation|ContentModification)DateKey)$' "$TMP/imports"; then
    fail "the app uses an API that the privacy manifest doesn't declare"
fi
strings -a "$BIN" > "$TMP/strings"
if grep -xE 'systemUptime|activeInputModes|fileModificationDate' "$TMP/strings"; then
    fail "the app uses a method that the privacy manifest doesn't declare"
fi
ok "starter binary: no other known required-reason symbols"

codesign --verify --strict "$BUNDLE" || fail "signature"
ok "signature"
codesign -d --entitlements - --xml "$BUNDLE" > "$TMP/signed.plist" 2>/dev/null
same "entitlements" "$(plutil -convert json -o - "$TMP/signed.plist")" "$(plutil -convert json -o - "$TMP/good.plist")"

# --- Putting an archive in the place of an older one ---

same "no staging folder left" "$(ls -A "$TMP/out")" "Field Notes.xcarchive"
touch "$ARCHIVE/old"
SUM="$(shasum "$BIN")"
older_is_whole() {  # older_is_whole <name>
    [[ -e "$ARCHIVE/old" && "$(shasum "$BIN")" == "$SUM" ]] || fail "$1: the older archive is gone or changed"
    codesign --verify --strict "$BUNDLE" || fail "$1: the older app's signature"
    ok "$1"
}
if BLOOD="$TMP/no-blood" ./bin/bk archive ios "${V[@]}" "${B[@]}" "${I[@]}" --out-dir ../out > "$TMP/failed.log" 2>&1; then
    fail "a compiler that fails made an archive"
fi
older_is_whole "a build that fails keeps the older archive"

# archive-ios.sh with a build that only copies the app from above, and an mv that can fail or stop the script
STUB="$TMP/stub"
mkdir -p "$STUB/scripts" "$STUB/bin"
cp scripts/archive-ios.sh "$STUB/scripts/"
cat > "$STUB/scripts/build-ios.sh" <<'EOF'
#!/bin/bash
mkdir -p "${!#}/ios-device"  # --out-dir comes last
cp -R "$FROM/app" "${!#}/ios-device/$AS.app"
cp -R "$FROM/dsym" "${!#}/ios-device/$AS.dSYM"
EOF
cat > "$STUB/bin/mv" <<'EOF'
#!/bin/bash
case "$BREAK ${1##*/}" in
    "publish new.xcarchive"|"both new.xcarchive"|"both older.xcarchive") echo "mv: No space left on device" >&2; exit 1 ;;
    "stop new.xcarchive") kill -TERM "$PPID"; exit 1 ;;
esac
exec /bin/mv "$@"
EOF
chmod +x "$STUB/scripts/build-ios.sh" "$STUB/bin/mv"
cp -R "$BUNDLE" "$STUB/app"
cp -R "$DSYM" "$STUB/dsym"
stub() {  # stub <what mv does> <app name>
    env PATH="$STUB/bin:$PATH" FROM="$STUB" BREAK="$1" AS="$2" "$STUB/scripts/archive-ios.sh" --out-dir ../out > "$TMP/stub.log" 2>&1
}
for how in publish stop; do
    rc=0; stub "$how" "Field Notes" || rc=$?
    same "$how: exit code" "$rc" "$([[ "$how" == stop ]] && echo 143 || echo 1)"
    grep -q "The older archive is back" "$TMP/stub.log" || { cat "$TMP/stub.log"; fail "$how: it doesn't say so"; }
    older_is_whole "$how: the older archive is back"
    same "$how: no staging folder left" "$(ls -A "$TMP/out")" "Field Notes.xcarchive"
done
if stub both "Field Notes"; then fail "no way to move anything, and still an archive"; fi
LEFT=("$TMP"/out/.bk-archive.*/older.xcarchive)
[[ ! -e "$ARCHIVE" && -e "${LEFT[0]}/old" ]] || fail "the older archive isn't kept where it was moved to"
grep -qF "It is in ${LEFT[0]}" "$TMP/stub.log" || { cat "$TMP/stub.log"; fail "it doesn't say where the older archive is"; }
mv "${LEFT[0]}" "$ARCHIVE"
rm -rf "$TMP"/out/.bk-archive.*
older_is_whole "can't put it back: the older archive is kept, and the error names its folder"
stub no ".Dotted" || { cat "$TMP/stub.log"; fail "name with a dot in front"; }
[[ -d "$TMP/out/.Dotted.xcarchive/Products/Applications/.Dotted.app" && -d "$TMP/out/.Dotted.xcarchive/dSYMs/.Dotted.dSYM" ]] \
    || fail "name with a dot in front: incomplete archive"
ok "name with a dot in front"
stub no "Field Notes" || { cat "$TMP/stub.log"; fail "replacement"; }
[[ -x "$BIN" && ! -e "$ARCHIVE/old" ]] || fail "the older archive wasn't replaced"
ok "the new archive replaces the older one"
rm -rf "$TMP/out/.Dotted.xcarchive"
same "nothing left beside the archive" "$(ls -A "$TMP/out")" "Field Notes.xcarchive"
same "nothing left in the temporary folder" "$(ls -d "$TMP"/bk_archive.* 2>/dev/null || true)" ""
same "no build folder in the app" "$(ls -d build 2>/dev/null || true)" ""

# --- Reuse the first binary and dSYM. Run the real metadata, asset and signing steps again. ---

/usr/bin/python3 -I - "$TMP/app privacy.plist" <<'PY'
import plistlib, sys
def api(name, *reasons):
    return {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategory" + name,
            "NSPrivacyAccessedAPITypeReasons": list(reasons)}
with open(sys.argv[1], "wb") as f:
    plistlib.dump({
        "NSPrivacyTracking": False,
        "NSPrivacyCollectedDataTypes": [{"NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeName",
            "NSPrivacyCollectedDataTypeLinked": True, "NSPrivacyCollectedDataTypeTracking": False,
            "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]}],
        "NSPrivacyAccessedAPITypes": [api("UserDefaults", "CA92.1"), api("UserDefaults", "1C8F.1", "1C8F.1"),
                                      api("SystemBootTime", "35F9.1")],
    }, f, fmt=plistlib.FMT_BINARY)
PY
mv scripts/build-ios.sh "$TMP/real-build"
sed '/^echo "\[1\/6\]/,/^if \[\[ "\$KEEP_BUNDLE" -eq 0 \]\]; then/c\
cp "$FROM/app/Field Notes" "$BIN_PATH"\
cp -R "$FROM/dsym" "$OUT_DIR/$EXECUTABLE.dSYM"\
if [[ "$KEEP_BUNDLE" -eq 0 ]]; then
' "$TMP/real-build" > scripts/build-ios.sh
chmod +x scripts/build-ios.sh
FROM="$STUB" BLOOD="$TMP/no-blood" ./bin/bk archive ios "${VALID[@]}" --out-dir ../out \
    --uses-non-exempt-encryption --privacy-manifest "$TMP/app privacy.plist" > "$TMP/metadata.log" 2>&1 \
    || { cat "$TMP/metadata.log"; fail "app privacy and encryption"; }
same "non-exempt encryption declared" "$(get "$BUNDLE" ITSAppUsesNonExemptEncryption)" true
codesign --verify --strict "$BUNDLE" || fail "signature after privacy merge"
ok "merged manifest covered by the signature"
plutil -lint -s "$BUNDLE/PrivacyInfo.xcprivacy"
/usr/bin/python3 -I - "$TMP/app privacy.plist" "$BUNDLE/PrivacyInfo.xcprivacy" <<'PY' || fail "merged privacy plist"
import pathlib, plistlib, sys
original, merged = [pathlib.Path(p).read_bytes() for p in sys.argv[1:]]
assert merged.startswith(b"<?xml")
app, result = map(plistlib.loads, (original, merged))
types = "NSPrivacyAccessedAPITypes"
del app[types]
entries = result.pop(types)
assert result == app
assert len(entries) == 3
assert {entry["NSPrivacyAccessedAPIType"][28:]: sorted(entry["NSPrivacyAccessedAPITypeReasons"])
        for entry in entries} == {"UserDefaults": ["1C8F.1", "CA92.1"], "FileTimestamp": ["3B52.1", "C617.1"],
                                  "SystemBootTime": ["35F9.1"]}
PY
ok "app data declarations and deduplicated app and host API reasons in XML"

# --- Distribution with a copy of the signed app. Check every invocation and both output streams. ---

cp "$STUB/scripts/build-ios.sh" scripts/build-ios.sh
IPA="$TMP/out/Field Notes.ipa"
echo "old IPA" > "$IPA"
distribute() {  # distribute <destination> <result> [flags...]
    local mode="$1" result="$2" rc=0
    shift 2
    rm -f "$TMP"/{calls,updates,auth,ExportOptions.plist}
    FROM="$STUB" AS="Field Notes" EXPORT_RESULT="$result" ./bin/bk archive ios "${VALID[@]}" --out-dir ../out \
        "--$mode" --team TEAM123456 "$@" > "$TMP/stdout" 2> "$TMP/stderr" || rc=$?
    private "$TMP/stdout" "$TMP/stderr" "$TMP/ExportOptions.plist" "$ARCHIVE"
    same "$mode ($result): one xcodebuild call" "$(cat "$TMP/calls")" exportArchive
    if [[ "$result" == ok ]]; then
        [[ "$rc" -eq 0 ]] || { cat "$TMP/stdout" "$TMP/stderr"; fail "$mode"; }
    else
        [[ "$rc" -ne 0 ]] || fail "$mode accepted $result"
    fi
    same "$mode ($result): automatic signing" "$(plutil -extract signingStyle raw "$TMP/ExportOptions.plist")" automatic
    same "$mode ($result): destination" "$(plutil -extract destination raw "$TMP/ExportOptions.plist")" "$mode"
    same "$mode ($result): no staging files" "$(ls -A "$TMP/out" | LC_ALL=C sort)" $'Field Notes.ipa\nField Notes.xcarchive'
}

distribute export ok
same "export method" "$(plutil -extract method raw "$TMP/ExportOptions.plist")" app-store-connect
same "export team" "$(plutil -extract teamID raw "$TMP/ExportOptions.plist")" TEAM123456
same "preserve build number" "$(plutil -extract manageAppVersionAndBuildNumber raw "$TMP/ExportOptions.plist")" false
same "published IPA" "$(cat "$IPA")" "new IPA"
[[ ! -e "$TMP/updates" && ! -e "$TMP/auth" ]] || fail "export opted into provisioning or authentication"
ok "no implicit provisioning or API key on export"
echo "old IPA" > "$IPA"
distribute upload ok
same "upload leaves IPA alone" "$(cat "$IPA")" "old IPA"
[[ ! -e "$TMP/updates" && ! -e "$TMP/auth" ]] || fail "upload opted into provisioning or authentication"
ok "no implicit provisioning or API key on upload"
LC_ALL=en_US.US-ASCII distribute upload ok --allow-provisioning-updates "${AUTH[@]}"
[[ -e "$TMP/updates" && -e "$TMP/auth" ]] || fail "missing provisioning or authentication arguments"
ok "explicit provisioning and all three API key arguments passed privately"
same "UTF-8 diagnostics stay quiet on success under an ASCII locale" "$(cat "$TMP/stderr")" ""
LC_ALL=en_US.US-ASCII distribute export fail --auth-key-path "../alias key.p8" "${AUTH[@]:2}"
[[ -e "$TMP/auth" && ! -e "$TMP/updates" ]] || fail "API key implied provisioning or was ignored"
same "UTF-8 error preserved without PEM or API key details under an ASCII locale" "$(cat "$TMP/stderr")" \
    "error: xcodebuild export failed
error: exportArchive No profiles for “com.example.fieldnotes” were found
    Check [hidden] and [hidden]
	Issuer: [hidden]
xcodebuild: error: Invalid key at [hidden]
    Check [hidden] and [hidden]"
same "private diagnostics removed after failed export" "$(ls -d "$TMP"/bk_archive.* 2>/dev/null || true)" ""
same "failed export hides key details and preserves IPA" "$(cat "$IPA")" "old IPA"
distribute export missing
same "missing export preserves IPA" "$(cat "$IPA")" "old IPA"
mv "$TMP/real-build" scripts/build-ios.sh

# --- Asset catalogues made at the same time, each into a folder that is named from where its script runs ---

pids=()
for i in 1 2 3 4 5 6; do
    mkdir -p "$TMP/at once/$i/out"
    printf '<plist version="1.0"><dict/></plist>\n' > "$TMP/at once/$i/Info.plist"
    (cd "$TMP/at once/$i" && "$ROOT/scripts/accent-color.sh" "8B3DF$i" iphoneos 17.4 out Info.plist) > "$TMP/at once/$i/log" 2>&1 &
    pids+=($!)
done
for i in 1 2 3 4 5 6; do wait "${pids[i-1]}" || { cat "$TMP/at once/$i/log"; fail "catalogue $i of six made at once"; }; done
for i in 1 2 3 4 5 6; do [[ -s "$TMP/at once/$i/out/Assets.car" ]] || fail "catalogue $i of six went somewhere else"; done
ok "six asset catalogues at once are each in their own folder"

# --- A smaller archive, with a layered icon and all that an app can bring ---

mkdir -p "$TMP/Layers.icon/Assets"
echo '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="300" fill="#fff"/></svg>' > "$TMP/Layers.icon/Assets/dot.svg"
cat > "$TMP/Layers.icon/icon.json" <<'EOF'
{"fill": {"solid": "srgb:0.10000,0.30000,0.80000,1.00000"},
 "groups": [{"layers": [{"image-name": "dot.svg", "name": "dot"}], "shadow": {"kind": "neutral", "opacity": 0.5}, "translucency": {"enabled": true, "value": 0.5}}],
 "supported-platforms": {"squares": ["iOS"]}}
EOF
./bin/bk archive ios "${V[@]}" "${B[@]}" --icon ../Layers.icon/ --accent 8B3DFF --small --out-dir ../small --privacy-manifest "$TMP/app privacy.plist" \
    --framework MapKit --framework CoreLocation --resource ../res/data.bin --resource ../res/folder/ --resource ../res/link.bin --resource ../res/linked \
    > "$TMP/small.log" 2>&1 || { cat "$TMP/small.log"; fail "archive --small"; }
FULL="$TMP/small/Field Notes.xcarchive/Products/Applications/Field Notes.app"
for name in data.bin link.bin folder/inner.txt linked/inner.txt; do [[ -f "$FULL/$name" ]] || fail "the resource $name is not in the app"; done
same "links are copied as what they point to" "$(find "$FULL" -type l)" ""
same "content of a linked file" "$(cat "$FULL/link.bin")" data
for key in CFBundleIcons CFBundleIcons~ipad; do same "layered icon: $key" "$(get "$FULL" "$key.CFBundlePrimaryIcon.CFBundleIconName")" AppIcon; done
for icon in AppIcon60x60@2x.png AppIcon76x76@2x~ipad.png; do [[ -s "$FULL/$icon" ]] || fail "layered icon: no $icon"; done
xcrun assetutil -I "$FULL/Assets.car" > "$TMP/assets.json"
/usr/bin/python3 -I - "$TMP/assets.json" <<'PY' || fail "layered icon: Assets.car"
import json, sys
assets = json.load(open(sys.argv[1]))
assert any(a.get("AssetType") == "IconImageStack" and a.get("Name") == "AppIcon" for a in assets), {a.get("AssetType") for a in assets}
assert any(a.get("Name") == "AccentColor" for a in assets), "no accent colour"
PY
ok "Assets.car has the layers of the icon, and the accent colour"
grep -q "NSPrivacyAccessedAPICategorySystemBootTime" "$FULL/PrivacyInfo.xcprivacy" || fail "the app's own privacy manifest is not in it"
grep -q "C617.1" "$FULL/PrivacyInfo.xcprivacy" || fail "BloodKit's privacy manifest is not in it"
ok "both privacy manifests"
SMALL_BIN="$TMP/small/Field Notes.xcarchive/Products/Applications/Field Notes.app/Field Notes"
SMALL_DSYM="$TMP/small/Field Notes.xcarchive/dSYMs/Field Notes.dSYM"
default_size="$(stat -f %z "$STUB/app/Field Notes")" small_size="$(stat -f %z "$SMALL_BIN")"
[[ "$small_size" -lt $((default_size * 95 / 100)) ]] || fail "--small: $small_size bytes, default: $default_size"
ok "--small is at least 5% smaller, both stripped ($small_size < $default_size bytes)"
UUID="$(xcrun dwarfdump --uuid "$SMALL_BIN" | awk '{ print $2 }')"
[[ -n "$UUID" ]] || fail "--small: the app has no UUID"
same "--small: dSYM UUID" "$(xcrun dwarfdump --uuid "$SMALL_DSYM" | awk '{ print $2 }')" "$UUID"
xcrun dwarfdump --show-sources "$SMALL_DSYM" > "$TMP/sources"
for source in state.blood bloodkit_uikit.m; do
    grep -qF "$source" "$TMP/sources" || fail "--small: the dSYM doesn't know $source"
done
ok "--small: dSYM has the lines of Blood and native code"
xcrun nm -ap "$SMALL_BIN" > "$TMP/symbols"
if grep -q ' OSO ' "$TMP/symbols"; then fail "--small: the app still points at object files on this Mac"; fi
ok "--small: app has no debug map"
codesign --verify --strict "${SMALL_BIN%/*}" || fail "--small: signature"
ok "--small: signature"

if [[ "$QUICK" -eq 1 ]]; then echo "BK_IOS_ARCHIVE_PASS (quick, $PASSED checks)"; exit 0; fi

# --- Other apps and plain builds ---

# Without the options it can do without
if ! ./bin/bk archive ios --version 2.0 --build 43 --icon ../alpha.png --out-dir ../out > "$TMP/archive.log" 2>&1; then
    cat "$TMP/archive.log"
    fail "second archive"
fi
[[ "$(cat "$TMP/archive.log")" == *"has an alpha channel"* ]] || fail "no warning about the alpha channel"
ok "warning about an icon with an alpha channel"
same "version of the second archive" "$(get "$ARCHIVE" ApplicationProperties.CFBundleShortVersionString)" 2.0
same "icon without an accent colour" "$(get "$BUNDLE" CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName)" AppIcon
same "no entitlements by default" "$(codesign -d --entitlements - --xml "$BUNDLE" 2>/dev/null)" ""

# A name that is also a file in the bundle, and one that starts with a dot. "<app name>=<executable>"
for pair in PrivacyInfo.xcprivacy=PrivacyInfo.xcprivacy.bin .Notes=.Notes; do
    name="${pair%%=*}" exe="${pair#*=}"
    ./bin/bk archive ios "${V[@]}" "${B[@]}" "${I[@]}" --name "$name" --out-dir ../names > "$TMP/archive.log" 2>&1 \
        || { cat "$TMP/archive.log"; fail "$name: archive"; }
    dir="$TMP/names/$name.xcarchive"
    app="$dir/Products/Applications/$name.app"
    same "$name: CFBundleExecutable" "$(get "$app" CFBundleExecutable)" "$exe"
    same "$name: Mach-O minos" "$(xcrun vtool -show-build "$app/$exe" | awk '$1 == "minos" { print $2 }')" 17.4
    plutil -extract NSPrivacyAccessedAPITypes json -o /dev/null "$app/PrivacyInfo.xcprivacy" || fail "$name: privacy manifest"
    same "$name: dSYM UUID" "$(xcrun dwarfdump --uuid "$dir/dSYMs/$exe.dSYM" | awk '{ print $2 }')" \
        "$(xcrun dwarfdump --uuid "$app/$exe" | awk '{ print $2 }')"
    codesign --verify --strict "$app" || fail "$name: signature"
    ok "$name: privacy manifest and signature"
done

# A plain build takes the versions too, and keeps its defaults
./bin/bk build ios --device > "$TMP/build.log" 2>&1 || { cat "$TMP/build.log"; fail "build ios --device"; }
same "build: default version" "$(get "build/ios-device/Field Notes.app" CFBundleShortVersionString)" 1.0
same "build: default build number" "$(get "build/ios-device/Field Notes.app" CFBundleVersion)" 1
./bin/bk build ios --version 3.1 --build 9 > "$TMP/build.log" 2>&1 || { cat "$TMP/build.log"; fail "build ios"; }
same "build: version" "$(get "build/ios-sim/Field Notes.app" CFBundleShortVersionString)" 3.1
same "build: build number" "$(get "build/ios-sim/Field Notes.app" CFBundleVersion)" 9

# Full LTO must be able to select the arm64 crypto instructions used by Blood TLS (#40).
# Keep the result visible so the linker cannot discard the calls.
cat > field_notes/src/state.blood <<'EOF'
namespace field_notes

pub struct Data { pub size: u64 }
pub struct Win {}
pub enum Msg { Idle }

pub fn init_data() -> Data {
    let nonce: [u8; 12] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    let key = std.crypto.hmac_sha256(nonce, nonce)
    let sealed = std.bytes.Bytes.new()
    try { std.crypto.aes_gcm_seal(key, nonce, nonce, nonce, mut sealed)? } catch { _ => return Data { size: 0 } }
    return Data { size: sealed.len() }
}
pub fn init_win() -> Win { Win {} }
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}
pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("Sealed ${data.size} bytes")
}
EOF
rm field_notes/src/draw.blood
./bin/bk build ios --device --small > "$TMP/crypto.log" 2>&1 || { cat "$TMP/crypto.log"; fail "--small crypto link"; }
same "--small: device link with HMAC and AES-GCM" \
    "$(xcrun vtool -show-build "build/ios-device/Field Notes.app/Field Notes" | awk '$1 == "platform" { print $2 }')" IOS

echo "BK_IOS_ARCHIVE_PASS ($PASSED checks)"
