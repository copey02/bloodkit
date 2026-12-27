#!/usr/bin/env bash
set -euo pipefail

# Compiles the Metal shaders and records which source and libraries belong together, in shaders/compiled.sha256.
# --check compares the files with that record instead. It compiles nothing: another version of Apple's compiler writes other
# bytes for the same source, and a checkout gives files any date.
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
    NOW="$(hashes)"
    if [[ "$NOW" == "$(cat "$RECORD")" ]]; then exit 0; fi
    # No line is left if only the record is wrong, for example after a merge conflict
    CHANGED="$(grep -vxFf "$RECORD" <<< "$NOW" | sed 's/^[0-9a-f]*//' || true)"
    fail "The Metal source and the compiled libraries in $BK_DIR don't match shaders/compiled.sha256. Different:
${CHANGED:-  shaders/compiled.sha256}"
fi

TMP_DIR="$(mktemp -d /tmp/bloodkit_shaders.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$BK_DIR/mac" "$BK_DIR/ios"
SKIPPED=0

# 1. macOS (arm64 / macOS 14+)
xcrun -sdk macosx metal \
    -std=metal3.1 \
    -mmacosx-version-min=14.0 \
    -O2 -ffast-math \
    -c "$METAL_SRC" \
    -o "$TMP_DIR/shaders_mac.air"
xcrun -sdk macosx metallib "$TMP_DIR/shaders_mac.air" -o "$BK_DIR/mac/shaders.metallib"
echo "Compiled $BK_DIR/mac/shaders.metallib ($(wc -c < "$BK_DIR/mac/shaders.metallib" | tr -d ' ') bytes)"

# 2. iOS Device (arm64 / iOS 17+)
if xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    xcrun -sdk iphoneos metal \
        -std=metal3.1 \
        -mios-version-min=17.0 \
        -O2 -ffast-math \
        -c "$METAL_SRC" \
        -o "$TMP_DIR/shaders_ios.air"
    xcrun -sdk iphoneos metallib "$TMP_DIR/shaders_ios.air" -o "$BK_DIR/ios/shaders_ios.metallib"
    echo "Compiled $BK_DIR/ios/shaders_ios.metallib ($(wc -c < "$BK_DIR/ios/shaders_ios.metallib" | tr -d ' ') bytes)"
else
    echo "Warning: iphoneos SDK not found; skipping shaders_ios.metallib" >&2
    SKIPPED=1
fi

# 3. iOS Simulator (arm64 / iOS 17+ Simulator)
if xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1; then
    xcrun -sdk iphonesimulator metal \
        -std=metal3.1 \
        -mios-simulator-version-min=17.0 \
        -O2 -ffast-math \
        -c "$METAL_SRC" \
        -o "$TMP_DIR/shaders_iossim.air"
    xcrun -sdk iphonesimulator metallib "$TMP_DIR/shaders_iossim.air" -o "$BK_DIR/ios/shaders_iossim.metallib"
    echo "Compiled $BK_DIR/ios/shaders_iossim.metallib ($(wc -c < "$BK_DIR/ios/shaders_iossim.metallib" | tr -d ' ') bytes)"
else
    echo "Warning: iphonesimulator SDK not found; skipping shaders_iossim.metallib" >&2
    SKIPPED=1
fi

# Libraries of an older source must not pass for new ones
if [[ "$SKIPPED" -eq 0 ]]; then
    hashes > "$RECORD"
else
    echo "Warning: $RECORD not updated, because not all libraries were compiled" >&2
fi
