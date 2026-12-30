#!/bin/bash
# Behind `bk audit`: draws an app's pages without a window on screen, in iPhone, Duo, iPad and Mac sizes, light and dark, at
# the default and the largest text size, and prints the layout and accessibility faults it finds. Exit code 1 if there are any.
#
# Runs non-database apps in the VM by default (no native host link, ~0.7 s); pass --native
# (or BK_AUDIT_ENGINE=native) to force the CoreText/AppKit host build, which is also
# used automatically when the VM run fails/refuses so findings and exit code match it.
#
# --craft looks at taste instead of layout, and --beauty at both, with a score for taste. The last finished report for each set of options is
# kept in <out-dir>/audit/kept and printed again while nothing it depends on has changed; --no-cache or BK_AUDIT_CACHE=0
# draws the pages anyway.
#
#   ./scripts/audit.sh --app examples/log [--json] [--notes] [--native] [--craft|--beauty] [--no-cache]
set -euo pipefail

ROOT="${BK_AUDIT_ROOT:-$(cd "$(dirname "$0")/.." && pwd -P)}"
misuse() { echo "bk audit: $1" >&2; echo "Run 'bk audit --help' to see how to use it." >&2; exit 2; }

APP="" JSON=0 NOTES=0 OUT_ROOT="$ROOT/build"
ENGINE="${BK_AUDIT_ENGINE:-auto}"
PSEUDO=false RTL=false HC=false DWC=false AX5=false CRAFT=false BEAUTY=false
CACHE="${BK_AUDIT_CACHE:-1}" HERE="$(cd "$(dirname "$0")" && pwd -P)"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --json) JSON=1; shift ;;
        --notes) NOTES=1; shift ;;
        --native) ENGINE=native; shift ;;
        --pseudo-double) PSEUDO=true; shift ;;
        --rtl) RTL=true; shift ;;
        --hc) HC=true; shift ;;
        --dwc) DWC=true; shift ;;
        --ax5) AX5=true; shift ;;
        --stress) PSEUDO=true RTL=true HC=true DWC=true AX5=true; shift ;;
        --craft) CRAFT=true; shift ;;
        --beauty) CRAFT=true BEAUTY=true; shift ;;
        --no-cache) CACHE=0; shift ;;
        --vm) ENGINE=vm; shift ;;
        --engine)
            if [[ -z "${2:-}" || ( "$2" != auto && "$2" != vm && "$2" != native ) ]]; then misuse "--engine takes auto, vm or native."; fi
            ENGINE="$2"; shift 2 ;;
        --app|--out-dir)
            if [[ -z "${2:-}" || "$2" == --* ]]; then misuse "$1 requires a value."; fi
            if [[ "$1" == --app ]]; then APP="$2"; else OUT_ROOT="$2"; fi
            shift 2 ;;
        *) misuse "it doesn't know '$1'." ;;
    esac
done
[[ -n "$APP" ]] || misuse "name the app's folder with --app."
DIR="$(cd "$APP" 2>/dev/null && pwd -P)" || misuse "there is no folder $APP."
APP="$DIR"
[[ -f "$APP/package.blood" ]] || misuse "$APP has no package.blood."
PKG="$(sed -n 's/^[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' "$APP/package.blood" | head -n 1)"
[[ -n "$PKG" ]] || { echo "bk audit: could not read the package name in $APP/package.blood" >&2; exit 2; }

# The same generated file as the app's entry point: the app's package names the symbols it exports
GEN="$APP/src/bk_entry_gen.blood"
VM_TESTS="$APP/src/bk_audit_vm_generated_tests.blood"
mkdir -p "$OUT_ROOT/audit"
OUT_ROOT="$(cd "$OUT_ROOT" && pwd -P)"
BIN="$OUT_ROOT/audit/$PKG"
LOG="$OUT_ROOT/audit/$PKG.log"
VM_LOG="$OUT_ROOT/audit/$PKG.vm.log"
cleanup() {
    rm -f "$GEN" "$VM_TESTS"
}
trap cleanup EXIT

