"""Small public receiver index, derived from the pinned compiler's signatures."""
import argparse
import difflib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ALIASES = dict(app="App", p="Page", d="Destination", c="Collection", r="Row",
               f="Form", s="Section", sh="Sheet", fx="Effects", m="Menu")
OWNERS = list(ALIASES.values()) + """
ButtonRow Accessory Cover GridItem CanvasScope NowPlaying NowMenu MenuBarScope
NavPath SelectionSet Worker
UiTestHarness UiSim UiMockEnv UiAuditReport UiAuditFinding UiAuditProfile UiSimTimer
""".split()
FUNCTIONS = set("""
fnv1a_u32 ui_audit_app ui_audit_frame ui_audit_inputs ui_audit_plan
ui_audit_profiles ui_contrast_ratio
""".split())


def signatures(kit):
    cache = Path("build/bk-api.json")
    sources = [Path(__file__), Path("workspace.blood"), Path("package.lock")]
    if kit:
        sources.extend(Path(kit, "src").rglob("*.blood"))
    stamp = {str(p): p.stat().st_mtime_ns for p in sources if p.exists()}
    if cache.exists():
        old, data = json.loads(cache.read_text())
        if old == stamp:
            return data
    result = subprocess.check_output(["blood", "map", "bloodkit", "--docs", "--json"])
    data = {name: {} for name in OWNERS}
    data["Functions"] = {}
    for item in json.loads(result)["sigs"]:
        parts = item["name"].split(".")
        if len(parts) == 3 and parts[1] in data and item["visibility"] == "pub":
            data[parts[1]][parts[2]] = item["sig"]
        elif len(parts) == 2 and parts[0] == "bloodkit" and parts[1] in FUNCTIONS and item["visibility"] == "pub":
            data["Functions"][parts[1]] = item["sig"]
    if not any(data.values()):
        sys.exit("No BloodKit members found in blood map")
    cache.parent.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=cache.parent, delete=False) as out:
        json.dump([stamp, data], out)
    os.replace(out.name, cache)
    return data


def main():
    parser = argparse.ArgumentParser(prog="bk api")
    parser.add_argument("action", choices=["show", "index"], default="index", nargs="?")
    parser.add_argument("names", nargs="*")
    args = parser.parse_args()
    if bool(args.names) != (args.action == "show"):
        parser.error("use bk api index or bk api show p.virtual_list [Type.member ...]")
    data = signatures(os.environ.get("BK_KIT"))
    if args.action == "index":
        print("bk api show p.virtual_list | docs/API.md")
        aliases = {v: k for k, v in ALIASES.items()}
        for owner, methods in data.items():
            label = owner + ("=" + aliases[owner] if owner in aliases else "")
            print(label, *sorted(methods))
        return
    status = 0
    for name in args.names:
        receiver, _, member = name.partition(".")
        if "." not in name and name in data["Functions"]:
            print(data["Functions"][name])
            continue
        owner = ALIASES.get(receiver, receiver)
        methods = data.get(owner, {})
        if member in methods:
            print(methods[member])
        else:
            options = sorted(methods or [k for k in data if k])
            near = difflib.get_close_matches(member if methods else receiver, options, n=1)
            hint = " Did you mean " + near[0] + "?" if near else ""
            print(f"Unknown {name}.{hint} Available:", *options, file=sys.stderr)
            status = 1
    sys.exit(status)


if __name__ == "__main__":
    main()
