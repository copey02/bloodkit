#!/bin/bash
# Make an .xcarchive of a BloodKit app, as Xcode's Product > Archive does: a release build for devices with its dSYM.
# It works offline and needs no Apple account unless you request --export or --upload.
#
# Usage:
#   ./scripts/archive-ios.sh --app field_notes --name "Field Notes" --bundle-id com.example.fieldnotes \
#       --version 1.2 --build 7 --icon AppIcon.png [--entitlements FILE] [--out-dir DIR]
# The result is <out-dir>/<name>.xcarchive. The other options are those of build-ios.sh.
# CODESIGN_IDENTITY names the identity to sign with. Without it the app is signed ad hoc.
set +x  # The arguments can contain App Store Connect key details.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT/build"
BUILD_ARGS=() RESOURCES=()
DESTINATION="" TEAM="" ALLOW_UPDATES=0
# Keep key arguments out of the build environment even if these names were exported.
unset KEY_PATH ORIGINAL_KEY_PATH KEY_ID ISSUER_ID
KEY_PATH="" KEY_ID="" ISSUER_ID=""
usage_error() { echo "error: $1" >&2; exit 2; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --export|--upload)
            if [[ -n "$DESTINATION" && "$DESTINATION" != "${1#--}" ]]; then
                usage_error "choose either --export or --upload"
            fi
            DESTINATION="${1#--}"; shift ;;
        --allow-provisioning-updates) ALLOW_UPDATES=1; shift ;;
        --out-dir|--version|--build|--icon|--entitlements|--privacy-manifest|--team|--auth-key-path|--auth-key-id|--auth-issuer-id)
            if [[ -z "${2:-}" || "$2" == --* || ( "$1" == --auth-* && "$2" == -* ) ]]; then
                usage_error "$1 requires a value"
            fi
            case "$1" in
                --out-dir) OUT_DIR="$2" ;;
                --team) TEAM="$2" ;;
                --auth-key-path) KEY_PATH="$2" ;;
                --auth-key-id) KEY_ID="$2" ;;
                --auth-issuer-id) ISSUER_ID="$2" ;;
                *) BUILD_ARGS+=("$1" "$2") ;;
            esac
            shift 2 ;;
        --sim|--run|--udid|--dev|--dev-release) echo "error: an archive is a release build for devices, without $1" >&2; exit 2 ;;
        -h|--help)
            exec "$ROOT/bin/bk" archive --help ;;
        --device|--background-audio|--small|--uses-non-exempt-encryption) BUILD_ARGS+=("$1"); shift ;;
        # The others have a value, which may look like an option. build-ios.sh checks them.
        --app|--entry|--name|--display-name|--bundle-id|--accent|--bloodkit-dir|--framework|--resource)
            [[ $# -gt 1 ]] || usage_error "$1 requires a value"
            if [[ "$1" == --resource ]]; then RESOURCES+=("$2"); fi
            BUILD_ARGS+=("$1" "$2"); shift 2 ;;
        *) usage_error "unknown archive argument. See 'bk archive --help'." ;;
    esac
done

if [[ -n "$DESTINATION" && -z "$TEAM" ]]; then usage_error "--$DESTINATION needs --team"; fi
if [[ -n "$TEAM" && ! "$TEAM" =~ ^[A-Za-z0-9]{10}$ ]]; then
    usage_error "--team needs a 10-character alphanumeric team ID"
fi
if [[ -n "$KEY_PATH$KEY_ID$ISSUER_ID" ]]; then
    if [[ -z "$KEY_PATH" || -z "$KEY_ID" || -z "$ISSUER_ID" ]]; then
        usage_error "give --auth-key-path, --auth-key-id and --auth-issuer-id together"
    fi
    # Xcode requires an absolute path. Retain both spellings for diagnostic redaction.
    ORIGINAL_KEY_PATH="$KEY_PATH"
    KEY_PATH="$(/usr/bin/python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$ORIGINAL_KEY_PATH" 2>/dev/null)" \
        || usage_error "could not resolve --auth-key-path"
    [[ -f "$ORIGINAL_KEY_PATH" && -f "$KEY_PATH" && -r "$KEY_PATH" ]] || usage_error "--auth-key-path needs a readable key file"
    source "$ROOT/scripts/app-metadata.sh"
    bk_check_key_not_in "$KEY_PATH" ${RESOURCES[@]+"${RESOURCES[@]}"} || exit 2
fi
if [[ -z "$DESTINATION" && ( -n "$TEAM$KEY_PATH" || "$ALLOW_UPDATES" -eq 1 ) ]]; then
    usage_error "team, authentication and provisioning options require --export or --upload"
fi