# The VM draws the layout in a few tests, each with a share of the sizes, as it stops one that goes on for too long
LAYOUT=4 NATIVE_FN=ui_audit_app STRESS=""
OPTIONS="bloodkit.UiAuditOptions { pseudo_double: $PSEUDO, rtl: $RTL, hc: $HC, dwc: $DWC, ax5: $AX5 }"
if [[ "$CRAFT" == true ]]; then
    if [[ "$BEAUTY" == true ]]; then NATIVE_FN=ui_audit_beauty_app; else LAYOUT=0 NATIVE_FN=ui_audit_craft_app; fi
    OPTIONS="bloodkit.UiAuditOptions {}"
elif [[ "$PSEUDO$RTL$HC$DWC$AX5" == *true* ]]; then
    if ! grep -qs 'fn ui_audit_app_vm_ex' "$ROOT/vendor/bloodkit/src/ui_audit.blood" && ! grep -qs 'fn ui_audit_app_vm_ex' "$ROOT/bloodkit/src/ui_audit.blood"; then
        misuse "this BloodKit version lacks ui_audit_app_vm_ex. Upgrade BloodKit to enable stress flags."
    fi
    LAYOUT=8 NATIVE_FN=ui_audit_app_vm_ex STRESS=", $OPTIONS"
fi

vm_test() {  # vm_test <number> <function> [arguments after `on`]: a test that hands its report over by failing
    cat >> "$VM_TESTS" <<EOF

@tag("vm")
test "bk_audit_vm_report $1" {
    let report = bloodkit.$2<Data, Win, Msg>(
        init_data,
        init_win,
        { d, w, a => draw(mut d, mut w, mut a) },
        { d, w, move m, fx => on(mut d, mut w, move m, mut fx) }${3:-}
    )
    report.seen_in.clear()
    let payload = std.json.encode(report)
    std.test.fail_msg("@@BK_AUDIT_JSON@@\${payload}")
}
EOF
}

