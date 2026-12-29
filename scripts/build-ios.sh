#!/usr/bin/env bash
# Generic, reusable BloodKit iOS & iPadOS .app packager.
# Works for any BloodKit app (internal workspace or external project using bloodkit!).
#
# Usage:
#   ./scripts/build-ios.sh --app examples/rows100k --name Rows100k --display-name "100k Rows" \
#       --bundle-id dev.bloodkit.rows100k [--sim|--device] [--background-audio] [--icon assets/icon.svg] [--accent 8B3DFF[,DARK]] [--run [--udid UDID]]
#   --version X.Y and --build N set the versions in Info.plist (1.0 and 1 without them). --entitlements FILE signs with them.
#   --framework NAME links another Apple framework, and --resource PATH puts a file or folder in the bundle. Both can repeat.
#   --icon takes a PNG or a layered .icon from Icon Composer.
#   --archive is for archive-ios.sh: a device build with the icon in Assets.car, and its dSYM beside the .app.
#   With --entry PKG.main in place of --app, it builds an entry point you wrote yourself.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
if [[ -z "${BLOODKIT_DIR:-}" ]]; then
    BLOODKIT_DIR="$ROOT/bloodkit"
    for d in bloodkit vendor/bloodkit vendor/bloodkit/bloodkit; do
        if [[ -f "$ROOT/$d/package.blood" ]]; then BLOODKIT_DIR="$ROOT/$d"; break; fi
    done
fi

# In generated apps scripts/new-app.sh may not copy the new helper yet; bootstrap it into the shared cache.
BK_HOST_CACHE_PY="$ROOT/scripts/bk_host_cache.py"
if [[ ! -f "$BK_HOST_CACHE_PY" ]]; then
    BK_HELPER_DIR="${BK_HOST_CACHE_ROOT:-$HOME/Library/Caches/bloodkit/v1}"
    BK_HOST_CACHE_PY="$BK_HELPER_DIR/bk_host_cache_70b4312563df.py"
    if [[ ! -s "$BK_HOST_CACHE_PY" ]]; then
        mkdir -p "$BK_HELPER_DIR"
        TMP_HELPER="$BK_HELPER_DIR/.bk_host_cache.py.tmp.$$"
        /usr/bin/base64 -D <<'BK_HOST_CACHE_B64' | /usr/bin/gunzip -c > "$TMP_HELPER"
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
BK_HOST_CACHE_B64
        chmod +x "$TMP_HELPER" 2>/dev/null || true
        mv -f "$TMP_HELPER" "$BK_HOST_CACHE_PY" 2>/dev/null || rm -f "$TMP_HELPER"
    fi
fi

APP_PKG_DIR=""
ENTRY=""
APP_NAME="BloodKitApp"
DISPLAY_NAME=""
BUNDLE_ID="dev.bloodkit.app"
MODE="sim"
BACKGROUND_AUDIO=0
ICON_PATH="$ROOT/assets/icon.svg"
ICON_SET=0
APP_VERSION=""
BUILD_NUMBER=""
ENTITLEMENTS=""
ARCHIVE=0
NON_EXEMPT=false
PRIVACY_MANIFEST=""
FRAMEWORKS=()
RESOURCES=()
LAYERED_ICON=0
ACCENT=""
OUT_ROOT="$ROOT/build"
DO_RUN=0
UDID=""
SMALL=0
DEV=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) APP_PKG_DIR="$2"; shift 2 ;;
        --entry) ENTRY="$2"; shift 2 ;;
        --name) APP_NAME="$2"; shift 2 ;;
        --display-name) DISPLAY_NAME="$2"; shift 2 ;;
        --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
        --sim) MODE="sim"; shift ;;
        --device) MODE="device"; shift ;;
        --background-audio) BACKGROUND_AUDIO=1; shift ;;
        --accent) ACCENT="$2"; shift 2 ;;
        --icon) ICON_PATH="$2"; ICON_SET=1; shift 2 ;;
        --out-dir) OUT_ROOT="$2"; shift 2 ;;
        --uses-non-exempt-encryption) NON_EXEMPT=true; shift ;;
        --version|--build|--entitlements|--privacy-manifest|--framework|--resource)
            if [[ -z "${2:-}" || "$2" == --* ]]; then
                echo "error: $1 requires a value" >&2
                exit 2
            fi
            case "$1" in
                --version) APP_VERSION="$2" ;;
                --build) BUILD_NUMBER="$2" ;;
                --entitlements) ENTITLEMENTS="$2" ;;
                --privacy-manifest) PRIVACY_MANIFEST="$2" ;;
                --framework) FRAMEWORKS+=("$2") ;;
                --resource) RESOURCES+=("$2") ;;
            esac
            shift 2 ;;
        --archive) ARCHIVE=1; MODE="device"; shift ;;
        --bloodkit-dir) BLOODKIT_DIR="$2"; shift 2 ;;
        --run) DO_RUN=1; shift ;;
        --small) SMALL=1; shift ;;
        --profile) export BK_PROFILE=1; shift ;;
        --udid)
            if [[ -z "${2:-}" || "$2" == --* ]]; then
                echo "error: --udid requires a simulator UDID" >&2
                exit 2
            fi
            UDID="$2"; shift 2 ;;
        # For dev.sh, in its own copy of the code: keeps the bundle and the compiled host files that are still good.
        --dev|--dev-release) DEV="$1"; shift ;;
        -h|--help)
            echo "Usage: $0 [--app PKG_DIR | --entry PKG.main] [--name AppName] [--display-name Label] [--bundle-id id] [--sim|--device] [--background-audio] [--icon path] [--accent RRGGBB[,DARK_RRGGBB]] [--version X.Y] [--build N] [--entitlements file] [--framework Name]... [--resource path]... [--out-dir dir] [--small] [--profile] [--privacy-manifest file] [--run [--udid UDID]]"
            echo "  --background-audio  Declare the audio background mode in Info.plist."
            echo "  --framework Name    Link another Apple framework, such as MediaPlayer. Can repeat."
            echo "  --resource path     Copy a file or folder into the bundle, next to the program. Can repeat."
            echo "  --small             Optimize Blood code for size instead of speed."
            exit 0
            ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

