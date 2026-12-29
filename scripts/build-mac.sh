#!/usr/bin/env bash
# Build & bundle a BloodKit macOS .app (supports declarative `--app <pkg_dir>` with auto-generated entrypoints).
#
# Usage:
#   ./scripts/build-mac.sh --app examples/rows100k --name Rows100k --bundle-id dev.bloodkit.rows100k [--accent 8B3DFF[,DARK]] [--run]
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
BUNDLE_ID="dev.bloodkit.app"
OUT_ROOT="$ROOT/build"
ACCENT=""
DO_RUN=0
RUN_BACKGROUND=0
SMALL=0
DEV=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) APP_PKG_DIR="$2"; shift 2 ;;
        --entry) ENTRY="$2"; shift 2 ;;
        --name) APP_NAME="$2"; shift 2 ;;
        --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
        --out-dir) OUT_ROOT="$2"; shift 2 ;;
        --accent) ACCENT="$2"; shift 2 ;;
        --run) DO_RUN=1; shift ;;
        --background) DO_RUN=1; RUN_BACKGROUND=1; shift ;;
        --small) SMALL=1; shift ;;
        --profile) export BK_PROFILE=1; shift ;;
        # For dev.sh, in its own copy of the code: keeps the bundle and only puts the new binary in it.
        --dev|--dev-release) DEV="$1"; shift ;;
        -h|--help)
            echo "Usage: $0 [--app PKG_DIR | --entry PKG.main] [--name AppName] [--bundle-id id] [--out-dir dir] [--accent RRGGBB[,DARK_RRGGBB]] [--small] [--profile] [--run] [--background]"
            echo "  --small       Optimize Blood code for size instead of speed."
            echo "  --background  Run without taking focus (implies --run; open -g with --bk-background)."
            exit 0
            ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

if [[ "$SMALL" -eq 1 && "$DEV" == "--dev" ]]; then
    echo "error: --small is for release builds and can't be combined with --dev" >&2
    exit 2
fi

source "$ROOT/scripts/app-metadata.sh"
bk_profile "setup and gen-entry"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"

GEN_FILE=""
GEN_PREV=""
TEMP_BIN=""
cleanup() {
    if [[ -n "$GEN_FILE" && -f "$GEN_FILE" ]]; then
        rm -f "$GEN_FILE"
    fi
    if [[ -n "$GEN_PREV" && -f "$GEN_PREV" ]]; then rm -f "$GEN_PREV"; fi
    if [[ -n "$TEMP_BIN" ]]; then rm -f "$TEMP_BIN"; fi
}
trap cleanup EXIT

if [[ -n "$APP_PKG_DIR" ]]; then
    PKG_ABS="$(cd "$APP_PKG_DIR" && pwd)"
    PKG_NAME="$(sed -n 's/^[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' "$PKG_ABS/package.blood" | head -n 1)"
    if [[ -z "$PKG_NAME" ]]; then
        echo "error: could not parse package name from $PKG_ABS/package.blood" >&2
        exit 1
    fi
    GEN_FILE="$PKG_ABS/src/bk_entry_gen.blood"
    if [[ -f "$GEN_FILE" ]]; then
        GEN_PREV="$(mktemp "$OUT_ROOT/.bk-gen.XXXXXXXX")"
        cp -p "$GEN_FILE" "$GEN_PREV"
    fi
    GEN_LOCK_DIR="$HOME/Library/Caches/bloodkit/locks"
    mkdir -p "$GEN_LOCK_DIR"
    GEN_LOCK="$GEN_LOCK_DIR/gen-$(printf '%s' "$PKG_ABS" | cksum | awk '{print $1}').lock"
    exec 7>>"$GEN_LOCK"
    while ! lockf -s -t 0 7; do sleep 0.02; done
    "$ROOT/scripts/gen-entry.sh" "$PKG_ABS" "$PKG_NAME" "$APP_NAME" "$BUNDLE_ID"
    # Unchanged generated entry keeps its old mtime so Blood does not recompile main glue.
    if [[ -n "$GEN_PREV" ]]; then
        if cmp -s "$GEN_PREV" "$GEN_FILE"; then touch -r "$GEN_PREV" "$GEN_FILE"; fi
        rm -f "$GEN_PREV"; GEN_PREV=""
    fi
    ENTRY="${PKG_NAME}.main"
