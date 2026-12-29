#!/bin/bash
# R2-P1 benchmark gate: shared host cache, native bkclient/bkd, pure-VM ui_audit.
# Reports exact numbers and fails if a target is missed.
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-/tmp/bk-r2-p1-cache}"
TMP="$(mktemp -d /tmp/bk-r2p1-speed.XXXXXX)"
trap 'rm -rf "$TMP"; [ -n "${SCRATCH_APP:-}" ] && rm -f "$SCRATCH_APP" 2>/dev/null || true' EXIT
FAIL=0
note() { printf '%s\n' "$*"; }
python() { /usr/bin/python3 -B "$@"; }

# Helper to count real host clang calls in a trace file created by bk_host_cache.py.
host_clang_calls() {
    python - "$1" <<'PY'
import sys
n = 0
try:
    for line in open(sys.argv[1], errors="replace"):
        if line.startswith("real-compile\t"):
            n += 1
        elif line.startswith("exec\t") and (" -c " in line or " -E " in line):
            n += 1
except OSError:
    pass
print(n)
PY
}

# --- 1. Warm 1-line edit, rows100k --dev Mac build --------------------------
note "== 1. warm 1-line edit rows100k Mac --dev =="
MAC_OUT="$TMP/mac-out"
MAC_SRC="$ROOT/examples/rows100k/src/app.blood"
cp "$MAC_SRC" "$TMP/app.blood.orig"
restore_mac() { cp "$TMP/app.blood.orig" "$MAC_SRC" 2>/dev/null || true; }
trap 'restore_mac; rm -rf "$TMP"; pkill -f "bkd.py --sock $TMP/bkd.sock" 2>/dev/null || true' EXIT
# Warm the output app and shared host cache.
"$ROOT/scripts/build-mac.sh" --app examples/rows100k --name Rows100k --bundle-id dev.bloodkit.rows100k --dev --out-dir "$MAC_OUT" > "$TMP/mac.warm.log" 2>&1
MAC_TIMES=()
MAC_CALLS=0
for i in 1 2 3; do
    python - "$MAC_SRC" "$i" <<'PY'
import sys
p, i = sys.argv[1], sys.argv[2]
s = open(p).read()
s = s.replace('r.subtitle("Native Apple scroll, Metal pixels")', 'r.subtitle("Native Apple scroll, Metal pixels ' + i + '")')
s = s.replace('r.subtitle("Native Apple scroll, Metal pixels 1")', 'r.subtitle("Native Apple scroll, Metal pixels ' + i + '")')
s = s.replace('r.subtitle("Native Apple scroll, Metal pixels 2")', 'r.subtitle("Native Apple scroll, Metal pixels ' + i + '")')
s = s.replace('r.subtitle("Native Apple scroll, Metal pixels 3")', 'r.subtitle("Native Apple scroll, Metal pixels ' + i + '")')
open(p, "w").write(s)
PY
    : > "$TMP/mac.trace"
    sec="$(BK_HOST_CACHE_TRACE="$TMP/mac.trace" python - "$ROOT" "$MAC_OUT" <<'PY'
import os, subprocess, sys, time
root, out = sys.argv[1], sys.argv[2]
t = time.perf_counter()
r = subprocess.run([os.path.join(root, "scripts/build-mac.sh"), "--app", "examples/rows100k",
                    "--name", "Rows100k", "--bundle-id", "dev.bloodkit.rows100k",
                    "--dev", "--out-dir", out], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
dt = time.perf_counter() - t
if r.returncode != 0:
    sys.stderr.write(r.stderr)
    sys.exit(r.returncode)
print(f"{dt:.3f}")
PY
)"
    MAC_TIMES+=("$sec")
    c="$(host_clang_calls "$TMP/mac.trace")"
    MAC_CALLS=$((MAC_CALLS + c))
done
restore_mac
MAC_MED="$(python - "${MAC_TIMES[@]}" <<'PY'
import sys
v=sorted(float(x) for x in sys.argv[1:])
print(f"{v[len(v)//2]:.3f}")
PY
)"
note "   builds: ${MAC_TIMES[*]} s; median ${MAC_MED} s; host clang calls ${MAC_CALLS}"
python - "$MAC_MED" "$MAC_CALLS" <<'PY' || FAIL=1
import sys
med, calls = float(sys.argv[1]), int(sys.argv[2])
if med > 1.1 or calls != 0:
    print(f"FAIL: warm Mac target <=1.1 s / 0 host clang calls (got {med:.3f} s / {calls})")
    sys.exit(1)
print("PASS: warm 1-line Mac edit")
PY

# --- 2. Fresh-app iOS simulator build with warm shared cache ----------------
note "== 2. fresh-app iOS simulator build (warm shared host cache) =="
IOS_APP="$TMP/Speed Probe"
"$ROOT/scripts/new-app.sh" "Speed Probe" dev.bloodkit.speedprobe "$IOS_APP" > "$TMP/new.log" 2>&1
# Warm the shared iOS simulator host cache for the stock BloodKit content.
IOS_FLAGS="-arch arm64 -target arm64-apple-ios17.4-simulator -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror -I$ROOT/bloodkit/mac"
"$ROOT/scripts/bk_host_cache.py" prepare --platform ios --kit "$ROOT/bloodkit" --sdk iphonesimulator \
    --target arm64-apple-ios17.4-simulator --flags "$IOS_FLAGS" > /dev/null
