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
    BK_HOST_CACHE_PY="$BK_HELPER_DIR/bk_host_cache_261f9fb5905f.py"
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
REAL_XCRUN="$(command -v xcrun 2>/dev/null || echo /usr/bin/xcrun)"
case "$REAL_XCRUN" in */_shims/bin/*) REAL_XCRUN="/usr/bin/xcrun" ;; esac
# One process prepares the shared cache and then checks all host depfiles. Bash 3.2's -nt loses subsecond changes.
HOST_PREP="$(BK_REAL_XCRUN="$REAL_XCRUN" /usr/bin/python3 - "$BK_HOST_CACHE_PY" "$HOST_CACHE_DIR" "$BLOODKIT_DIR" "$METALLIB" "$0" \
    "$SDK" "$TARGET" "$ARCHIVE" "${HOST_FILES[@]}" <<'PYTHON'
import contextlib, io, os, re, runpy, shlex, sys
from pathlib import Path

helper, out, kit, shaders, script, sdk, target, archive = sys.argv[1:9]
sources = sys.argv[9:]
prepared = io.StringIO()
cache = runpy.run_path(helper, run_name="bk_host_cache")
flags = cache["host_flags"]("ios", kit, target, archive == "1")
print("HOST_COMPILE_FLAGS=(" + shlex.join(flags) + ")")
sys.argv = [helper, "prepare", "--platform", "ios", "--kit", kit, "--sdk", sdk, "--target", target, "--flags", shlex.join(flags)]
with contextlib.redirect_stdout(prepared):
    status = cache["main"]()
if status:
    sys.exit(status)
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
        "${HOST_COMPILE_FLAGS[@]}" \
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
    adapter=("$ROOT/scripts/bk_app.py")
    if [[ -f "$ROOT/scripts/bk_ship.py" ]]; then adapter=("$ROOT/scripts/bk_ship.py" _app); fi
    /usr/bin/python3 -I -B "${adapter[@]}" plist "$BK_WORKSPACE" ios "$PKG_ABS" "$APP_DIR/Info.plist"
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
    /usr/bin/python3 -B - "$UDID" <<'PY'
import os, subprocess, sys
try:
    subprocess.run(["xcrun", "simctl", "bootstatus", sys.argv[1], "-b"], check=True,
                   timeout=float(os.getenv("BK_SIM_BOOT_TIMEOUT", "90")))
except subprocess.TimeoutExpired:
    print("bk: simulator boot timed out. Check bk doctor or increase BK_SIM_BOOT_TIMEOUT.", file=sys.stderr)
    sys.exit(124)
PY
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl install "$UDID" "$APP_DIR"
    xcrun simctl launch "$UDID" "$BUNDLE_ID"
fi
