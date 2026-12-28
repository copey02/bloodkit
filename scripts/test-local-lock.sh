#!/bin/bash
# Tests scripts/lib-local-lock.sh with a lock of its own. Takes a few seconds.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(mktemp -d /tmp/bk_lock_test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
unset CI BK_NO_LOCK BK_HEAVY_LOCK_OWNER
export BK_HEAVY_LOCK_DIR="$TMP/lock" BK_LOCK_TIMEOUT=20 LIB="$ROOT/scripts/lib-local-lock.sh" TMP

ok() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; cat "$TMP"/*.log 2>/dev/null || true; exit 1; }
until_file() { local i; for ((i = 0; i < 100; i++)); do [[ ! -e "$1" ]] || return 0; sleep 0.1; done; fail "no $1"; }

cat > "$TMP/child.sh" <<'END'
#!/bin/bash
# child.sh <name> [file to wait for]: like a test script, it locks, says that it runs, works and unlocks.
set -euo pipefail
. "$LIB"
bk_heavy_lock "$1"
trap 'bk_heavy_unlock' EXIT
touch "$TMP/$1.running"
if [[ -n "${2:-}" ]]; then while [[ ! -e "$TMP/$2" ]]; do sleep 0.05; done; fi
END
chmod +x "$TMP/child.sh"

"$TMP/child.sh" single
[[ ! -e "$TMP/lock" ]] || fail "one script leaves no lock"
ok "one script takes the lock and gives it back"

# Each child waits for the other, so they only end if both run at once.
cat > "$TMP/gate.sh" <<'END'
#!/bin/bash
set -euo pipefail
. "$LIB"
bk_heavy_lock gate
trap 'bk_heavy_unlock' EXIT
"$TMP/child.sh" one two.running & a=$!
bash -c '"$TMP/child.sh" two one.running' & b=$!
wait "$a"; wait "$b"
[[ "$(cat "$TMP/lock/pid")" == "$$" ]]
touch "$TMP/gate.children"
while [[ ! -e "$TMP/gate.end" ]]; do sleep 0.05; done
END
bash "$TMP/gate.sh" > "$TMP/gate.log" 2>&1 & gate=$!
until_file "$TMP/gate.children"
ok "children of the holder run side by side and leave its lock alone"

"$TMP/child.sh" stranger > "$TMP/stranger.log" 2>&1 & stranger=$!
BK_HEAVY_LOCK_OWNER=$$ "$TMP/child.sh" liar > "$TMP/liar.log" 2>&1 & liar=$!
rc=0; BK_LOCK_TIMEOUT=1 "$TMP/child.sh" hasty > "$TMP/hasty.log" 2>&1 || rc=$?
[[ "$rc" -eq 75 && "$(cat "$TMP/hasty.log")" == *"Gave up"*"(gate)"* ]] || fail "timeout: exit code $rc"
ok "a script that waits too long says who has the lock"
[[ ! -e "$TMP/stranger.running" && ! -e "$TMP/liar.running" ]] || fail "others wait"
grep -q "Queued behind gate (PID $gate)" "$TMP/stranger.log" || fail "queue message"
ok "others wait and say so, also with the PID of a live process that has no lock"
BK_NO_LOCK=1 "$TMP/child.sh" free
CI=true "$TMP/child.sh" ci
[[ "$(cat "$TMP/lock/pid")" == "$gate" ]] || fail "BK_NO_LOCK and CI leave the lock alone"
ok "BK_NO_LOCK=1 and CI don't wait"
touch "$TMP/gate.end"
wait "$gate" || fail "gate"
wait "$stranger" || fail "stranger"
wait "$liar" || fail "liar"
ok "they go on when the holder ends"

# A holder killed with -9 can't clean up. Its child's owner is dead then, so that one queues like anyone.
"$TMP/child.sh" killed never & killed=$!
until_file "$TMP/killed.running"
kill -9 "$killed"; wait "$killed" 2>/dev/null || true
[[ -d "$TMP/lock" ]] || fail "kill -9 leaves the lock"
cat > "$TMP/count.sh" <<'END'
#!/bin/bash
set -euo pipefail
. "$LIB"
bk_heavy_lock count
trap 'rmdir "$TMP/inside"; bk_heavy_unlock' EXIT
mkdir "$TMP/inside"   # fails if two are in here at once
sleep 0.1
END
chmod +x "$TMP/count.sh"
pids=()
for i in 1 2 3 4 5; do BK_HEAVY_LOCK_OWNER="$killed" "$TMP/count.sh" > "$TMP/count$i.log" 2>&1 & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || fail "waiters after kill -9"; done
[[ "$(cat "$TMP"/count*.log | grep -c 'that is gone')" -eq 1 ]] || fail "the stale lock is removed once"
ok "the lock of a dead holder is taken over, by one waiter at a time"

# The PID of a dead holder can belong to another process by now.
mkdir "$TMP/lock"; echo "Thu Jan  1 00:00:00 1970" > "$TMP/lock/started"; echo $$ > "$TMP/lock/pid"
"$TMP/child.sh" reused 2> /dev/null
ok "a PID in use again is no holder"
mkdir "$TMP/lock"; touch -t 202001010000 "$TMP/lock"
"$TMP/child.sh" empty 2> /dev/null
ok "a lock whose holder died before it wrote its PID is taken over"
[[ ! -e "$TMP/lock" && ! -e "$TMP/lock.recover" ]] || fail "nothing is left"
echo "PASS local lock"
