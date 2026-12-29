# Shared setup and macOS native-host build helpers for the repository test scripts.

# test_harness_init PREFIX: sets PATH, ROOT, BLOODKIT_DIR, TMP_DIR and BLOOD_CACHE_DIR, and removes TMP_DIR on exit.
test_harness_init() {
    export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
    ROOT="$(cd "$(dirname "${BASH_SOURCE[1]}")/.." && pwd)"
    : "${BLOODKIT_DIR:=$ROOT/bloodkit}"
    TMP_DIR="$(mktemp -d "/tmp/$1.XXXXXX")"
    trap 'rm -rf "$TMP_DIR"' EXIT
    export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/blood-cache}"
}

# mac_host_compile OUTPUT HARNESS.m [EXTRA_CFLAGS...]: builds the macOS native host with HARNESS linked in.
mac_host_compile() {
    local out="$1" harness="$2"
    shift 2
    xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions \
        -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" "$@" \
        "$harness" \
        "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
        "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
        "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
        "$BLOODKIT_DIR/mac/bloodkit_net.m" \
        -framework Cocoa -framework Carbon -framework Metal -framework QuartzCore -framework CoreText \
        -framework CoreGraphics -framework CoreImage -framework CoreVideo -framework IOSurface \
        -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
        -framework UserNotifications -framework ImageIO \
        -framework CoreMedia -framework MediaPlayer -framework Security -framework LocalAuthentication \
        -o "$out"
}

# mac_host_compile_inline OUTPUT HARNESS.m [EXTRA_CFLAGS...]: for a harness that #includes bloodkit_metal.m itself.
mac_host_compile_inline() {
    local out="$1" harness="$2"
    shift 2
    xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions \
        -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" "$@" \
        "$harness" \
        "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
        "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
        "$BLOODKIT_DIR/mac/bloodkit_net.m" \
        -framework Cocoa -framework Carbon -framework Metal -framework QuartzCore -framework CoreText \
        -framework CoreGraphics -framework CoreImage -framework CoreVideo -framework IOSurface \
        -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
        -framework UserNotifications -framework ImageIO \
        -framework CoreMedia -framework MediaPlayer -framework Security -framework LocalAuthentication \
        -o "$out"
}

# mac_driver_compile OUTPUT.m OUTPUT.dylib [EXTRA_FLAGS_OR_FRAMEWORKS...]: builds a dylib that drives a built Mac app.
mac_driver_compile() {
    local src="$1" out="$2"
    shift 2
    xcrun --sdk macosx clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -Werror \
        -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" "$@" -framework Cocoa -o "$out" "$src"
}

# workspace_init WS REF_OR_EMPTY MEMBER...: copies BloodKit (at REF when given) and the scripts, and writes workspace.blood.
workspace_init() {
    local ws="$1" ref="$2" member member_list='"bloodkit"'
    shift 2
    mkdir -p "$ws"
    if [[ -n "$ref" ]]; then
        git -C "$ROOT" archive "$ref" bloodkit | tar -x -C "$ws"
    else
        cp -R "$ROOT/bloodkit" "$ws/bloodkit"
    fi
    cp -R "$ROOT/scripts" "$ws/scripts"
    for member in "$@"; do member_list+=", \"$member\""; done
    printf 'Workspace {\n    toolchain: "%s"\n    members: [%s]\n}\n' \
        "$("$ROOT/scripts/workspace-toolchain.sh")" "$member_list" > "$ws/workspace.blood"
}

# workspace_example_package WS PACKAGE [EXAMPLE]: writes PACKAGE/package.blood from an example app.
workspace_example_package() {
    local ws="$1" pkg="$2" example="${3:-rows100k}"
    sed "s/$example/$pkg/" "$ROOT/examples/$example/package.blood" > "$ws/$pkg/package.blood"
}