: > "$TMP/ios.trace"
IOS_SEC="$(BK_HOST_CACHE_TRACE="$TMP/ios.trace" python - "$IOS_APP" "$TMP/ios-out" <<'PY'
import subprocess, sys, time
app, out = sys.argv[1], sys.argv[2]
t = time.perf_counter()
r = subprocess.run(["./scripts/build-ios.sh", "--app", "speed_probe", "--name", "Speed Probe",
                    "--bundle-id", "dev.bloodkit.speedprobe", "--sim", "--out-dir", out],
                   cwd=app, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
dt = time.perf_counter() - t
if r.returncode != 0:
    sys.stderr.write(r.stderr)
    sys.exit(r.returncode)
print(f"{dt:.3f}")
PY
)"
IOS_CALLS="$(host_clang_calls "$TMP/ios.trace")"
note "   build ${IOS_SEC} s; host clang calls ${IOS_CALLS}"
python - "$IOS_SEC" "$IOS_CALLS" <<'PY' || FAIL=1
import sys
sec, calls = float(sys.argv[1]), int(sys.argv[2])
if sec > 4.8 or calls != 0:
    print(f"FAIL: fresh-app iOS target <=4.8 s / 0 host clang calls (got {sec:.3f} s / {calls})")
    sys.exit(1)
print("PASS: fresh-app iOS build")
PY

# --- 3. Native C bkclient + bkd.py ------------------------------------------
note "== 3. bkclient version vs ./bin/bk version =="
BKCLIENT="$TMP/bkclient"
cc -O2 -Wall -Wextra -Werror "$ROOT/scripts/bkclient.c" -o "$BKCLIENT"
rm -f "$TMP/bkd.sock"
BKCLIENT_RESULT="$(cd "$ROOT" && BKD_SOCK="$TMP/bkd.sock" BK_BKD_SCRIPT="$ROOT/scripts/bkd.py" python - "$BKCLIENT" <<'PY'
import os, statistics, subprocess, sys, time
client = sys.argv[1]
env = dict(os.environ)
# Warm up / auto-spawn bkd.
subprocess.run([client, "version"], check=True, stdout=subprocess.DEVNULL, env=env)
for _ in range(5):
    subprocess.run([client, "version"], check=True, stdout=subprocess.DEVNULL, env=env)
vals = []
for _ in range(50):
    t = time.perf_counter()
    subprocess.run([client, "version"], check=True, stdout=subprocess.DEVNULL, env=env)
    vals.append((time.perf_counter() - t) * 1000.0)
base = []
for _ in range(15):
    t = time.perf_counter()
    subprocess.run(["./bin/bk", "version"], check=True, stdout=subprocess.DEVNULL, env=env)
    base.append((time.perf_counter() - t) * 1000.0)
print(f"{statistics.median(vals):.3f} {statistics.median(base):.3f} {min(vals):.3f}")
PY
)"
read -r CLIENT_MED BASE_MED CLIENT_MIN <<< "$BKCLIENT_RESULT"
note "   bkclient median ${CLIENT_MED} ms (min ${CLIENT_MIN}) vs baseline median ${BASE_MED} ms"
python - "$CLIENT_MED" <<'PY' || FAIL=1
import sys
med = float(sys.argv[1])
if med > 4.0:
    print(f"FAIL: bkclient version target <=4.0 ms (got {med:.3f} ms)")
    sys.exit(1)
print("PASS: bkclient version")
PY
# Daemon exits after idle; kill the benchmark daemon so temp socket goes away.
python - "$TMP/bkd.sock" <<'PY' || true
import os, socket, struct, json, sys
try:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sys.argv[1])
    body = json.dumps({"cwd": os.getcwd(), "argv": ["__quit__"], "env": {}}).encode()
    s.sendall(struct.pack(">I", len(body)) + body)
    s.close()
except OSError:
    pass
PY
sleep 0.05
rm -f "$TMP/bkd.sock"

# --- 4. Pure-VM ui_audit ----------------------------------------------------
note "== 4. pure-VM ui_audit =="
VM_OUT="$TMP/vm_audit.out"
read -r VM_WALL VM_EXEC VM_REFUSED <<< "$(python - "$ROOT" "$VM_OUT" <<'PY'
import re, subprocess, sys, time
root, out = sys.argv[1], sys.argv[2]
t = time.perf_counter()
r = subprocess.run(["blood", "test", "bloodkit", "-k", "ui_audit", "--engine", "vm", "--slowest", "2"],
                   cwd=root, capture_output=True, text=True)
wall = time.perf_counter() - t
open(out, "w").write(r.stdout + r.stderr)
exec_ms = sum(int(m.group(1)) for m in re.finditer(r"^\s*(\d+)\s+ms\s+bloodkit\.ui_audit", r.stdout, re.M))
m = re.search(r"refused=(\d+)", r.stdout + r.stderr)
ref = int(m.group(1)) if m else 999
print(f"{wall:.3f} {exec_ms} {ref}")
PY
)"
note "   vm exec ${VM_EXEC} ms; wall ${VM_WALL} s; refusals ${VM_REFUSED}"
python - "$VM_EXEC" "$VM_WALL" "$VM_REFUSED" "$VM_OUT" <<'PY' || { cat "$VM_OUT"; FAIL=1; }
import sys
ex, wall, ref = int(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3])
text = open(sys.argv[4]).read()
if ref != 0 or "failed=0" not in text or "passed=2" not in text or ex > 200 or wall > 1.0:
    print(f"FAIL: pure-VM ui_audit target <=200 ms exec / <=1.0 s wall / 0 refusals (got {ex} ms / {wall:.3f} s / {ref} refusals)")
    sys.exit(1)
print("PASS: pure-VM ui_audit")
PY

if [[ "$FAIL" -ne 0 ]]; then echo "R2-P1 SPEED: FAIL"; exit 1; fi
echo "R2-P1 SPEED: PASS"