audit_vm() {
    local i count=0
    echo "namespace ${PKG//-/_}" > "$VM_TESTS"
    if [[ "$CRAFT" == true ]]; then vm_test 0 ui_audit_craft_app; count=1; fi
    for ((i = 0; i < LAYOUT; i++)); do
        vm_test "$count" ui_audit_app_vm_share ", $OPTIONS, ${i}u64, ${LAYOUT}u64"
        count=$((count + 1))
    done
    local target="$APP"
    case "$target" in "$ROOT"/*) target="${target#"$ROOT"/}" ;; esac
    (cd "$ROOT" && blood test "$target" -k "bk_audit_vm_report" --engine vm --tag vm --json) > "$VM_LOG" 2>&1 || true
    rm -f "$VM_TESTS"
    # Puts the reports together, as one audit would have written them
    /usr/bin/python3 -B - "$VM_LOG" "$BIN.json" "$count" <<'PY'
import json, sys
try:
    obj = json.load(open(sys.argv[1]))
    count = int(sys.argv[3])
    if obj["executed"] != count or obj.get("refused", 0) or len(obj["choices"]) != count:
        sys.exit(1)
    reports = {}
    for choice in obj["choices"]:
        payload = choice["observation"]["detail"].split("@@BK_AUDIT_JSON@@", 1)[1]
        if len(payload.encode()) > 14000:
            sys.exit(1)
        reports[int(choice["name"].rsplit(" ", 1)[1])] = json.loads(payload)
    whole, seen = reports[0], {}
    for i in range(count):
        for key in ("frames", "controls", "texts") if i else ():
            whole[key] += reports[i][key]
        for f in reports[i]["findings"]:
            first = seen.setdefault(tuple(f[k] for k in ("rule", "severity", "page", "id", "axis", "source")), f)
            if first is not f:
                first["profiles"] += f["profiles"]
    whole["findings"] = list(seen.values())
    with open(sys.argv[2], "w") as f:
        json.dump(whole, f)
except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError):
    sys.exit(1)
PY
}

audit_native() {
"$ROOT/scripts/gen-entry.sh" "$APP" "$PKG" "Audit" "dev.bloodkit.audit"
# Only `main` may provide the host, so the audit takes its place. The exports stay as they are.
/usr/bin/perl -0pi -e 's/pub fn main\(\).*?\n\}\n//s or die "no main\n"' "$GEN"
cat >> "$GEN" <<BLOOD

pub fn main() needs { std.sys.Stdio } {
    provide { bloodkit.BkHost, bloodkit.BkDbHost, std.sys.SystemEnv } {
        let report = bloodkit.$NATIVE_FN<Data, Win, Msg>(
            init_data,
            init_win,
            { d, w, a => draw(mut d, mut w, mut a) },
            { d, w, move m, fx => on(mut d, mut w, move m, mut fx) }$STRESS
        )
        try { std.sys.Stdio.write_out(std.json.encode(report))? } catch { std.sys.IoError { .. } => std.sys.Stdio.eprintln("cannot write the report") }
    }
}
BLOOD
if ! (cd "$ROOT" && blood build "${PKG//-/_}.main" --release --opt 0 -o "$BIN") > "$LOG" 2>&1; then
    cat "$LOG" >&2
    echo "bk audit: the build failed." >&2
    exit 2
fi
rm -f "$GEN"
"$BIN" > "$BIN.json" || { echo "bk audit: $PKG stopped while its pages were drawn." >&2; exit 2; }

}
# What a report depends on: the app, the packages of the workspace it uses, these scripts, the compiler, the system and
# its fonts, the options, and the day (an app may show today's date). Prints one line, or nothing when it can't tell.
source_digest() {
    /usr/bin/python3 -B - "$ROOT" "$APP" "$HERE" "$(command -v blood || true)" "$OPTIONS_KEY" 2>/dev/null <<'PYEOF' || true
import hashlib, os, platform, re, sys, time
from pathlib import Path
root, app, scripts = (Path(a) for a in sys.argv[1:4])
blood, options = os.path.realpath(sys.argv[4]), sys.argv[5]
made = {"bk_entry_gen.blood", "bk_audit_vm_generated_tests.blood"}
members = {}
for folder in re.findall(r'"([^"]+)"', (root / "workspace.blood").read_text().partition("members")[2]):
    package = root / folder / "package.blood"
    if package.is_file():
        members[re.search(r'\bname:\s*"([^"]+)"', package.read_text()).group(1)] = root / folder
seen, queue = [], [app]
while queue:
    folder = queue.pop()
    if folder not in seen:
        seen.append(folder)
        names = re.findall(r'Dep\s*\{\s*name:\s*"([^"]+)"', (folder / "package.blood").read_text())
        queue += [members[n] for n in names if n in members]
total = hashlib.sha256()
def add(name, data):
    total.update(("%s %d\n" % (name, len(data))).encode() + data)
tool = os.stat(blood)
add("how", repr((options, platform.mac_ver()[0], blood, tool.st_size, tool.st_mtime_ns, time.strftime("%Y-%m-%d %Z"),
                 os.environ.get("LANG"), os.environ.get("LC_ALL"))).encode())
for file in (root / "workspace.blood", root / "blood.lock", scripts / "audit.sh", scripts / "gen-entry.sh", scripts / "app-metadata.sh"):
    if file.is_file():
        add(file.name, file.read_bytes())
for folder in seen:
    for at, folders, files in os.walk(folder):
        folders[:] = sorted(d for d in folders if not d.startswith(".") and d != "build")
        for file in sorted(files):
            if file not in made and not file.startswith("."):
                path = os.path.join(at, file)
                with open(path, "rb") as f:
                    add(path, f.read())
print(total.hexdigest())
PYEOF
}

# Skip the VM for SQLite apps. Indirect host requirements still fall back on a failed VM run.
if [[ "$ENGINE" == auto ]] && grep -Erq --include='*.blood' --exclude=bk_entry_gen.blood \
        '(^|[^[:alnum:]_])(BkDbHost|bloodkit\.(Db|BkDbHost))([^[:alnum:]_]|$)' "$APP/src"; then
    ENGINE=native
fi
OPTIONS_KEY="$ENGINE $NATIVE_FN $OPTIONS" KEPT="" DIGEST="" SAME=""
if [[ "$CACHE" != 0 ]]; then DIGEST="$(source_digest)"; fi
if [[ -n "$DIGEST" ]]; then
    KEPT="$OUT_ROOT/audit/kept/$PKG-$(printf '%s' "$OPTIONS_KEY" | shasum | cut -c1-12).json"
    # The first line is the digest and the engine, the rest the report
    if [[ -f "$KEPT" ]] && read -r was SAME < "$KEPT" && [[ "$was" == "$DIGEST" ]]; then
        tail -n +2 "$KEPT" > "$BIN.json"
    else
        SAME=""
    fi
fi
if [[ -n "$SAME" ]]; then
    ENGINE="$SAME"
elif [[ "$ENGINE" != native ]] && audit_vm; then
    ENGINE=vm
else
    ENGINE=native
    audit_native
fi
# Not when a file was saved in the meantime
if [[ -n "$KEPT" && -z "$SAME" && "$(source_digest)" == "$DIGEST" ]]; then
    mkdir -p "$OUT_ROOT/audit/kept"
    { echo "$DIGEST $ENGINE"; cat "$BIN.json"; } > "$KEPT.$$" && mv -f "$KEPT.$$" "$KEPT"
fi
/usr/bin/python3 -B - "$BIN.json" "$PKG" "$JSON" "$NOTES" "$ENGINE" "$SAME" "$BEAUTY" "$HERE" <<'PY'
import json, sys
path, name, as_json, notes = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"
same, scripts = bool(sys.argv[6]), sys.argv[8]
with open(path) as f:
    report = json.load(f)
if not report["frames"] or not (report["controls"] or report["texts"]):
    print("bk audit: no frames or empty content. Check draw and the selected app.", file=sys.stderr)
    sys.exit(2)
found = report["findings"]
errors = [f for f in found if f["severity"] == "error"]
beauty = None
if sys.argv[7] == "true":
    sys.path.insert(0, scripts)
    from grade_app import beauty as score
    beauty = score(found)
if as_json:
    out = {"app": name, "engine": sys.argv[5], "frames": report["frames"], "controls": report["controls"], "texts": report["texts"], "millis": round(report["millis"], 1), "findings": found}
    if same:
        out["cached"] = True
    if beauty:
        out["beauty"] = beauty
    print(json.dumps(out, indent=1))
else:
    for f in found if notes else errors:
        where = f["page"] + ("  " + f["id"] if f["id"] else "")
        more = f" and {f['profiles'] - 1} more" if f["profiles"] > 1 else ""
        box = f"{f['x']:.0f},{f['y']:.0f} {f['w']:.0f}x{f['h']:.0f}, " if f["w"] or f["h"] else ""
        print(f"{f['severity']}: {f['rule']}  {where}: {f['detail']}  [{box}{f['profile']}{more}]")
    print(f"bk audit: {name}, {report['frames']} frames with {report['controls']} controls and {report['texts']} texts in {report['millis']:.0f} ms, {len(errors)} faults, {len(found) - len(errors)} notes{', as in the last audit: no source has changed' if same else ''}.")
    if beauty:
        lost = ", ".join(f"-{d['points']} {d['rule']}" + (f" ({d['times']})" if d["times"] > 1 else "") for d in beauty["deductions"])
        print(f"Beauty: {beauty['score']} of {beauty['of']}" + (f" ({lost})" if lost else ""))
sys.exit(1 if errors else 0)
PY
