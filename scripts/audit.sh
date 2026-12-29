#!/bin/bash
# Behind `bk audit`: draws an app's pages without a window on screen, in iPhone, Duo, iPad and Mac sizes, light and dark, at
# the default and the largest text size, and prints the layout and accessibility faults it finds. Exit code 1 if there are any.
#
#   ./scripts/audit.sh --app examples/log [--json] [--notes]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
misuse() { echo "bk audit: $1" >&2; echo "Run 'bk audit --help' to see how to use it." >&2; exit 2; }

APP="" JSON=0 NOTES=0 OUT_ROOT="$ROOT/build"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --json) JSON=1; shift ;;
        --notes) NOTES=1; shift ;;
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
mkdir -p "$OUT_ROOT/audit"
OUT_ROOT="$(cd "$OUT_ROOT" && pwd -P)"
BIN="$OUT_ROOT/audit/$PKG"
LOG="$OUT_ROOT/audit/$PKG.log"
trap 'rm -f "$GEN"' EXIT
"$ROOT/scripts/gen-entry.sh" "$APP" "$PKG" "Audit" "dev.bloodkit.audit"
# Only `main` may provide the host, so the audit takes its place. The exports stay as they are.
/usr/bin/perl -0pi -e 's/pub fn main\(\).*?\n\}\n//s or die "no main\n"' "$GEN"
cat >> "$GEN" <<'BLOOD'

pub fn main() needs { std.sys.Stdio } {
    provide { bloodkit.BkHost } {
        let report = bloodkit.ui_audit_app<Data, Win, Msg>(
            init_data,
            init_win,
            { d, w, a => draw(mut d, mut w, mut a) },
            { d, w, move m, fx => on(mut d, mut w, move m, mut fx) }
        )
        try { std.sys.Stdio.write_out(std.json.encode(report))? } catch { std.sys.IoError { .. } => std.sys.Stdio.eprintln("cannot write the report") }
    }
}
BLOOD
if ! (cd "$ROOT" && blood build "$PKG.main" --release --opt 0 -o "$BIN") > "$LOG" 2>&1; then
    cat "$LOG" >&2
    echo "bk audit: the build failed." >&2
    exit 2
fi
rm -f "$GEN"
"$BIN" > "$BIN.json" || { echo "bk audit: $PKG stopped while its pages were drawn." >&2; exit 2; }

/usr/bin/python3 -B - "$BIN.json" "$PKG" "$JSON" "$NOTES" <<'PY'
import json, sys
path, name, as_json, notes = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"
with open(path) as f:
    report = json.load(f)
found = report["findings"]
errors = [f for f in found if f["severity"] == "error"]
if as_json:
    print(json.dumps({"app": name, "frames": report["frames"], "controls": report["controls"], "texts": report["texts"], "millis": round(report["millis"], 1), "findings": found}, indent=1))
else:
    for f in found if notes else errors:
        where = f["page"] + ("  " + f["id"] if f["id"] else "")
        more = f" and {f['profiles'] - 1} more" if f["profiles"] > 1 else ""
        print(f"{f['severity']}: {f['rule']}  {where}: {f['detail']}  "
              f"[{f['x']:.0f},{f['y']:.0f} {f['w']:.0f}x{f['h']:.0f}, {f['profile']}{more}]")
    print(f"bk audit: {name}, {report['frames']} frames with {report['controls']} controls and {report['texts']} texts in {report['millis']:.0f} ms, {len(errors)} faults, {len(found) - len(errors)} notes.")
sys.exit(1 if errors else 0)
PY
