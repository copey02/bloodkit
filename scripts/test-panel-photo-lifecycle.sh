#!/usr/bin/env bash
# Exercise the real AppKit and UIKit callbacks with doubles. No app, picker UI or simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d /tmp/bk_panel_photo.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       bloodkit/tests/panel_photo.m bloodkit/mac/bloodkit_{metal,audio}.m)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done
xcrun --sdk macosx clang "${flags[@]}" -framework AppKit -o "$dir/mac"
"$dir/mac"
xcrun --sdk macosx clang "${flags[@]}" -target arm64-apple-ios17.0-macabi \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit -o "$dir/catalyst"
"$dir/catalyst"
