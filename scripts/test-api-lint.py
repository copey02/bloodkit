#!/usr/bin/env python3
"""Exercise the CLI in a throwaway workspace. Never edit the shipped examples."""
from collections import Counter
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import sys

sys.dont_write_bytecode = True
import bk_api
import bk_lint
from diagnostics import parse

ROOT = Path(__file__).resolve().parents[1]
BK = ROOT / "bin/bk"


def check_docs():
    """Every public member has a `///` block in its source or is named in docs/API.md."""
    env = dict(os.environ, PATH=f"{Path.home()}/.blood/bin:{os.environ['PATH']}")
    text = (ROOT / "docs/API.md").read_text()
    details = bk_api.signature_details("bloodkit", ROOT, env)
    families = re.findall(r"`(\w+_)\*`", text)
    bare = []
    for owner, members in bk_api.every_signature("bloodkit", ROOT, env).items():
        for member in members:
            name = member if owner == "Functions" else f"{owner}.{member}"
            # A member counts as named when written as code: `.tx(` or `tx`, not the word in a sentence.
            written = rf"\b{member}\b" if owner == "Functions" else rf"[.`]{member}\b"
            # A family of presets is named once, as `ios_*`.
            family = any(member.startswith(prefix) for prefix in families)
            if not details[name]["doc"] and not family and not re.search(written, text):
                bare.append(name)
    assert not bare, f"{len(bare)} public names have no /// comment and are not in docs/API.md: {' '.join(bare)}"
    print("public API documented ok")


def lint(cwd, name, *flags):
    start = time.perf_counter()
    result = subprocess.run([BK, "lint", "--json", *flags, "examples/" + name], cwd=cwd,
                            stdout=subprocess.PIPE, text=True)
    elapsed = time.perf_counter() - start
    report = json.loads(result.stdout)
    assert result.returncode == report["exit_code"]
    print(name, round(elapsed * 1000), "ms", [d["code"] for d in report["diagnostics"]])
    return report


check_docs()
if "--check-docs" in sys.argv[1:]:
    sys.exit()
assert subprocess.check_output([BK, "api"], cwd=ROOT) == (ROOT / "docs/llms.txt").read_bytes()
for alias in ("app.page", "p.virtual_list", "r.icon", "c.rows", "f.section", "s.canvas", "fx.undo",
              "UiScene.fold", "UiChaosSession.inject", "ui_chaos_fuzz",
              "cv.image", "g.symbol", "i.title", "a.on_seek", "n.artwork", "b.icon", "w.poll",
              "Chat.composer", "ChatComposer.max_lines", "ChatPrompt.choice", "RichFind.next", "TableColumn.flex",
              "SwipeAction.destructive", "NotifyAction.reply", "MarkdownOptions.with_streaming", "CodeOptions.new",
              "DiffOptions.with_path"):
    assert b"pub fn " in subprocess.check_output([BK, "api", "show", alias], cwd=ROOT)

shown = subprocess.check_output([BK, "api", "show", "UiTextLayout", "md_layout"], cwd=ROOT, text=True)
assert "/// " in shown and "pub struct UiTextLayout" in shown and "lines: Vec<UiTextLine>" in shown, shown
for name in ("webview", "s.video"):
    result = subprocess.run([BK, "api", "show", name], cwd=ROOT, capture_output=True, text=True)
    assert result.returncode == 1 and "docs/API.md#capability-matrix" in result.stderr, result

for name in ("rows100k", "log", "player"):
    result = lint(ROOT, name, "--allow-warnings")
    # The rules about cost and looks are advice, and right about log and player.
    assert result["ok"] and not any(d["stage"] == "bloodkit" and d["code"] not in bk_lint.ADVISORY
                                    for d in result["diagnostics"])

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
    result = lint(cwd, "rows100k", "--allow-warnings")
    assert result["ok"], result
    assert not lint(cwd, "rows100k")["ok"], "warnings fail bk lint unless --allow-warnings is given"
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