if [[ -n "$UDID" && ( "$MODE" != "sim" || "$DO_RUN" != 1 ) ]]; then
    echo "error: --udid is only for simulator runs (--run --sim)" >&2
    exit 2
fi

if [[ "$SMALL" -eq 1 && "$DEV" == "--dev" ]]; then
    echo "error: --small is for release builds and can't be combined with --dev" >&2
    exit 2
fi

source "$ROOT/scripts/app-metadata.sh"
bk_profile "setup"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"
HOST_PRIVACY="$BLOODKIT_DIR/ios/PrivacyInfo.xcprivacy"
if [[ "$ARCHIVE" -eq 1 ]]; then
    bk_check_archive_input "$APP_VERSION" "$BUILD_NUMBER" "$ICON_PATH"
elif [[ "$NON_EXEMPT" == true ]]; then
    echo "error: --uses-non-exempt-encryption is for 'bk archive ios'" >&2
    exit 2
fi
if [[ -n "$PRIVACY_MANIFEST" ]]; then
    MERGED_PRIVACY="$(bk_merge_privacy "$HOST_PRIVACY" "$PRIVACY_MANIFEST")"
fi
APP_VERSION="${APP_VERSION:-1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
bk_check_version --version "$APP_VERSION"
bk_check_version --build "$BUILD_NUMBER"
if [[ -n "$ENTITLEMENTS" ]]; then bk_check_entitlements "$ENTITLEMENTS"; fi
if [[ "${ICON_PATH%/}" == *.icon ]]; then
    ICON_PATH="${ICON_PATH%/}"
    LAYERED_ICON=1
    bk_check_layered_icon "$ICON_PATH"
