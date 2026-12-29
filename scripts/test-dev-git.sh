#!/bin/bash
# Tests `bk dev` in an app that takes BloodKit from Git: from an empty cache, a save, and a package.lock that moves to
# another revision while the loop runs. Starts the app in the background on this Mac. Takes under a minute.
#
# Usage: ./scripts/test-dev-git.sh
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(cd "$(mktemp -d /tmp/bk_dev_git.XXXXXX)" && pwd -P)"
APP="$TMP/app" SDK="$TMP/sdk" LOG="$TMP/loop.log" LOOP=""
trap 'if [[ -n "$LOOP" ]]; then kill "$LOOP" 2>/dev/null || true; wait "$LOOP" 2>/dev/null || true; fi; rm -rf "$TMP"' EXIT
export BLOOD_CACHE_DIR="$TMP/blood-cache" GIT_ALLOW_PROTOCOL=file PATH="$HOME/.blood/bin:$PATH"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

fail() { echo "FAIL: $1" >&2; tail -40 "$LOG" >&2 2>/dev/null || true; exit 1; }
wait_for() {  # wait_for <what> <text> <times>
    local i
    for ((i = 0; i < 1200; i++)); do
        if [[ "$(grep -c -- "$2" "$LOG" || true)" -ge "$3" ]]; then return 0; fi
        kill -0 "$LOOP" 2>/dev/null || fail "the loop ended while waiting for $1"
        sleep 0.1
    done
    fail "waited in vain for $1"
}
save() {
    git -C "$SDK" -c core.excludesFile=/dev/null add .
    git -C "$SDK" -c user.name=copey02 -c user.email=copey02@users.noreply.github.com -c commit.gpgsign=false commit -q -m "$1"
    git -C "$SDK" rev-parse HEAD
}
kit() { (cd "$APP" && blood pkg info bloodkit --json) | /usr/bin/python3 -c 'import json, sys; print(json.load(sys.stdin)["cache_path"])'; }
sums() { (cd "$1" && find . -type f -exec cksum {} + | sort); }

"$ROOT/scripts/new-app.sh" DevGit com.example.devgit "$APP" > /dev/null
mkdir -p "$SDK"
mv "$APP/vendor/bloodkit" "$SDK/bloodkit"
cp -R "$ROOT/bin" "$ROOT/scripts" "$ROOT/.gitignore" "$SDK/"
git -C "$SDK" init -q
FIRST="$(save BloodKit)"
rm -r "$APP/scripts" "$APP/bin" "$APP/vendor"
sed -i '' 's|, "vendor/bloodkit"||' "$APP/workspace.blood"
sed -i '' "s|name: \"bloodkit\",|name: \"bloodkit\", source: .Git { url: \"file://$SDK\", rev: \"$FIRST\", path: \"bloodkit\" },|" "$APP/dev_git/package.blood"
(cd "$APP" && blood pkg lock) > /dev/null 2>&1
rm -rf "$BLOOD_CACHE_DIR"

: > "$LOG"
cd "$APP/dev_git/src"
CFFIXED_USER_HOME="$TMP/home" /bin/bash "$SDK/bin/bk" dev mac > "$LOG" 2>&1 &
LOOP=$!
wait_for "the first start" "ready in" 1
if grep -q "warning" "$LOG"; then fail "a warning for the right clone"; fi
CACHED="$(kit)"
sums "$CACHED" > "$TMP/kit.before"
echo "PASS: bk dev fetches BloodKit from Git and starts the app"

echo '// saved' >> "$APP/dev_git/src/state.blood"
wait_for "a start after a save" "ready in" 2
sums "$CACHED" | diff "$TMP/kit.before" - || fail "the loop changed blood's cache"
[[ -z "$(git -C "$SDK" status --porcelain)" ]] || fail "the loop left something in the clone"
echo "PASS: a save starts it again, and blood's cache and the clone stay as they are"

echo 'pub fn only_in_the_second() -> u64 { 7u64 }' >> "$SDK/bloodkit/src/app.blood"
SECOND="$(save "A second revision")"
printf 'namespace dev_git\n\npub fn seven() -> u64 { bloodkit.only_in_the_second() }\n' > "$APP/dev_git/src/seven.blood"
wait_for "the build that lacks the second revision" "BUILD FAILED" 1
grep -q only_in_the_second "$LOG" || fail "the build failed for another reason"
sed -i '' "s|$FIRST|$SECOND|" "$APP/dev_git/package.blood"
(cd "$APP" && blood pkg lock) > /dev/null 2>&1
wait_for "a start with the second revision" "ready in" 3
echo "PASS: a package.lock that names another revision is taken while the loop runs"

kill -TERM "$LOOP"; wait "$LOOP" 2>/dev/null || true; LOOP=""
sleep 0.5
if pgrep -f "^$APP/build/.dev" > /dev/null; then fail "the app outlived the loop"; fi
echo "BK_DEV_GIT_PASS"