# Draw-loop, draw-sort, draw-scan and interpolation shorthand, without a compile.
helpers = """
fn visible(data: Data) -> Vec<u64> {
    let out = Vec.new<u64>()
    for i in 0u64..data.items.len() { out.push(i) }
    out
}
fn ordered(mut v: Vec<u64>) { v.sort_by({ a, b => a.cmp(b) }) }
fn page(mut data: Data) { ordered(mut data.items) }
"""
view = """
pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    for item in 0u64..data.items.len() { app.title("$data.count items, $5, ${data.count}, $name.") }
    let rows = visible(data)
    page(mut data)
    data.items.sort()
    let cached = win.cache.ensure(key, { => visible(data) })
    // bk-lint: allow draw-sort
    data.items.sort()
    app.page("p", "P") { p => p.virtual_list("rows_$data", 1u64) { r => r.title("x") } }
}
"""
files = {Path("state.blood"): helpers, Path("draw.blood"): view}
parsed = {path: bk_lint.tokenize(text) for path, text in files.items()}
table = bk_lint.functions(parsed)
found = Counter(d["code"][3:] for path, text in files.items()
                for d in bk_lint.scan(path, text, parsed[path], set(), {}, table))
assert found == Counter({"draw-loop": 1, "draw-scan": 1, "draw-sort": 2, "interp-shorthand": 1, "unstable-id": 1}), found
print("draw-cost and interpolation rules ok")

# Looks: what a form's box holds, white on a pale colour, and three full stops.
def looks(body, uses=()):
    tokens = bk_lint.tokenize(body)
    return Counter(d["code"][3:] for d in bk_lint.scan(Path("draw.blood"), body, tokens, set(uses), {}))


section = 'pub fn draw(mut app: App<Msg>) { app.page("p", "P") { p => p.form { f => f.section("Tea") { s => %s } } } }'
save = 's.prominent_button("save", "Save", "", .Save)'
for body, wrong in [
        ('s.button_row { b => b.button("a", "Steep", "timer", .Primary, .Steep) }', 1),
        ('s.value("Tin", "Full"); ' + save, 1),
        ('if win.on { ' + save + ' }\n s.switch("on", "On", mut win.on)', 1),
        (save, 0),
        ('if win.on { s.text("Wait") } else { ' + save + ' }', 0),
        ('s.button("save", "Save", .Save); s.value("Tin", "Full")', 0),
        ('// bk-lint: allow grouped-buttons\n s.value("Tin", "Full"); ' + save, 0)]:
    assert looks(section % body) == Counter({"grouped-buttons": 1} if wrong else {}), (body, looks(section % body))
# The next section starts anew
two = section.replace("%s", 's.value("Tin", "Full") }\n f.section("") { s => ' + save)
assert not looks(two), looks(two)

tint = "pub fn draw(mut app: App<Msg>) { %s }"
hexes = "bloodkit.Color.hex(if app.is_light_mode() { 0x%s } else { 0x%s }, 1.0)"
for body, uses, wrong in [
        ("app.tint(%s)" % (hexes % ("1E7B3Cu32", "5BD37Fu32")), {"prominent_button"}, 1),
        ("let c = %s\n app.tint(c)" % (hexes % ("1E7B3Cu32", "FF7A5Cu32")), {"button_row", "Primary"}, 1),
        ("app.tint(%s)" % (hexes % ("1E7B3Cu32", "5BD37Fu32")), {"button"}, 0),
        ("app.tint(%s)" % (hexes % ("1E7B3Cu32", "8A5A2Bu32")), {"prominent_button"}, 0),
        ('s.prominent_button_tinted("a", "Go", "", .Custom(Color.hex(0xFFCC00u32, 1.0)), .Go)', (), 1),
        ('s.prominent_button_tinted("a", "Go", "", .Green, .Go)', (), 0)]:
    assert looks(tint % body, uses) == Counter({"prominent-contrast": 1} if wrong else {}), (body, looks(tint % body, uses))

for text, wrong in [("Loading...", 1), ("${name}...", 1), ("Loading…", 0), ("0...9", 0), ("...", 0)]:
    assert looks(tint % f'p.toolbar_button("go", "{text}", "plus", .Plain, .Go)')["ascii-ellipsis"] == wrong, text
assert not looks('fn f() { std.debug.print("wait...") }')
print("rules about looks ok")
