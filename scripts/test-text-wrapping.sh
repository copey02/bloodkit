#!/usr/bin/env bash
# Check that wrapped text breaks into lines exactly where TextKit breaks it, at new and repeated widths, and that a memory
# warning drops the cached layouts. Needs a Mac with a GPU, opens no window.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk_text_wrapping.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

flags=(-std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror -Wl,-dead_strip)
for fw in AppKit Metal CoreText QuartzCore CoreGraphics CoreImage CoreMedia CoreVideo ImageIO IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers Security UserNotifications LocalAuthentication; do
    flags+=(-framework "$fw")
done
xcrun --sdk macosx clang "${flags[@]}" bloodkit/tests/text_wrapping.m -o "$tmp/text-wrapping"
"$tmp/text-wrapping"
