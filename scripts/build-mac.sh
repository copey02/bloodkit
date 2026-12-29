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
    BK_HOST_CACHE_PY="$BK_HELPER_DIR/bk_host_cache_7f435371455e.py"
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
HOST_PREP="$(BK_REAL_CLANG="$REAL_CLANG" /usr/bin/python3 -B "$BK_HOST_CACHE_PY" prepare \
    --platform mac --kit "$BLOODKIT_DIR" --sdk macosx --target arm64-apple-macosx15.0)"
eval "$HOST_PREP"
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
