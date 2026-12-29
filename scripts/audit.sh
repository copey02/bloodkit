#!/bin/bash
# Behind `bk audit`: draws an app's pages without a window on screen, in iPhone, Duo, iPad and Mac sizes, light and dark, at
# the default and the largest text size, and prints the layout and accessibility faults it finds. Exit code 1 if there are any.
#
# Runs non-database apps in the VM by default (no native host link, ~0.7 s); pass --native
# (or BK_AUDIT_ENGINE=native) to force the CoreText/AppKit host build, which is also
# used automatically when the VM run fails/refuses so findings and exit code match it.
#
#   ./scripts/audit.sh --app examples/log [--json] [--notes] [--native]
set -euo pipefail

ROOT="${BK_AUDIT_ROOT:-$(cd "$(dirname "$0")/.." && pwd -P)}"
misuse() { echo "bk audit: $1" >&2; echo "Run 'bk audit --help' to see how to use it." >&2; exit 2; }

APP="" JSON=0 NOTES=0 OUT_ROOT="$ROOT/build"
ENGINE="${BK_AUDIT_ENGINE:-auto}"
PSEUDO=false RTL=false HC=false DWC=false AX5=false CRAFT=false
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

VM_FN=ui_audit_app_vm NATIVE_FN=ui_audit_app OPTIONS=""
if [[ "$CRAFT" == true ]]; then
    VM_FN=ui_audit_craft_app NATIVE_FN=ui_audit_craft_app
elif [[ "$PSEUDO$RTL$HC$DWC$AX5" == *true* ]]; then
    if ! grep -qs 'fn ui_audit_app_vm_ex' "$ROOT/vendor/bloodkit/src/ui_audit.blood" && ! grep -qs 'fn ui_audit_app_vm_ex' "$ROOT/bloodkit/src/ui_audit.blood"; then
        misuse "this BloodKit version lacks ui_audit_app_vm_ex. Upgrade BloodKit to enable stress flags."
    fi
    VM_FN=ui_audit_app_vm_ex NATIVE_FN=ui_audit_app_vm_ex
    OPTIONS=", bloodkit.UiAuditOptions { pseudo_double: $PSEUDO, rtl: $RTL, hc: $HC, dwc: $DWC, ax5: $AX5 }"
fi
audit_vm() {
    rm -f "$VM_TESTS"
    cat > "$VM_TESTS" <<EOF
namespace ${PKG//-/_}

@tag("vm")
test "bk_audit_vm_report" {
    let report = bloodkit.$VM_FN<Data, Win, Msg>(
        init_data,
        init_win,
        { d, w, a => draw(mut d, mut w, mut a) },
        { d, w, move m, fx => on(mut d, mut w, move m, mut fx) }$OPTIONS
    )
    let payload = std.json.encode(report)
    std.test.fail_msg("@@BK_AUDIT_JSON@@\${payload}")
}
EOF
    local target="$APP"
    case "$target" in "$ROOT"/*) target="${target#"$ROOT"/}" ;; esac
    local rc=0
    (cd "$ROOT" && blood test "$target" -k "bk_audit_vm_report" --engine vm --tag vm --json) > "$VM_LOG" 2>&1 || rc=$?
    rm -f "$VM_TESTS"
    # The one intentional failure transports JSON without host effects.
    /usr/bin/python3 -B - "$VM_LOG" "$BIN.json" <<'PY'
import json, sys
try:
    obj = json.load(open(sys.argv[1]))
    if obj["executed"] != 1 or obj.get("refused", 0) or len(obj["choices"]) != 1:
        sys.exit(1)
    detail = obj["choices"][0]["observation"]["detail"]
    payload = detail.split("@@BK_AUDIT_JSON@@", 1)[1]
    if len(payload.encode()) > 14000:
        sys.exit(1)
    report = json.loads(payload)
    with open(sys.argv[2], "w") as f:
        json.dump(report, f)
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
            { d, w, move m, fx => on(mut d, mut w, move m, mut fx) }$OPTIONS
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
# Skip the VM for SQLite apps. Indirect host requirements still fall back on a failed VM run.
if [[ "$ENGINE" == auto ]] && grep -Erq --include='*.blood' --exclude=bk_entry_gen.blood \
        '(^|[^[:alnum:]_])(BkDbHost|bloodkit\.(Db|BkDbHost))([^[:alnum:]_]|$)' "$APP/src"; then
    ENGINE=native
fi
if [[ "$ENGINE" != native ]] && audit_vm; then
    ENGINE=vm
else
    ENGINE=native
    audit_native
fi
/usr/bin/python3 -B - "$BIN.json" "$PKG" "$JSON" "$NOTES" "$ENGINE" <<'PY'
import json, sys
path, name, as_json, notes = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"
with open(path) as f:
    report = json.load(f)
if not report["frames"] or not (report["controls"] or report["texts"]):
    print("bk audit: no frames or empty content. Check draw and the selected app.", file=sys.stderr)
    sys.exit(2)
found = report["findings"]
errors = [f for f in found if f["severity"] == "error"]
if as_json:
    print(json.dumps({"app": name, "engine": sys.argv[5], "frames": report["frames"], "controls": report["controls"], "texts": report["texts"], "millis": round(report["millis"], 1), "findings": found}, indent=1))
else:
    for f in found if notes else errors:
        where = f["page"] + ("  " + f["id"] if f["id"] else "")
        more = f" and {f['profiles'] - 1} more" if f["profiles"] > 1 else ""
        print(f"{f['severity']}: {f['rule']}  {where}: {f['detail']}  "
              f"[{f['x']:.0f},{f['y']:.0f} {f['w']:.0f}x{f['h']:.0f}, {f['profile']}{more}]")
    print(f"bk audit: {name}, {report['frames']} frames with {report['controls']} controls and {report['texts']} texts in {report['millis']:.0f} ms, {len(errors)} faults, {len(found) - len(errors)} notes.")
sys.exit(1 if errors else 0)
PY
