#!/bin/bash
# Exercise the real dev and release builds without installing or launching a simulator app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk_cache.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
export BLOOD_CACHE_DIR="$TMP/blood-cache"
"$ROOT/scripts/new-app.sh" CacheTest dev.bloodkit.cachetest "$TMP/my app" >/dev/null
cd "$TMP/my app"

# Only UIKit depends on this header, through an included fragment.
mkdir -p vendor/bloodkit/ios/private
echo '#include "private/rows.inc"' >> vendor/bloodkit/ios/bloodkit_uikit.m
echo '#include "row types.h"' > vendor/bloodkit/ios/private/rows.inc
header="vendor/bloodkit/ios/private/row types.h"
touch "$header"

build() {
    local label="$1" expected="$2" cache="$3" count
    shift 3
    /bin/bash -x scripts/build-ios.sh --app cache_test --name CacheTest --bundle-id dev.bloodkit.cachetest "$@" \
        >"$TMP/log" 2>&1 || { tail -30 "$TMP/log"; exit 1; }
    # The final clang link always runs.
    count="$(grep -c '^+ xcrun .* clang .* -c ' "$TMP/log" || true)"
    if [[ "$count" != "$expected" ]] || { [[ "$expected" == 1 ]] && ! grep -q ' -c .*bloodkit_uikit.m' "$TMP/log"; }; then
        grep ' clang ' "$TMP/log" || true
        echo "FAIL: $label expected $expected host compiles, got $count"
        exit 1
    fi
    [[ -d "build/$cache" ]] || { echo "FAIL: $label did not use its own cache directory build/$cache"; exit 1; }
    echo "PASS: $label (host compiles: $count)"
}

dev_cache=ios-sim/host-cache/sim-iphonesimulator-dev
build "dev cold" 6 "$dev_cache" --sim --dev
dep="build/$dev_cache/bloodkit_uikit.o.d"
grep -Fq 'private/row\ types.h' "$dep"
build "dev unchanged" 0 "$dev_cache" --sim --dev
touch "$header"
build "dev nested header changed, UIKit only" 1 "$dev_cache" --sim --dev
touch vendor/bloodkit/ios/private/rows.inc
build "dev included fragment changed, UIKit only" 1 "$dev_cache" --sim --dev
rm "$dep"
build "dev missing depfile, UIKit only" 1 "$dev_cache" --sim --dev
echo 'invalid' > "$dep"
build "dev malformed depfile, UIKit only" 1 "$dev_cache" --sim --dev

release_cache=ios-sim/host-cache/sim-iphonesimulator
build "release cold, separate cache" 6 "$release_cache" --sim
[[ ! -e "build/ios-sim/CacheTest.app/Assets.car" ]] && ! grep -q 'actool' "$TMP/log" \
    || { echo "FAIL: release ran actool without an accent or icon"; exit 1; }
release_dep="build/$release_cache/bloodkit_uikit.o.d"
grep -Fq 'private/row\ types.h' "$release_dep"
build "release unchanged" 0 "$release_cache" --sim
touch "$header"
build "release nested header changed, UIKit only" 1 "$release_cache" --sim

small_cache=ios-sim/host-cache/sim-iphonesimulator-small
build "release --small cold, separate cache" 6 "$small_cache" --sim --small
build "release --small unchanged" 0 "$small_cache" --sim --small

device_cache=ios-device/host-cache/device-iphoneos
build "device release cold, separate cache" 6 "$device_cache" --device
build "device release unchanged" 0 "$device_cache" --device
