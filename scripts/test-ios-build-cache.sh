#!/bin/bash
# Exercise the real dev build without installing or launching a simulator app.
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
    local label="$1" expected="$2" count
    /bin/bash -x scripts/build-ios.sh --app cache_test --name CacheTest --bundle-id dev.bloodkit.cachetest \
        --sim --dev >"$TMP/log" 2>&1 || { tail -30 "$TMP/log"; exit 1; }
    # The final clang link always runs.
    count="$(grep -c '^+ xcrun .* clang .* -c ' "$TMP/log" || true)"
    if [[ "$count" != "$expected" ]] || { [[ "$expected" == 1 ]] && ! grep -q ' -c .*bloodkit_uikit.m' "$TMP/log"; }; then
        grep ' clang ' "$TMP/log" || true
        echo "FAIL: $label expected $expected host compiles, got $count"
        exit 1
    fi
    echo "PASS: $label (host compiles: $count)"
}

build "cold" 5
dep=build/ios-sim/bloodkit_uikit.o.d
grep -Fq 'private/row\ types.h' "$dep"
build "unchanged" 0
touch "$header"
build "nested header changed, UIKit only" 1
touch vendor/bloodkit/ios/private/rows.inc
build "included fragment changed, UIKit only" 1
rm "$dep"
build "missing depfile, UIKit only" 1
echo 'invalid' > "$dep"
build "malformed depfile, UIKit only" 1
