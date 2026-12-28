#!/usr/bin/env bash
set -euo pipefail

# Compiles the Metal shaders and records which source and libraries belong together, in shaders/compiled.sha256.
# --check compares the files with that record instead. It compiles nothing: another version of Apple's compiler writes other
# bytes for the same source, and a checkout gives files any date.
#
# So the libraries in the BloodKit repository all come from one compiler, the one CI has: shaders/metal-version.txt. With
# another one this stops there before it writes anything, and only warns in an app. BK_UPDATE_METAL_VERSION=1 takes the
# compiler of this Mac and records it.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK=0
if [[ "${1:-}" == --check ]]; then CHECK=1; shift; fi
if [[ $# -eq 2 && "$1" == --bloodkit-dir ]]; then
    BK_DIR="$2"
elif [[ $# -eq 0 ]]; then
    BK_DIR=""
    for d in bloodkit vendor/bloodkit vendor/bloodkit/bloodkit; do
        if [[ -f "$ROOT/$d/shaders/liquid_glass.metal" ]]; then BK_DIR="$ROOT/$d"; break; fi
    done
else
    echo "Usage: $0 [--check] [--bloodkit-dir DIR]" >&2
    exit 2
fi
if [[ -z "$BK_DIR" || ! -f "$BK_DIR/shaders/liquid_glass.metal" ]]; then
    echo "Error: liquid_glass.metal not found under ${BK_DIR:-$ROOT}" >&2
    exit 1
fi
METAL_SRC="$BK_DIR/shaders/liquid_glass.metal"
RECORD="$BK_DIR/shaders/compiled.sha256"
METAL_VERSION="$BK_DIR/shaders/metal-version.txt"
# An app may keep an older BloodKit, from before metal-version.txt.
IN_REPO=0
if [[ -f "$ROOT/scripts/new-app.sh" && "$BK_DIR" -ef "$ROOT/bloodkit" ]]; then IN_REPO=1; fi
FILES=(shaders/liquid_glass.metal mac/shaders.metallib ios/shaders_ios.metallib ios/shaders_iossim.metallib)

# CDPATH could send cd elsewhere, and make it print the folder
hashes() { (CDPATH="" cd "$BK_DIR" && shasum -a 256 "${FILES[@]}"); }

if [[ "$CHECK" -eq 1 ]]; then
    fail() {
        echo "$1"
        echo "Run './bin/bk shaders' to compile them again. Commit the three .metallib files and compiled.sha256 together."
        exit 1
    }
    for f in "${FILES[@]}" shaders/compiled.sha256; do
        if [[ ! -s "$BK_DIR/$f" ]]; then fail "$BK_DIR/$f is missing or empty."; fi
    done
    if [[ "$IN_REPO" -eq 1 && ! "$(cat "$METAL_VERSION" 2>/dev/null)" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
        echo "$METAL_VERSION must hold the version of the Metal compiler that made the libraries, such as 32023.922.4."
        echo "Take it back from git. After an upgrade of Xcode, run 'BK_UPDATE_METAL_VERSION=1 ./bin/bk shaders'."
        exit 1
    fi
    NOW="$(hashes)"
    if [[ "$NOW" == "$(cat "$RECORD")" ]]; then exit 0; fi
    # No line is left if only the record is wrong, for example after a merge conflict
    CHANGED="$(grep -vxFf "$RECORD" <<< "$NOW" | sed 's/^[0-9a-f]*//' || true)"
    fail "The Metal source and the compiled libraries in $BK_DIR don't match shaders/compiled.sha256. Different:
${CHANGED:-  shaders/compiled.sha256}"
fi

# Without a Metal compiler the compile below says what is missing.
WANT="$(cat "$METAL_VERSION" 2>/dev/null || true)"
HAVE="$(xcrun metal --version 2>/dev/null | sed -n 's/.*metalfe-\([0-9.]*\).*/\1/p' || true)"
if [[ -n "$HAVE" && "$HAVE" != "$WANT" && "${BK_UPDATE_METAL_VERSION:-}" != 1 ]]; then
    if [[ "$IN_REPO" -eq 1 ]]; then
        cat >&2 <<END
Error: this Mac has Metal compiler $HAVE, but CI and the committed shaders use ${WANT:-an unknown one}.
Another compiler writes other bytes for the same source, and CI would refuse them. Nothing was compiled.
  Select the Xcode that CI uses (DEVELOPER_DIR in .github/workflows/ci.yml) and run this again. If it has no Metal
  compiler: xcodebuild -downloadComponent MetalToolchain
  To move BloodKit and CI to this Mac's Xcode on purpose: BK_UPDATE_METAL_VERSION=1 ./bin/bk shaders
END
        exit 1
    elif [[ -n "$WANT" ]]; then
        echo "Warning: BloodKit's shaders were compiled by Metal $WANT, and this Mac has $HAVE. The libraries will differ." >&2
    fi
fi

# Keep staged files on the destination filesystem so each rename is atomic.
TMP_DIR="$(mktemp -d "$BK_DIR/.shaders.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/mac" "$TMP_DIR/ios"

PIDS=()
OUTPUTS=()
FAILED=0

compile() {
    local sdk="$1" min="$2" output="$3"
    if [[ "$sdk" != macosx ]] && ! xcrun --sdk "$sdk" --show-sdk-path >/dev/null 2>&1; then
        if [[ -n "${CI:-}" ]]; then
            echo "Error: $sdk SDK not found" >&2
            FAILED=1
        else
            echo "Warning: $sdk SDK not found; skipping ${output##*/}" >&2
        fi
        return
    fi
    (
        xcrun -sdk "$sdk" metal -std=metal3.1 "$min" -O2 -ffast-math -c "$METAL_SRC" -o "$TMP_DIR/$sdk.air"
        xcrun -sdk "$sdk" metallib "$TMP_DIR/$sdk.air" -o "$TMP_DIR/$output"
        test -s "$TMP_DIR/$output"
    ) &
    PIDS+=("$!")
    OUTPUTS+=("$output")
}

compile macosx          -mmacosx-version-min=14.0        "${FILES[1]}"
compile iphoneos        -mios-version-min=17.4           "${FILES[2]}"
compile iphonesimulator -mios-simulator-version-min=17.4 "${FILES[3]}"

# Reap every worker before publishing anything or cleaning up the staging directory.
for ((i=0; i<${#PIDS[@]}; i++)); do
    wait "${PIDS[i]}" || FAILED=1
done
if [[ "$FAILED" -ne 0 ]]; then exit 1; fi

mkdir -p "$BK_DIR/mac" "$BK_DIR/ios"
for output in "${OUTPUTS[@]}"; do
    mv -f "$TMP_DIR/$output" "$BK_DIR/$output"
    echo "Compiled $BK_DIR/$output ($(wc -c < "$BK_DIR/$output" | tr -d ' ') bytes)"
done

# Libraries of an older source must not pass for new ones.
if [[ "${#OUTPUTS[@]}" -eq 3 ]]; then
    hashes > "$TMP_DIR/compiled.sha256"
    mv -f "$TMP_DIR/compiled.sha256" "$RECORD"
    if [[ "${BK_UPDATE_METAL_VERSION:-}" == 1 && -n "$HAVE" ]]; then echo "$HAVE" > "$METAL_VERSION"; fi
else
    echo "Warning: $RECORD not updated, because not all libraries were compiled" >&2
fi
