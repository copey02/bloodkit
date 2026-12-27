#!/bin/bash
# Make an .xcarchive of a BloodKit app, as Xcode's Product > Archive does: a release build for devices with its dSYM.
# It works offline and needs no Apple account.
#
# Usage:
#   ./scripts/archive-ios.sh --app field_notes --name "Field Notes" --bundle-id com.example.fieldnotes \
#       --version 1.2 --build 7 --icon AppIcon.png [--entitlements FILE] [--out-dir DIR]
# The result is <out-dir>/<name>.xcarchive. The other options are those of build-ios.sh.
# CODESIGN_IDENTITY names the identity to sign with. Without it the app is signed ad hoc.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT/build"
BUILD_ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --out-dir|--version|--build|--icon|--entitlements)
            if [[ -z "${2:-}" || "$2" == --* ]]; then echo "error: $1 requires a value" >&2; exit 2; fi
            if [[ "$1" == --out-dir ]]; then OUT_DIR="$2"; else BUILD_ARGS+=("$1" "$2"); fi
            shift 2 ;;
        --sim|--run|--udid|--dev|--dev-release) echo "error: an archive is a release build for devices, without $1" >&2; exit 2 ;;
        -h|--help)
            echo "Usage: $0 --version X.Y --build N --icon FILE [--entitlements FILE] [--out-dir DIR] [options of build-ios.sh]"
            exit 0 ;;
        --device|--background-audio) BUILD_ARGS+=("$1"); shift ;;
        # The others have a value, which may look like an option. build-ios.sh checks them.
        --*) BUILD_ARGS+=("$1"); shift; if [[ $# -gt 0 ]]; then BUILD_ARGS+=("$1"); shift; fi ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

# An older archive stays until the new one is complete.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/bk_archive.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Don't let blood download a compiler
BLOOD_TOOLCHAIN_AUTO=0 "$ROOT/scripts/build-ios.sh" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} --archive --out-dir "$WORK"

APPS=("$WORK"/ios-device/*.app)
APP="${APPS[0]}"
APP_FILE="${APP##*/}"
NAME="${APP_FILE%.app}"
NEW="$WORK/new.xcarchive"
mkdir -p "$NEW/Products/Applications" "$NEW/dSYMs"
mv "$APP" "$NEW/Products/Applications/"
mv "$WORK"/ios-device/*.dSYM "$NEW/dSYMs/"

SIGNATURE="$(codesign -dvv "$NEW/Products/Applications/$APP_FILE" 2>&1)"
/usr/bin/python3 -I - "$NEW" "$NAME" "$SIGNATURE" <<'PY'
import datetime, plistlib, re, sys

archive, name, signature = sys.argv[1:]
path = "Applications/%s.app" % name
with open("%s/Products/%s/Info.plist" % (archive, path), "rb") as f:
    app = plistlib.load(f)
# The certificate's name, or "-" for an ad hoc signature
identity = re.search(r"^Authority=(.+)$", signature, re.M)
team = re.search(r"^TeamIdentifier=(\w+)$", signature, re.M)
properties = {
    "ApplicationPath": path,
    "Architectures": ["arm64"],
    "CFBundleIdentifier": app["CFBundleIdentifier"],
    "CFBundleShortVersionString": app["CFBundleShortVersionString"],
    "CFBundleVersion": app["CFBundleVersion"],
    "SigningIdentity": identity[1] if identity else "-",
}
if team:
    properties["Team"] = team[1]
with open(archive + "/Info.plist", "wb") as f:
    plistlib.dump({
        "ArchiveVersion": 2,
        "CreationDate": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None, microsecond=0),
        "Name": name,
        "SchemeName": name,
        "ApplicationProperties": properties,
    }, f)
PY

mkdir -p "$OUT_DIR"
RESULT="$OUT_DIR/$NAME.xcarchive"
rm -rf "$RESULT"
mv "$NEW" "$RESULT"
echo "Archived: $RESULT"