# What App Store Connect would refuse in the sources, before the long build. The bundle is checked again, with its
# icon, manifest and entitlements, before it is published.
AUDIT_ARGS=(--root "${BK_WORKSPACE_ROOT:-$ROOT}" --platform ios)
for ((i = 0; i < ${#BUILD_ARGS[@]}; i++)); do
    case "${BUILD_ARGS[i]}" in
        --app|--icon|--privacy-manifest)
            value="${BUILD_ARGS[i+1]}"
            # build-ios.sh takes these from here; the audit resolves them from the workspace.
            if [[ -e "$value" && "$value" != /* ]]; then value="$PWD/$value"; fi
            AUDIT_ARGS+=("${BUILD_ARGS[i]}" "$value") ;;
    esac
done
store_audit() {
    if [[ ! -f "$ROOT/scripts/store_audit.py" ]]; then
        echo "error: missing scripts/store_audit.py. Restore it before archiving." >&2
        exit 2
    fi
    local status=0
    # UTF-8 mode: an ASCII locale must not turn a crash while printing into "found errors".
    /usr/bin/python3 -X utf8 -B "$ROOT/scripts/store_audit.py" "${AUDIT_ARGS[@]}" "$@" || status=$?
    if [[ "$status" -ne 0 ]]; then
        echo "error: 'bk audit --store' failed (exit $status). Archive stopped." >&2
        exit "$status"
    fi
}
store_audit --sources-only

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

store_audit --bundle "$NEW/Products/Applications/$APP_FILE"
if there "$DEST"; then mv "$DEST" "$BACKUP"; fi
mv "$NEW" "$DEST"
PUBLISHED=1
echo "Archived: $DEST"

[[ -n "$DESTINATION" ]] || exit 0

# Keep the requested build number, even on upload. Only the IPA leaves the staging directory.
OPTIONS="$STAGE/ExportOptions.plist"
plutil -create xml1 "$OPTIONS"
plutil -insert method -string app-store-connect "$OPTIONS"
plutil -insert destination -string "$DESTINATION" "$OPTIONS"
plutil -insert teamID -string "$TEAM" "$OPTIONS"
plutil -insert signingStyle -string automatic "$OPTIONS"
plutil -insert manageAppVersionAndBuildNumber -bool NO "$OPTIONS"
EXPORT_DIR="$STAGE/export"
ARGS=(-exportArchive -archivePath "$DEST" -exportOptionsPlist "$OPTIONS" -exportPath "$EXPORT_DIR")
if [[ "$ALLOW_UPDATES" -eq 1 ]]; then ARGS+=(-allowProvisioningUpdates); fi

echo "Running xcodebuild for App Store Connect ($DESTINATION)..."
if [[ -n "$KEY_PATH" ]]; then
    # Xcode echoes its invocation. Filter both streams before writing anything to disk.
    # pipefail preserves the xcodebuild failure even when the filter succeeds.
    if ! xcodebuild "${ARGS[@]}" -authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$KEY_ID" \
        -authenticationKeyIssuerID "$ISSUER_ID" 2>&1 | /usr/bin/python3 -I -c '
import os, re, sys
from urllib.parse import quote

for stream in (sys.stdin, sys.stdout):
    stream.reconfigure(encoding="utf-8", errors="replace")
paths = sys.argv[1:3]
secrets = set(sys.argv[1:])
for path in paths:
    secrets.add(os.path.basename(path))
for value in list(secrets):
    secrets.update((quote(value), value.replace(" ", "\\ ")))
# Match whole paths before shorter names or IDs embedded in them.
redact = re.compile("|".join(re.escape(s) for s in sorted(secrets, key=len, reverse=True) if s))
in_error = False
in_pem = False
for line in sys.stdin:
    if re.search(r"-----BEGIN .+?-----", line):
        in_pem = True
    if in_pem:
        if re.search(r"-----END .+?-----", line):
            in_pem = False
        continue
    error = re.search(r"\berror:", line, re.I)
    if error:
        in_error = True
    elif not (in_error and line.startswith((" ", "\t"))):
        in_error = False
        continue
    sys.stdout.write(redact.sub("[hidden]", line))
' "$ORIGINAL_KEY_PATH" "$KEY_PATH" "$KEY_ID" "$ISSUER_ID" > "$WORK/errors"; then
        echo "error: xcodebuild $DESTINATION failed" >&2
        cat "$WORK/errors" >&2
        exit 1
    fi
else
    xcodebuild "${ARGS[@]}"
fi

if [[ "$DESTINATION" == upload ]]; then
    echo "Uploaded: $NAME"
    exit 0
fi

# Xcode chooses the filename. Publish by a single rename on the destination volume.
/usr/bin/python3 -I - "$EXPORT_DIR" "$OUT_DIR/$NAME.ipa" <<'PY'
import os, pathlib, sys

ipas = list(pathlib.Path(sys.argv[1]).glob("*.ipa"))
if len(ipas) != 1 or ipas[0].is_symlink() or not ipas[0].is_file() or not ipas[0].stat().st_size:
    sys.exit("error: expected one nonempty .ipa from xcodebuild")
try:
    os.replace(ipas[0], sys.argv[2])
except OSError as error:
    sys.exit("error: could not publish the .ipa: %s" % error)
PY
echo "Exported: $OUT_DIR/$NAME.ipa"
