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
