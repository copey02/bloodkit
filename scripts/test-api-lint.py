#!/usr/bin/env python3
"""Exercise the CLI in a throwaway workspace. Never edit the shipped examples."""
from collections import Counter
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import sys

sys.dont_write_bytecode = True
from diagnostics import parse

ROOT = Path(__file__).resolve().parents[1]
BK = ROOT / "bin/bk"


def lint(cwd, name):
    start = time.perf_counter()
    result = subprocess.run([BK, "lint", "--json", "examples/" + name], cwd=cwd,
                            stdout=subprocess.PIPE, text=True)
    elapsed = time.perf_counter() - start
    report = json.loads(result.stdout)
    assert result.returncode == report["exit_code"]
    print(name, round(elapsed * 1000), "ms", [d["code"] for d in report["diagnostics"]])
    return report


assert subprocess.check_output([BK, "api"], cwd=ROOT) == (ROOT / "docs/llms.txt").read_bytes()
for alias in ("app.page", "p.virtual_list", "r.icon", "c.rows", "f.section", "s.canvas", "fx.undo"):
    assert b"pub fn " in subprocess.check_output([BK, "api", "show", alias], cwd=ROOT)

for name in ("rows100k", "log", "player"):
    result = lint(ROOT, name)
    assert result["ok"] and not any(d["stage"] == "bloodkit" for d in result["diagnostics"])

with tempfile.TemporaryDirectory() as tmp:
    cwd = Path(tmp)
    shutil.copy(ROOT / "workspace.blood", cwd)
    for folder in ("bloodkit", "examples"):
        shutil.copytree(ROOT / folder, cwd / folder)
    path = cwd / "examples/rows100k/src/app.blood"
    text = path.read_text().replace("Pick(str)", "Pick(str), Abandoned").replace(
        "match msg {", "match msg {\n        .Abandoned => (),")
    text = text.replace('app.page("rows"', '''app.tint(bloodkit.Color.hex(0x111111u32, 1.0))
    app.emit(.Pick("x"))
    data.count = data.count + 1u64
    app.sheet("edit", "Edit") { sh =>
        sh.form { f =>
            f.section("") { s =>
                s.canvas("plot", 80.0, "") { _canvas => }
            }
        }
    }
    app.page("rows_${data.count}"''').replace('        p.virtual_list', '''        p.toolbar_button("add", "Add", "plus", .Plain, .Pick("x"))
        p.toolbar_button("add", "", "plus", .Plain, .Pick("y"))
        p.virtual_list''').replace("r.id(id)", 'r.id(id)\n            r.icon("trash.bin", .Blue)')
    path.write_text(text)
    expected = Counter("dark-tint non-idempotent-emit draw-state-write sheet-missing-cancel missing-ax-label unstable-id duplicate-id missing-ax-label unknown-symbol unused-msg".split())
    result = lint(cwd, "rows100k")
    assert result["ok"], result
    assert Counter(d["code"][3:] for d in result["diagnostics"] if d["stage"] == "bloodkit") == expected
    path.write_text(text.replace("data.count = data.count + 1u64", 'let bad: i64 = "oops"'))
    expected.pop("draw-state-write")
    expected["type_mismatch"] = 1
    result = lint(cwd, "rows100k")
    assert not result["ok"]
    symbol = next(d for d in result["diagnostics"] if d["code"] == "bk/unknown-symbol")
    assert symbol["fix"].startswith("Use ") and symbol["line"]
    assert all(d["file"] and d["line"] and d["column"] for d in result["diagnostics"])
    assert Counter(d["code"].split("/")[-1] for d in result["diagnostics"]) == expected

# Exercise the normalizers without invoking Xcode on every lint fixture run.

location = {"artifactLocation": {"uri": "file:///tmp/Example%20App.m"},
            "region": {"startLine": 7, "startColumn": 3}}
sarif = {"runs": [{"results": [{"level": "error", "ruleId": "undeclared",
                                 "message": {"text": "unknown identifier"},
                                 "locations": [{"physicalLocation": location}]}]}]}
log = json.dumps(sarif, indent=2) + "\n1 error generated.\n" + json.dumps(sarif)
errors = list(parse(log, "clang"))
assert len(errors) == 2 and errors[0]["file"] == "/tmp/Example App.m"
assert errors[0]["line"] == 7 and errors[0]["column"] == 3
shader, = parse("shader.metal:31:9: error: bad declaration", "metal")
assert shader["line"] == 31 and shader["column"] == 9
issue, = parse("  ! Missing compiler\n    Fix: Install it\n", "doctor")
assert issue["severity"] == "warning" and issue["fix"] == "Install it"