fi

if [[ -z "$ENTRY" ]]; then
    echo "error: specify --app <pkg_dir> or --entry <pkg.main>" >&2
    exit 1
fi

mkdir -p "$OUT_ROOT"
BIN_OUT="$OUT_ROOT/${APP_NAME}"
# Keep the other targets' folders free. The compiler also treats a backslash as a path separator.
case "$(printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]')" in
    ios-device|ios-sim|.dev|*\\*)
        TEMP_BIN="$(mktemp "$OUT_ROOT/.bk-link.XXXXXXXX")"
        BIN_OUT="$TEMP_BIN" ;;
esac
OPT_LABEL="3, thin lto"
if [[ "$SMALL" -eq 1 ]]; then OPT_LABEL="z, full lto"; fi
if [[ "$DEV" == "--dev" ]]; then OPT_LABEL="0"; fi
bk_profile "host cache"
echo "[1/2] Building macOS binary '$ENTRY' -> $BIN_OUT..."
OPT=(--opt 3 --lto thin)
if [[ "$SMALL" -eq 1 ]]; then OPT=(--opt z --lto full); fi
if [[ "$DEV" == "--dev" ]]; then OPT=(--opt 0); fi
# Reuse bloodkit's compiled Objective-C host when its content key is warm.
OLD_PATH="$PATH"
REAL_CLANG="$(command -v clang 2>/dev/null || echo /usr/bin/clang)"
case "$REAL_CLANG" in */_shims/bin/*) REAL_CLANG="/usr/bin/clang" ;; esac
HOST_FLAGS="-arch arm64 -target arm64-apple-macosx15.0 -std=c23 -fobjc-arc -O2 -Wall -Wextra -I'$BLOODKIT_DIR/mac'"
PREP_CACHE="$OUT_ROOT/.bk-host-prep.mac"
SDK_SETTINGS="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/SDKSettings.json"
CLANG_BIN="/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
HOST_STAMP=""
if [[ -r "$SDK_SETTINGS" && -x "$CLANG_BIN" && -d "$BLOODKIT_DIR/mac" ]]; then
    HOST_STAMP="$( { printf '%s\n' "$BLOODKIT_DIR" "$HOST_FLAGS"; find "$BLOODKIT_DIR/mac" "$BLOODKIT_DIR/ios" -type f \( -name '*.m' -o -name '*.inc' -o -name '*.h' -o -name '*.metallib' \) -exec stat -f '%m %z %N' {} + 2>/dev/null | sort; stat -f '%m %z' "$SDK_SETTINGS" "$CLANG_BIN"; } | cksum )"
fi
if [[ -n "$HOST_STAMP" && -f "$PREP_CACHE" ]] && head -n 1 "$PREP_CACHE" | grep -qxF "# $HOST_STAMP" && grep -q "^BK_HOST_SHIM=" "$PREP_CACHE"; then
    source "$PREP_CACHE"
    if [[ ! -d "${BK_HOST_ENTRY:-}" || ! -x "${BK_HOST_SHIM:-}/clang" ]]; then
        unset BK_HOST_ENTRY BK_HOST_KEY BK_HOST_ARCHIVE BK_KIT BK_HOST_SHIM BK_HOST_SOURCES
    fi
fi
if [[ -z "${BK_HOST_ENTRY:-}" || ! -x "${BK_HOST_SHIM:-}/clang" ]]; then
    HOST_PREP="$(BK_REAL_CLANG="$REAL_CLANG" "$BK_HOST_CACHE_PY" prepare --platform mac --kit "$BLOODKIT_DIR" --sdk macosx --target arm64-apple-macosx15.0 --flags "$HOST_FLAGS" 2>/dev/null || true)"
    if [[ -n "$HOST_PREP" ]]; then
        eval "$HOST_PREP"
        if [[ -n "$HOST_STAMP" ]]; then { printf '# %s\n' "$HOST_STAMP"; printf '%s\n' "$HOST_PREP"; } > "$PREP_CACHE.tmp.$$" && mv -f "$PREP_CACHE.tmp.$$" "$PREP_CACHE" 2>/dev/null || true; fi
    fi
fi
bk_profile "blood build and link (opt $OPT_LABEL)"
# Keep the executable in sync with bundle-app.sh even when the shell exports a newer target.
MACOSX_DEPLOYMENT_TARGET=15.0 "$BLOOD" build "$ENTRY" --release "${OPT[@]}" -o "$BIN_OUT"
PATH="$OLD_PATH"
if [[ -n "${GEN_LOCK:-}" ]]; then
    rm -f "$GEN_FILE"
    GEN_FILE=""
    exec 7>&-
fi

if [[ -z "$DEV" ]] && LC_ALL=C grep -aq "__bk_dev_build__" "$BIN_OUT"; then
    rm -f "$BIN_OUT"
    echo "error: this build has the dev loop's code in it. Build from the project itself, not from build/.dev." >&2
    exit 1
fi

EXECUTABLE="$(bk_executable_name "$APP_NAME")"
APP_BIN="$OUT_ROOT/${APP_NAME}.app/Contents/MacOS/$EXECUTABLE"
# All that is in the bundle next to the binary. The Info.plist is written in bundle-app.sh.
MADE_WITH="$OUT_ROOT/.${APP_NAME}.made-with"
# bk.json is beside the workspace that is built, which is not where these scripts are for every app.
BK_WORKSPACE="${BK_WORKSPACE_ROOT:-$ROOT}"
bk_profile "bundle, assets, sign"
# On a case-insensitive filesystem two spellings of the name can resolve to this same file.
MADE_NOW="$(printf '%q ' "$APP_NAME" "$BUNDLE_ID" "$ACCENT")$(cat "$ROOT/scripts/bundle-app.sh" "$ROOT/scripts/app-metadata.sh" "$ROOT/scripts/accent-color.sh" "$ROOT/scripts/bk_app.py" "$BK_WORKSPACE/bk.json" 2>/dev/null | cksum || true)"
if [[ -n "$DEV" && -x "$APP_BIN" && "$(cat "$MADE_WITH" 2>/dev/null)" == "$MADE_NOW" ]]; then
    # A new file in place of the old one: the app that still runs keeps its own.
    mv -f "$BIN_OUT" "$APP_BIN"
    codesign --force --sign - "$OUT_ROOT/${APP_NAME}.app" 2>/dev/null
    bk_profile_report
    exit 0
fi

echo "[2/2] Bundling ${APP_NAME}.app..."
rm -f "$MADE_WITH"
BK_PLIST_ROOT="$BK_WORKSPACE" BK_PLIST_APP="${PKG_ABS:-}" \
    "$ROOT/scripts/bundle-app.sh" "$BIN_OUT" "$APP_NAME" "$BUNDLE_ID" "$OUT_ROOT" "" "$ACCENT"

if [[ -n "$DEV" ]]; then echo "$MADE_NOW" > "$MADE_WITH"; fi
bk_profile_report

if [[ "$DO_RUN" -eq 1 ]]; then
    if [[ "$RUN_BACKGROUND" -eq 1 ]]; then
        BK_BACKGROUND=1 open -g -n "$OUT_ROOT/${APP_NAME}.app" --args --bk-background
    else
        open "$OUT_ROOT/${APP_NAME}.app"
    fi
fi
