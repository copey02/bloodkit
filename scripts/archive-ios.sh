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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bk_archive.XXXXXX")"
STAGE="" DEST="" BACKUP="" PUBLISHED=0
there() { [[ -e "$1" || -L "$1" ]]; }
cleanup() {
    rm -rf "$WORK"
    [[ -n "$STAGE" ]] || return 0
    # Stopped while the older archive was out of its place: put it back, and never delete the only copy.
    if [[ "$PUBLISHED" -eq 0 ]] && there "$BACKUP"; then
        if there "$DEST" || ! mv "$BACKUP" "$DEST"; then
            echo "error: could not put the older archive back. It is in $BACKUP" >&2
            return 0
        fi
        echo "The older archive is back in $DEST" >&2
    fi
    rm -rf "$STAGE"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Don't let blood download a compiler
BLOOD_TOOLCHAIN_AUTO=0 "$ROOT/scripts/build-ios.sh" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} --archive --out-dir "$WORK"

# The names may start with a dot, which a plain * skips
shopt -s dotglob nullglob
APPS=("$WORK"/ios-device/*.app)
DSYMS=("$WORK"/ios-device/*.dSYM)
shopt -u dotglob nullglob
if [[ "${#APPS[@]}" -ne 1 || "${#DSYMS[@]}" -ne 1 ]]; then
    echo "error: expected one app and one dSYM from the build, got ${#APPS[@]} and ${#DSYMS[@]}" >&2
    exit 1
fi
APP_FILE="${APPS[0]##*/}"
NAME="${APP_FILE%.app}"

# Complete the archive on the disk it goes to. Then putting it in place is only a rename.
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
DEST="$OUT_DIR/$NAME.xcarchive"
STAGE="$(mktemp -d "$OUT_DIR/.bk-archive.XXXXXX")"
BACKUP="$STAGE/older.xcarchive"
NEW="$STAGE/new.xcarchive"
mkdir -p "$NEW/Products/Applications" "$NEW/dSYMs"
mv "${APPS[0]}" "$NEW/Products/Applications/"
mv "${DSYMS[0]}" "$NEW/dSYMs/"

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

if there "$DEST"; then mv "$DEST" "$BACKUP"; fi
mv "$NEW" "$DEST"
PUBLISHED=1
echo "Archived: $DEST"
