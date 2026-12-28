#!/usr/bin/env bash
# The iPhone's full player, on this Mac (Mac Catalyst): several presses at once, a menu that becomes a button, a picture that
# changes while the GPU may not be used, a notice too long for its place, Close and Escape while the app closes it, a pull at the bar, and a form in its place.
#   ./scripts/test-now-playing.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib-local-lock.sh"
bk_heavy_lock test-now-playing.sh
WS="$(mktemp -d /tmp/bk_now.XXXXXX)"; WS="$(cd "$WS" && pwd -P)"
trap 'rm -rf "$WS" "$WS.cache"; bk_heavy_unlock' EXIT
export BLOOD_CACHE_DIR="$WS.cache" # Blood rejects a cache inside the workspace
mkdir -p "$WS/nowplaying/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "nowplaying"]\n}\n' "$("$ROOT/scripts/workspace-toolchain.sh")" > "$WS/workspace.blood"
cp "$ROOT/scripts/now-playing/package.blood" "$WS/nowplaying/"
cp "$ROOT/scripts/now-playing/app.blood" "$WS/nowplaying/src/"
source "$ROOT/scripts/lib-catalyst.sh"
build_catalyst "$WS" nowplaying NowTest dev.bloodkit.test.nowplaying "$ROOT/scripts/now-playing/ios_harness.m"
run_catalyst "$WS/NowTest.app" "$WS/log.txt" NOW_ 90 --pics "$WS/pics"
