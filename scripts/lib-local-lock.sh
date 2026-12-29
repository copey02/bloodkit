#!/bin/sh
# Sourced by the heavy local tests, so that agents working beside each other queue instead of building all at once.
#
#   . scripts/lib-local-lock.sh
#   bk_heavy_lock "my gate"            # waits for its turn
#   trap 'bk_heavy_unlock' EXIT
#   ./scripts/test-bk-cli.sh & ./scripts/test-now-playing.sh & wait     # these don't queue: this process has the lock
#
# The holder exports BK_HEAVY_LOCK_OWNER, its PID. A script that finds the lock held by that live process runs at once and
# leaves the lock alone. Everyone else waits. The lock of a process that is gone is taken over.
#
# BK_NO_LOCK=1 or CI turns it off. BK_LOCK_TIMEOUT is how many seconds to wait, two hours by default.
# BK_HEAVY_LOCK_DIR is another place for the lock, for tests.

_bk_lock_dir="${BK_HEAVY_LOCK_DIR:-/tmp/bloodkit-heavy.lock}"

_bk_lock_read() { cat "$_bk_lock_dir/$1" 2>/dev/null || true; }

# mkdir can't be trusted as a mutex: uutils coreutils exits 0 when another process wins the race, so
# two waiters both think they made the directory. A noclobber redirection is an atomic O_CREAT|O_EXCL
# in the shell itself.
_bk_lock_create() {  # _bk_lock_create <file> <line>
    ( set -C; printf '%s\n' "$2" > "$1" ) 2>/dev/null
}

# When a process started. With it, another process that got the PID of a dead holder isn't taken for the holder.
_bk_lock_started() {
    # On Linux ps works the time out again at each call, and it can be a second off.
    if [ -r "/proc/$1/stat" ]; then sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d ' ' -f 20
    else LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null || true; fi
}

_bk_lock_alive() {  # _bk_lock_alive <pid>: is it the live process that took the lock?
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    _bk_lock_now="$(_bk_lock_started "$1")"
    # kill can't signal another user's process, but ps sees it.
    if [ -z "$_bk_lock_now" ]; then kill -0 "$1" 2>/dev/null; return; fi
    _bk_lock_then="$(_bk_lock_read started)"
    [ -z "$_bk_lock_then" ] || [ "$_bk_lock_now" = "$_bk_lock_then" ]
}

_bk_lock_stale() {  # _bk_lock_stale <pid it names>
    if [ -n "$1" ]; then ! _bk_lock_alive "$1"; return; fi
    # Without a PID its holder is writing it right now, or was killed before it could.
    [ -n "$(find "$_bk_lock_dir" -prune -mmin +1 2>/dev/null)" ]
}

_bk_lock_remove() {  # take the lock away in one step, so readers never see a half-deleted lock
    _bk_lock_dead="$_bk_lock_dir.dead.$$"
    rm -rf "$_bk_lock_dead" 2>/dev/null || true
    if mv "$_bk_lock_dir" "$_bk_lock_dead" 2>/dev/null; then rm -rf "$_bk_lock_dead" 2>/dev/null || true; fi
}

_bk_lock_recover() {  # _bk_lock_recover <pid it named>
    # One at a time, and it looks again: another waiter may have replaced the stale lock with its own.
    if ! _bk_lock_create "$_bk_lock_dir.recover" "$$"; then
        if [ -n "$(find "$_bk_lock_dir.recover" -prune -mmin +1 2>/dev/null)" ]; then rm -rf "$_bk_lock_dir.recover" 2>/dev/null || true; fi
        return 0
    fi
    if [ -d "$_bk_lock_dir" ] && [ "$(_bk_lock_read pid)" = "$1" ] && _bk_lock_stale "$1"; then
        echo "Removing the heavy-test lock of ${1:-a process} that is gone." >&2
        _bk_lock_remove
    fi
    rm -f "$_bk_lock_dir.recover" 2>/dev/null || true
}

