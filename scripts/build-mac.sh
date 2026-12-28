#!/usr/bin/env bash
# Build & bundle a BloodKit macOS .app (supports declarative `--app <pkg_dir>` with auto-generated entrypoints).
#
# Usage:
#   ./scripts/build-mac.sh --app examples/rows100k --name Rows100k --bundle-id dev.bloodkit.rows100k [--accent 8B3DFF[,DARK]] [--languages en,de] [--run]
#   With --entry PKG.main in place of --app, it builds an entry point you wrote yourself.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"

APP_PKG_DIR=""
ENTRY=""
APP_NAME="BloodKitApp"
BUNDLE_ID="dev.bloodkit.app"
OUT_ROOT="$ROOT/build"
ACCENT=""
LANGUAGES=""
DO_RUN=0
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
        --languages)
            if [[ -z "${2:-}" || "$2" == --* ]]; then echo "error: --languages requires a value" >&2; exit 2; fi
            LANGUAGES="$2"; shift 2 ;;
        --run) DO_RUN=1; shift ;;
        --small) SMALL=1; shift ;;
        # For dev.sh, in its own copy of the code: keeps the bundle and only puts the new binary in it.
        --dev|--dev-release) DEV="$1"; shift ;;
        -h|--help)
            echo "Usage: $0 [--app PKG_DIR | --entry PKG.main] [--name AppName] [--bundle-id id] [--out-dir dir] [--accent RRGGBB[,DARK_RRGGBB]] [--languages en,de] [--small] [--run]"
            echo "  --small  Optimize Blood code for size instead of speed."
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
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"
if [[ -n "$LANGUAGES" ]]; then bk_check_languages "$LANGUAGES"; fi

GEN_FILE=""
TEMP_BIN=""
cleanup() {
    if [[ -n "$GEN_FILE" && -f "$GEN_FILE" ]]; then
        rm -f "$GEN_FILE"
    fi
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
    "$ROOT/scripts/gen-entry.sh" "$PKG_ABS" "$PKG_NAME" "$APP_NAME" "$BUNDLE_ID"
    GEN_FILE="$PKG_ABS/src/bk_entry_gen.blood"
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
echo "[1/2] Building macOS binary '$ENTRY' -> $BIN_OUT..."
OPT=(--opt 3 --lto thin)
if [[ "$SMALL" -eq 1 ]]; then OPT=(--opt z --lto full); fi
if [[ "$DEV" == "--dev" ]]; then OPT=(--opt 0); fi
# Keep the executable in sync with bundle-app.sh even when the shell exports a newer target.
MACOSX_DEPLOYMENT_TARGET=15.0 "$BLOOD" build "$ENTRY" --release "${OPT[@]}" -o "$BIN_OUT"

if [[ -z "$DEV" ]] && LC_ALL=C grep -aq "__bk_dev_build__" "$BIN_OUT"; then
    rm -f "$BIN_OUT"
    echo "error: this build has the dev loop's code in it. Build from the project itself, not from build/.dev." >&2
    exit 1
fi

EXECUTABLE="$(bk_executable_name "$APP_NAME")"
APP_BIN="$OUT_ROOT/${APP_NAME}.app/Contents/MacOS/$EXECUTABLE"
# All that is in the bundle next to the binary. The Info.plist is written in bundle-app.sh.
MADE_WITH="$OUT_ROOT/.${APP_NAME}.made-with"
# On a case-insensitive filesystem two spellings of the name can resolve to this same file.
MADE_NOW="$(printf '%q ' "$APP_NAME" "$BUNDLE_ID" "$ACCENT" "$LANGUAGES")$(cat "$ROOT/scripts/bundle-app.sh" "$ROOT/scripts/app-metadata.sh" "$ROOT/scripts/accent-color.sh" | cksum)"
if [[ -n "$DEV" && -x "$APP_BIN" && "$(cat "$MADE_WITH" 2>/dev/null)" == "$MADE_NOW" ]]; then
    # A new file in place of the old one: the app that still runs keeps its own.
    mv -f "$BIN_OUT" "$APP_BIN"
    codesign --force --sign - "$OUT_ROOT/${APP_NAME}.app" 2>/dev/null
    exit 0
fi

echo "[2/2] Bundling ${APP_NAME}.app..."
rm -f "$MADE_WITH"
"$ROOT/scripts/bundle-app.sh" "$BIN_OUT" "$APP_NAME" "$BUNDLE_ID" "$OUT_ROOT" "" "$ACCENT" "$LANGUAGES"

if [[ -n "$DEV" ]]; then echo "$MADE_NOW" > "$MADE_WITH"; fi

if [[ "$DO_RUN" -eq 1 ]]; then
    open "$OUT_ROOT/${APP_NAME}.app"
fi