fi
# Other tools run in other folders, and take a name that begins with a hyphen for an option
absolute() { if [[ -z "$1" || "$1" == /* ]]; then printf '%s\n' "$1"; else printf '%s\n' "$PWD/$1"; fi; }
ICON_PATH="$(absolute "$ICON_PATH")"
OUT_ROOT="$(absolute "$OUT_ROOT")"
ENTITLEMENTS="$(absolute "$ENTITLEMENTS")"
EXTRA_FRAMEWORKS=()
for f in ${FRAMEWORKS[@]+"${FRAMEWORKS[@]}"}; do
    if [[ ! "$f" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]; then echo "error: '$f' is no framework name. Write it as in MediaPlayer" >&2; exit 2; fi
    EXTRA_FRAMEWORKS+=(-framework "$f")
done
DISPLAY_NAME="${DISPLAY_NAME:-$APP_NAME}"
if [[ "$DISPLAY_NAME" == *[[:cntrl:]]* || ! "$DISPLAY_NAME" =~ [^[:space:]] ]]; then
    echo "error: use a nonempty display name without control characters" >&2
    exit 1
fi

GEN_FILE=""
cleanup_gen() {
    if [[ -n "$GEN_FILE" && -f "$GEN_FILE" ]]; then
        rm -f "$GEN_FILE"
    fi
}
trap cleanup_gen EXIT

GEN_LOCK=""
bk_profile "gen-entry"
if [[ -n "$APP_PKG_DIR" ]]; then
    PKG_ABS="$(cd "$APP_PKG_DIR" && pwd)"
    PKG_NAME="$(sed -n 's/^[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' "$PKG_ABS/package.blood" | head -n 1)"
    if [[ -z "$PKG_NAME" ]]; then
        echo "error: could not parse package name from $PKG_ABS/package.blood" >&2
        exit 1
    fi
    GEN_LOCK_DIR="$HOME/Library/Caches/bloodkit/locks"
    mkdir -p "$GEN_LOCK_DIR"
    GEN_LOCK="$GEN_LOCK_DIR/gen-$(printf '%s' "$PKG_ABS" | cksum | awk '{print $1}').lock"
    exec 7>>"$GEN_LOCK"
    while ! lockf -s -t 0 7; do sleep 0.02; done
    "$ROOT/scripts/gen-entry.sh" "$PKG_ABS" "$PKG_NAME" "$APP_NAME" "$BUNDLE_ID"
    GEN_FILE="$PKG_ABS/src/bk_entry_gen.blood"
    ENTRY="${PKG_NAME}.main"
fi

if [[ -z "$ENTRY" ]]; then
    echo "error: specify --app <pkg_dir> or --entry <pkg.main>" >&2
    exit 1
fi

# The oldest iOS an app runs on: for the compilers, Info.plist and the asset catalogue
MIN_IOS="17.4"
if [[ "$MODE" == "sim" ]]; then
    SDK="iphonesimulator"
    TARGET="arm64-apple-ios${MIN_IOS}-simulator"
    OUT_DIR="$OUT_ROOT/ios-sim"
    METALLIB="$BLOODKIT_DIR/ios/shaders_iossim.metallib"
else
    SDK="iphoneos"
    TARGET="arm64-apple-ios${MIN_IOS}"
    OUT_DIR="$OUT_ROOT/ios-device"
    METALLIB="$BLOODKIT_DIR/ios/shaders_ios.metallib"
fi

APP_DIR="$OUT_DIR/${APP_NAME}.app"
# iOS puts the executable and all resources in the same directory.
EXECUTABLE="$(bk_executable_name "$APP_NAME")"
case "$(printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]')" in
    info.plist|privacyinfo.xcprivacy|assets.car|appicon*.png|_codesignature|embedded.mobileprovision|pkginfo) EXECUTABLE="$EXECUTABLE.bin" ;;
esac
BIN_PATH="$APP_DIR/$EXECUTABLE"
# A resource must not take the place of what the bundle is made of
RESOURCE_FROM=() RESOURCE_NAMES=()
if [[ "${#RESOURCES[@]}" -gt 0 ]]; then
    CHECKED="$(mktemp "${TMPDIR:-/tmp}/bk_resources.XXXXXX")"
    bk_check_resources "$APP_DIR" "$EXECUTABLE" "${RESOURCES[@]}" > "$CHECKED" || { rm -f "$CHECKED"; exit 2; }
    while IFS= read -r -d '' from && IFS= read -r -d '' name; do
        RESOURCE_FROM+=("$from")
        RESOURCE_NAMES+=("$name")
    done < "$CHECKED"
    rm -f "$CHECKED"
fi
# bk.json is beside the workspace that is built, which is not where these scripts are for every app.
BK_WORKSPACE="${BK_WORKSPACE_ROOT:-$ROOT}"
# All that is in the bundle next to the binary. The Info.plist is written further down in this file.
ICON_HASH=""
if [[ "$ICON_SET" -eq 1 ]]; then
    case "$ICON_PATH" in
        *.png|*.icon) ICON_HASH="$( (find "$ICON_PATH" -type f -exec cat {} + 2>/dev/null) | cksum || true)" ;;
    esac
fi
MADE_WITH="$OUT_DIR/.${APP_NAME}.made-with"
MADE_NOW="$(printf '%q ' "$APP_NAME" "$DISPLAY_NAME" "$BUNDLE_ID" "$ACCENT" "$BACKGROUND_AUDIO" "$APP_VERSION" "$BUILD_NUMBER" ${RESOURCE_NAMES[@]+"${RESOURCE_NAMES[@]}"})$( (cat "$0" "$ROOT/scripts/app-metadata.sh" "$ROOT/scripts/accent-color.sh" "$ROOT/scripts/bk_app.py" "$BK_WORKSPACE/bk.json" \
    ${PRIVACY_MANIFEST:+"$PRIVACY_MANIFEST"} 2>/dev/null) | cksum || true)$ICON_HASH"
KEEP_BUNDLE=0
if [[ -n "$DEV" && -x "$BIN_PATH" && "$(cat "$MADE_WITH" 2>/dev/null)" == "$MADE_NOW" ]]; then
    KEEP_BUNDLE=1
else
    rm -rf "$APP_DIR" "$MADE_WITH"
fi
mkdir -p "$APP_DIR"

bk_profile "shader check"
echo "[1/6] Ensuring precompiled Metal 3.1 shaders ($SDK)..."
if ! "$ROOT/scripts/compile-metallib.sh" --check --bloodkit-dir "$BLOODKIT_DIR" > /dev/null; then
    "$ROOT/scripts/compile-metallib.sh" --bloodkit-dir "$BLOODKIT_DIR"
fi

OPT_LABEL="3"
if [[ "$SMALL" -eq 1 ]]; then OPT_LABEL="z, full lto"; fi
if [[ "$DEV" == "--dev" ]]; then OPT_LABEL="0"; fi
bk_profile "blood staticlib (opt $OPT_LABEL)"
echo "[2/6] Cross-compiling Blood entry '$ENTRY' -> staticlib ($TARGET)..."
OPT=(--opt 3 --lto off)
if [[ "$SMALL" -eq 1 ]]; then OPT=(--opt z --lto full); fi
if [[ "$DEV" == "--dev" ]]; then OPT=(--opt 0); fi
# Debug info for the dSYM. It is stripped from the app itself.
DEBUG_INFO=()
if [[ "$ARCHIVE" -eq 1 ]]; then OPT+=(--symbols); DEBUG_INFO=(-g); fi
"$BLOOD" build "$ENTRY" --release "${OPT[@]}" --target "$TARGET" --emit staticlib -o "$OUT_DIR/libapp.a"
if [[ -n "$GEN_LOCK" ]]; then
    rm -f "$GEN_FILE"
    GEN_FILE=""
    exec 7>&-
fi

bk_profile "host objects"
echo "[3/6] Compiling BloodKit Metal 3.1 + UIKit native host (0 warnings)..."
HOST_FILES=(mac/bloodkit_metal.m ios/bloodkit_uikit.m mac/bloodkit_audio.m mac/bloodkit_net.m mac/bloodkit_path.m mac/bloodkit_dev.m mac/bloodkit_db.m)
# Host objects are cached per build mode, SDK and flags, so variants never share an object.
HOST_CACHE_KEY="$MODE-$SDK"
if [[ "$SMALL" -eq 1 ]]; then HOST_CACHE_KEY="$HOST_CACHE_KEY-small"; fi
case "$DEV" in
    --dev) HOST_CACHE_KEY="$HOST_CACHE_KEY-dev" ;;
    --dev-release) HOST_CACHE_KEY="$HOST_CACHE_KEY-dev-release" ;;
esac
if [[ "$ARCHIVE" -eq 1 ]]; then HOST_CACHE_KEY="$HOST_CACHE_KEY-archive"; fi
HOST_CACHE_DIR="$OUT_DIR/host-cache/$HOST_CACHE_KEY"
mkdir -p "$HOST_CACHE_DIR"
HOST_ARCHIVE=""
HOST_READ_FLAGS="-arch arm64 -target $TARGET -std=c23 -fobjc-arc -O2"
for f in ${DEBUG_INFO[@]+"${DEBUG_INFO[@]}"}; do HOST_READ_FLAGS="$HOST_READ_FLAGS $f"; done
HOST_READ_FLAGS="$HOST_READ_FLAGS -Wall -Wextra -Werror -I'$BLOODKIT_DIR/mac'"
REAL_XCRUN="$(command -v xcrun 2>/dev/null || echo /usr/bin/xcrun)"
case "$REAL_XCRUN" in */_shims/bin/*) REAL_XCRUN="/usr/bin/xcrun" ;; esac
# One process prepares the shared cache and then checks all host depfiles. Bash 3.2's -nt loses subsecond changes.
HOST_PREP="$(BK_REAL_XCRUN="$REAL_XCRUN" /usr/bin/python3 - "$BK_HOST_CACHE_PY" "$HOST_CACHE_DIR" "$BLOODKIT_DIR" "$METALLIB" "$0" \
    "$SDK" "$TARGET" "$HOST_READ_FLAGS" "${HOST_FILES[@]}" <<'PYTHON'
import contextlib, io, os, re, runpy, shlex, sys
from pathlib import Path

helper, out, kit, shaders, script, sdk, target, flags = sys.argv[1:9]
sources = sys.argv[9:]
prepared = io.StringIO()
try:
    main = runpy.run_path(helper, run_name="bk_host_cache")["main"]
    sys.argv = [helper, "prepare", "--platform", "ios", "--kit", kit, "--sdk", sdk, "--target", target, "--flags", flags]
    with contextlib.redirect_stdout(prepared):
        status = main()
except (Exception, SystemExit) as error:
    status = error
if not status:
    print(prepared.getvalue(), end="")
    named = re.search(r"(?m)^BK_HOST_SOURCES=(.*)$", prepared.getvalue())
    if named:
        sources = shlex.split(named[1])[0].split()
cached = []
for source in sources:
    obj = os.path.join(out, Path(source).stem + ".o")
    try:
        stamp = os.stat(obj).st_mtime_ns
        # Clang writes a single Make rule, with continued lines and escaped spaces.
        rule = Path(obj + ".d").read_text().replace("\\\n", " ").replace("$$", "$")
        words = shlex.shlex(rule, posix=True)
        words.whitespace_split = True
        words.quotes = words.commenters = ""
        target_name, *deps = words
        if target_name != obj + ":" or os.path.join(kit, source) not in deps:
            continue
        if all(os.stat(path).st_mtime_ns < stamp for path in [*deps, shaders, script]):
            cached.append(source)
    except (OSError, ValueError):
        pass  # Missing input or unreadable rule: let clang rebuild.
print("CACHED=" + shlex.quote("".join(name + " " for name in cached)))
PYTHON
)"
CACHED=""
BK_HOST_CACHE_AVAILABLE=0
eval "$HOST_PREP"
if [[ "$BK_HOST_CACHE_AVAILABLE" == "1" && -n "${BK_HOST_SOURCES:-}" ]]; then
    read -r -a HOST_FILES <<< "$BK_HOST_SOURCES"
    HOST_ARCHIVE="$BK_HOST_ARCHIVE"
fi

HOST_OBJS=()
HOST_PIDS=()
for f in "${HOST_FILES[@]}"; do
    name="$(basename "$f" .m)"
    obj="$HOST_CACHE_DIR/$name.o"
    HOST_OBJS+=("$obj")
    if [[ " $CACHED" == *" $f "* ]]; then continue; fi
    # A failed compile must not leave a new dependency list beside an old object.
    rm -f "$obj"
    xcrun -sdk "$SDK" clang \
        -arch arm64 -target "$TARGET" \
        -std=c23 -fobjc-arc -O2 ${DEBUG_INFO[@]+"${DEBUG_INFO[@]}"} -Wall -Wextra -Werror \
        -I"$BLOODKIT_DIR/mac" \
        -MMD -MF "$obj.d" \
        -c "$BLOODKIT_DIR/$f" \
        -o "$obj" &
    HOST_PIDS+=($!)
done
# Cache copies and real compiles alike run side by side.
HOST_FAILED=0
for pid in ${HOST_PIDS[@]+"${HOST_PIDS[@]}"}; do wait "$pid" || HOST_FAILED=1; done
if [[ "$HOST_FAILED" -ne 0 ]]; then exit 1; fi
# Keep the object paths beside the bundle for tools and tests that expect them.
for f in "${HOST_FILES[@]}"; do
    name="$(basename "$f" .m)"
    obj="$HOST_CACHE_DIR/$name.o"
    old="$OUT_DIR/$name.o"
    if [[ ! "$old" -ef "$obj" ]]; then
        rm -f "$old"
        if [[ -f "$obj" ]]; then ln "$obj" "$old" 2>/dev/null || cp "$obj" "$old"; fi
    fi
done

# Full LTO leaves Blood's code generation to the linker. Keep its object file, or the dSYM has no lines of Blood.
LTO_OBJ=()
# The linker generates it for a plain arm64, and stops at the AES and SHA instructions in Blood's TLS. Every iPhone and iPad
# that runs iOS 17.4 has them.
if [[ "$SMALL" -eq 1 ]]; then LTO_OBJ=(-Xlinker -mllvm -Xlinker -mattr=+crypto); fi
if [[ "$ARCHIVE" -eq 1 && "$SMALL" -eq 1 ]]; then LTO_OBJ+=(-Xlinker -object_path_lto -Xlinker "$OUT_DIR/lto.o"); fi

bk_profile "link"
echo "[4/6] Linking ${APP_NAME}.app ($TARGET)..."
HOST_LINK=("${HOST_OBJS[@]}")
if [[ -n "$HOST_ARCHIVE" && -f "$HOST_ARCHIVE" ]]; then
    HOST_LINK=()
fi
xcrun -sdk "$SDK" clang \
    -arch arm64 -target "$TARGET" \
    -fobjc-arc -O2 -Wl,-dead_strip ${LTO_OBJ[@]+"${LTO_OBJ[@]}"} \
    "$OUT_DIR/libapp.a" \
    ${HOST_LINK[@]+"${HOST_LINK[@]}"} \
    ${HOST_ARCHIVE:+"$HOST_ARCHIVE"} \
    -framework Network -framework UIKit \
    -framework Foundation \
    -framework Metal \
    -framework QuartzCore \
    -framework CoreText \
    -framework CoreGraphics \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework Security \
    -framework UserNotifications \
    -framework LocalAuthentication \
    -framework AVFoundation \
    -framework AVFAudio \
    -framework CoreVideo \
    -framework CoreMedia \
    -lsqlite3 \
    ${EXTRA_FRAMEWORKS[@]+"${EXTRA_FRAMEWORKS[@]}"} \
    -o "$BIN_PATH"

if [[ -z "$DEV" ]] && LC_ALL=C grep -aq "__bk_dev_build__" "$BIN_PATH"; then
    rm -rf "$APP_DIR"
    echo "error: this build has the dev loop's code in it. Build from the project itself, not from build/.dev." >&2
    exit 1
fi

if [[ "$ARCHIVE" -eq 1 ]]; then
    # While the object files are still there: the binary only points at their debug info.
    DSYM="$OUT_DIR/$EXECUTABLE.dSYM"
    rm -rf "$DSYM"
    xcrun dsymutil "$BIN_PATH" -o "$DSYM"
    xcrun strip -S -x "$BIN_PATH"
    BIN_UUID="$(xcrun dwarfdump --uuid "$BIN_PATH" | awk '{ print $2 }')"
    DSYM_UUID="$(xcrun dwarfdump --uuid "$DSYM" | awk '{ print $2 }')"
    if [[ -z "$BIN_UUID" || "$BIN_UUID" != "$DSYM_UUID" ]]; then
        echo "error: the dSYM (${DSYM_UUID:-no UUID}) does not match the app (${BIN_UUID:-no UUID})" >&2
        exit 1
    fi
fi

bk_profile "icon, Info.plist, assets"
if [[ "$KEEP_BUNDLE" -eq 0 ]]; then
echo "[5/6] Generating App Icon & Info.plist..."
ICON_PNG="$APP_DIR/AppIcon60x60@3x.png"
if [[ "$ARCHIVE" -eq 1 || "$LAYERED_ICON" -eq 1 ]]; then
    :  # From the asset catalogue, below
elif [[ -f "$ICON_PATH" && "$ICON_PATH" == *.png ]]; then
    sips -z 180 180 "$ICON_PATH" --out "$ICON_PNG" >/dev/null 2>&1 || cp "$ICON_PATH" "$ICON_PNG"
    sips -z 120 120 "$ICON_PATH" --out "$APP_DIR/AppIcon60x60@2x.png" >/dev/null 2>&1 || true
    sips -z 152 152 "$ICON_PATH" --out "$APP_DIR/AppIcon76x76@2x~ipad.png" >/dev/null 2>&1 || true
else
    # Every app gets the same placeholder, and drawing it in Python takes 170 ms: draw it once.
    ICON_CACHE="${BK_ICON_CACHE:-$HOME/Library/Caches/bloodkit/placeholder-icons}/$(cksum < "$0" | tr ' ' '-')"
    if [[ ! -d "$ICON_CACHE" ]]; then
    mkdir -p "$(dirname "$ICON_CACHE")"
    ICON_STAGE="$(mktemp -d "$(dirname "$ICON_CACHE")/.new.XXXXXX")"
    # Render a crisp crimson Liquid Glass BloodKit icon via CoreGraphics (zero external tools required!)
    python3 - "$ICON_STAGE" <<'PY'
import sys, os, math, struct, zlib

out_dir = sys.argv[1]

def write_png(path, w, h, rgba):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    raw = bytearray()
    stride = w * 4
    for y in range(h):
        raw.append(0)
        raw.extend(rgba[y*stride:(y+1)*stride])
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)

def render_icon(sz):
    buf = bytearray(sz * sz * 4)
    inv = 1.0 / sz
    for y in range(sz):
        ny = y * inv
        for x in range(sz):
            nx = x * inv
            # Deep obsidian -> crimson radial aurora backdrop
            dx, dy = nx - 0.5, ny - 0.48
            d = math.hypot(dx, dy)
            r = 0.08 + 0.34 * max(0.0, 1.0 - d * 1.45) + 0.14 * (1.0 - ny)
            g = 0.04 + 0.05 * max(0.0, 1.0 - d * 1.5)
            b = 0.11 + 0.14 * max(0.0, 1.0 - math.hypot(nx - 0.72, ny - 0.25) * 1.6)

            # Teardrop / Liquid Glass droplet SDF centered at (0.5, 0.54)
            px = (nx - 0.5) * 2.4
            py = (ny - 0.56) * 2.4
            if py < 0.0:
                t = max(0.0, min(1.0, -py / 0.85))
                rad = 0.52 * ((1.0 - t) ** 1.15)
                drop = abs(px) - rad
                if py < -0.82:
                    drop = math.hypot(px, py + 0.82)
            else:
                drop = math.hypot(px, py) - 0.52

            if drop < 0.02:
                edge = max(0.0, min(1.0, (0.02 - drop) / 0.04))
                # Glossy ruby glass interior + specular top-left rim
                glow = max(0.0, 1.0 - math.hypot(px + 0.18, py + 0.12) * 1.2)
                rim = math.exp(-abs(drop) * 28.0) * (0.45 + 0.55 * max(0.0, -px * 0.6 - py * 0.8))
                dr = min(1.0, 0.84 + 0.16 * glow + rim * 0.7)
                dg = min(1.0, 0.10 + 0.24 * glow + rim * 0.65)
                db = min(1.0, 0.20 + 0.22 * glow + rim * 0.75)
                r = r * (1.0 - edge) + dr * edge
                g = g * (1.0 - edge) + dg * edge
                b = b * (1.0 - edge) + db * edge

            idx = (y * sz + x) * 4
            buf[idx]     = int(max(0, min(255, r * 255)))
            buf[idx + 1] = int(max(0, min(255, g * 255)))
            buf[idx + 2] = int(max(0, min(255, b * 255)))
            buf[idx + 3] = 255
    return buf

for name, sz in [("AppIcon60x60@2x.png", 120), ("AppIcon60x60@3x.png", 180), ("AppIcon76x76@2x~ipad.png", 152)]:
    write_png(os.path.join(out_dir, name), sz, sz, render_icon(sz))
PY
    # A rename publishes all three at once, so a reader never sees a part of the set.
    mv "$ICON_STAGE" "$ICON_CACHE" 2>/dev/null || true
    rm -rf "$ICON_STAGE"
    fi
    cp "$ICON_CACHE"/*.png "$APP_DIR/"
fi

PLIST_NAME="$(bk_plist_text "$APP_NAME")"
PLIST_EXECUTABLE="$(bk_plist_text "$EXECUTABLE")"
PLIST_DISPLAY="$(bk_plist_text "$DISPLAY_NAME")"
cat > "$APP_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>${PLIST_EXECUTABLE}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>${PLIST_NAME}</string>
    <key>CFBundleDisplayName</key><string>${PLIST_DISPLAY}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSRequiresIPhoneOS</key><true/>
    <key>MinimumOSVersion</key><string>${MIN_IOS}</string>
    <key>ITSAppUsesNonExemptEncryption</key><${NON_EXEMPT}/>
    <key>UIRequiredDeviceCapabilities</key>
    <array><string>arm64</string></array>
    <key>CADisableMinimumFrameDurationOnPhone</key><true/>
    <key>NSFaceIDUsageDescription</key><string>Authenticate with Face ID in ${PLIST_DISPLAY}.</string>
    <key>CFBundleIcons</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconFiles</key>
            <array>
                <string>AppIcon60x60</string>
            </array>
        </dict>
    </dict>
    <key>CFBundleIcons~ipad</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconFiles</key>
            <array>
                <string>AppIcon60x60</string>
                <string>AppIcon76x76</string>
            </array>
        </dict>
    </dict>
    <key>UILaunchScreen</key><dict/>
    <key>UIDeviceFamily</key>
    <array><integer>1</integer><integer>2</integer></array>
    <key>UISupportedInterfaceOrientations</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
        <string>UIInterfaceOrientationLandscapeLeft</string>
        <string>UIInterfaceOrientationLandscapeRight</string>
    </array>
    <key>UISupportedInterfaceOrientations~ipad</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
        <string>UIInterfaceOrientationPortraitUpsideDown</string>
        <string>UIInterfaceOrientationLandscapeLeft</string>
        <string>UIInterfaceOrientationLandscapeRight</string>
    </array>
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
</dict>
</plist>
EOF

if [[ "$BACKGROUND_AUDIO" -eq 1 ]]; then
    plutil -insert UIBackgroundModes -json '["audio"]' "$APP_DIR/Info.plist"
fi

if [[ "$MODE" == "device" ]]; then
    # What Xcode writes about itself into every device build. App Store Connect reads it.
    add_built_with() {
        if [[ -z "$2" ]]; then echo "error: could not read $1 from the active Xcode ($(xcode-select -p))" >&2; exit 1; fi
        plutil -insert "$1" -string "$2" "$APP_DIR/Info.plist"
    }
    PLATFORM_DIR="$(xcrun --sdk "$SDK" --show-sdk-platform-path)"
    SDK_VERSION="$(xcrun --sdk "$SDK" --show-sdk-version)"
    XCODE_VERSION="$(xcodebuild -version)"
    plutil -insert CFBundleSupportedPlatforms -json '["iPhoneOS"]' "$APP_DIR/Info.plist"
    # Xcode 27.2 is 2720, and 16.2.1 is 1621
    add_built_with DTXcode "$(awk '$1 == "Xcode" { split($2, v, "."); printf "%02d%d%d", v[1], v[2], v[3] }' <<< "$XCODE_VERSION")"
    add_built_with DTXcodeBuild "$(awk '/^Build version/ { print $3 }' <<< "$XCODE_VERSION")"
    add_built_with DTSDKName "${SDK}${SDK_VERSION}"
    add_built_with DTSDKBuild "$(xcrun --sdk "$SDK" --show-sdk-build-version)"
    add_built_with DTPlatformName "$(plutil -extract AdditionalInfo.DTPlatformName raw "$PLATFORM_DIR/Info.plist")"
    add_built_with DTPlatformVersion "$(plutil -extract AdditionalInfo.DTPlatformVersion raw "$PLATFORM_DIR/Info.plist")"
    add_built_with DTPlatformBuild "$(plutil -extract ProductBuildVersion raw "$PLATFORM_DIR/version.plist")"
    add_built_with DTCompiler "$(plutil -extract DefaultProperties.DEFAULT_COMPILER raw "$PLATFORM_DIR/Info.plist")"
    add_built_with BuildMachineOSBuild "$(sw_vers -buildVersion)"
fi
# Why BloodKit calls the APIs that Apple wants a reason for
if [[ -n "$PRIVACY_MANIFEST" ]]; then
    printf '%s\n' "$MERGED_PRIVACY" > "$APP_DIR/PrivacyInfo.xcprivacy"
elif [[ "$MODE" == "device" ]]; then
    cp "$HOST_PRIVACY" "$APP_DIR/"
fi

CATALOG_ICON=()
if [[ "$ICON_SET" -eq 1 && ( "$ARCHIVE" -eq 1 || "$LAYERED_ICON" -eq 1 ) ]]; then
    plutil -remove CFBundleIcons "$APP_DIR/Info.plist"
    plutil -remove CFBundleIcons~ipad "$APP_DIR/Info.plist"
    CATALOG_ICON=("$ICON_PATH")
fi
# Skip actool when there is neither an accent colour nor a configured icon for the catalogue.
if [[ -n "$ACCENT" || "${#CATALOG_ICON[@]}" -gt 0 ]]; then
    "$ROOT/scripts/accent-color.sh" "$ACCENT" "$SDK" "$MIN_IOS" "$APP_DIR" "$APP_DIR/Info.plist" ${CATALOG_ICON[@]+"${CATALOG_ICON[@]}"}
fi

# documents, ios.files_app and ios.info_plist from bk.json
if [[ -n "$APP_PKG_DIR" && -f "$BK_WORKSPACE/bk.json" ]]; then
    /usr/bin/python3 -I -B "$ROOT/scripts/bk_app.py" plist "$BK_WORKSPACE" ios "$PKG_ABS" "$APP_DIR/Info.plist"
fi
plutil -lint -s "$APP_DIR/Info.plist"
if [[ -n "$DEV" ]]; then echo "$MADE_NOW" > "$MADE_WITH"; fi
fi

for ((i = 0; i < ${#RESOURCE_NAMES[@]}; i++)); do
    to="$APP_DIR/${RESOURCE_NAMES[i]}"
    # Only a bundle that the dev loop kept has it already
    if [[ "$KEEP_BUNDLE" -eq 1 ]]; then
        rm -rf "$to"
    elif [[ -e "$to" || -L "$to" ]]; then
        echo "error: the build made a '${RESOURCE_NAMES[i]}' of its own. Give the resource another name" >&2; exit 1
    fi
    # What links point to, as nothing they point to is on the phone
    cp -RL "${RESOURCE_FROM[i]}" "$to"
done

bk_profile "sign"
echo "[6/6] Signing $APP_DIR..."
SIGN=(--force --sign "${CODESIGN_IDENTITY:--}")
# An archive is made offline. The App Store signs again and needs no timestamp.
if [[ "$ARCHIVE" -eq 1 ]]; then SIGN+=(--timestamp=none); fi
if [[ -n "$ENTITLEMENTS" ]]; then
    # codesign takes only XML, and no comments in it
    plutil -convert xml1 -o "$OUT_DIR/entitlements.plist" "$ENTITLEMENTS"
    SIGN+=(--entitlements "$OUT_DIR/entitlements.plist")
fi
codesign "${SIGN[@]}" "$APP_DIR"
codesign --verify --strict "$APP_DIR"
if [[ "$ARCHIVE" -eq 1 && "$(xcrun dwarfdump --uuid "$BIN_PATH" | awk '{ print $2 }')" != "$DSYM_UUID" ]]; then
    echo "error: the program in the signed app is not the one that was built" >&2
    exit 1
fi

echo "Built $MODE bundle: $APP_DIR ($(du -sh "$BIN_PATH" | awk '{print $1}') binary)"
file "$BIN_PATH"
bk_profile_report

if [[ "$DO_RUN" -eq 1 && "$MODE" == "sim" ]]; then
    UDID="$(/usr/bin/python3 -B - "$ROOT/scripts" "$UDID" <<'PYTHON'
import sys
sys.path.insert(0, sys.argv[1])
import dev_loop

try:
    device, _ = dev_loop.choose_ios_simulator(sys.argv[2], allow_boot=True)
except dev_loop.Stop as error:
    sys.exit(str(error))
print(device["udid"])
PYTHON
)"
    # Boot if necessary and wait until the chosen device can install the app.
    xcrun simctl bootstatus "$UDID" -b
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl install "$UDID" "$APP_DIR"
    xcrun simctl launch "$UDID" "$BUNDLE_ID"
fi