bk_heavy_lock() {  # bk_heavy_lock <name to show to those who wait>
    if [ "${BK_NO_LOCK:-}" = 1 ]; then return 0; fi
    case "${CI:-}" in ''|0|false) ;; *) return 0 ;; esac

    if [ -n "${BK_HEAVY_LOCK_OWNER:-}" ] && [ "$BK_HEAVY_LOCK_OWNER" = "$(_bk_lock_read pid)" ] \
        && _bk_lock_alive "$BK_HEAVY_LOCK_OWNER"; then
        return 0
    fi
    unset BK_HEAVY_LOCK_OWNER

    _bk_lock_since="$(date +%s)" _bk_lock_said=""
    while :; do
        if mkdir "$_bk_lock_dir" 2>/dev/null; then
            # `started` is the claim, made with O_EXCL so only one racer can own the directory. The PID comes last.
            if _bk_lock_create "$_bk_lock_dir/started" "$(_bk_lock_started "$$")"; then
                { echo "${1:-$0}" > "$_bk_lock_dir/name" && echo "$$" > "$_bk_lock_dir/pid"; } 2>/dev/null || true
            fi
            if [ "$(_bk_lock_read pid)" = "$$" ]; then
                BK_HEAVY_LOCK_OWNER="$$"; export BK_HEAVY_LOCK_OWNER
                if [ -n "$_bk_lock_said" ]; then echo "Got the heavy-test lock." >&2; fi
                return 0
            fi
        fi
        _bk_lock_pid="$(_bk_lock_read pid)"
        if [ -d "$_bk_lock_dir" ] && _bk_lock_stale "$_bk_lock_pid"; then _bk_lock_recover "$_bk_lock_pid"; fi

        _bk_lock_waited=$(($(date +%s) - _bk_lock_since))
        if [ "$_bk_lock_waited" -ge "${BK_LOCK_TIMEOUT:-7200}" ]; then
            echo "Gave up on the heavy-test lock $_bk_lock_dir after $_bk_lock_waited s. PID ${_bk_lock_pid:-unknown} has it ($(_bk_lock_read name)). BK_NO_LOCK=1 runs without it." >&2
            return 75
        fi
        # Once a minute, so a log shows that this is a queue and not a hang.
        if [ "$_bk_lock_said" != "$((_bk_lock_waited / 60))" ] && [ -n "$_bk_lock_pid" ]; then
            _bk_lock_said="$((_bk_lock_waited / 60))"
            echo "Queued behind $(_bk_lock_read name) (PID $_bk_lock_pid) for the heavy-test lock, $_bk_lock_waited s so far. BK_NO_LOCK=1 skips the queue." >&2
        fi
        sleep 1
    done
}

# Only the process that took the lock gives it back. In every other one this does nothing.
bk_heavy_unlock() {
    if [ "${BK_HEAVY_LOCK_OWNER:-}" = "$$" ] && [ "$(_bk_lock_read pid)" = "$$" ]; then _bk_lock_remove; fi
    if [ "${BK_HEAVY_LOCK_OWNER:-}" = "$$" ]; then unset BK_HEAVY_LOCK_OWNER; fi
}

# --- Per-UDID simulator lane claims -------------------------------------------------
# A claim is an atomic O_EXCL file (the shell writes it with set -C noclobber) under
# ~/Library/Caches/bloodkit/lanes/<udid>.claim.  It names the lane, the live PID and
# that PID's start time, so a killed process is reclaimed and a reused PID is not
# mistaken for the holder.

_bk_lane_claim_dir() {
    printf '%s\n' "${BK_LANE_CLAIM_DIR:-${HOME:-/tmp}/Library/Caches/bloodkit/lanes}"
}

_bk_lane_claim_read() {  # _bk_lane_claim_read <file> <key>
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1
}

# bk_lane_claim <udid> [pid]
bk_lane_claim() {
    local udid="$1" pid="${2:-$$}" dir claim started current_pid current_started
    dir="$(_bk_lane_claim_dir)"
    mkdir -p "$dir" 2>/dev/null || return 1
    chmod 700 "$dir" 2>/dev/null || true
    claim="$dir/$udid.claim"
    if [ -L "$claim" ]; then return 1; fi
    started="$(_bk_lock_started "$pid")"
    local tries=0
    while [ "$tries" -lt 3 ]; do
        tries=$((tries + 1))
        if ( set -C; printf 'lane=%s\npid=%s\nstarted=%s\n' "${BK_LANE_ID:-}" "$pid" "$started" > "$claim" ) 2>/dev/null; then
            return 0
        fi
        current_pid="$(_bk_lane_claim_read "$claim" pid)"
        current_started="$(_bk_lane_claim_read "$claim" started)"
        if [ "$current_pid" = "$pid" ]; then
            return 0
        fi
        case "$current_pid" in
            ''|*[!0-9]*) ;;
            *)
                if [ -n "$current_started" ] && [ "$current_started" != "$(_bk_lock_started "$current_pid")" ]; then
                    rm -f "$claim" 2>/dev/null || true
                    continue
                fi
                if kill -0 "$current_pid" 2>/dev/null; then return 1; fi
                ;;
        esac
        rm -f "$claim" 2>/dev/null || true
    done
    return 1
}

# bk_lane_release <udid> [pid]
bk_lane_release() {
    local udid="$1" pid="${2:-$$}" claim dir current_pid
    dir="$(_bk_lane_claim_dir)"
    claim="$dir/$udid.claim"
    current_pid="$(_bk_lane_claim_read "$claim" pid)"
    if [ "$current_pid" = "$pid" ]; then rm -f "$claim" 2>/dev/null || true; fi
}

# bk_lane_claimed_by_live_other <udid> <pid>: true when a different live process owns it.
bk_lane_claimed_by_live_other() {
    local udid="$1" mypid="${2:-$$}" dir claim current_pid current_started
    dir="$(_bk_lane_claim_dir)"
    claim="$dir/$udid.claim"
    current_pid="$(_bk_lane_claim_read "$claim" pid)"
    case "$current_pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$current_pid" = "$mypid" ] && return 1
    current_started="$(_bk_lane_claim_read "$claim" started)"
    if [ -n "$current_started" ] && [ "$current_started" != "$(_bk_lock_started "$current_pid")" ]; then return 1; fi
    kill -0 "$current_pid" 2>/dev/null
}
