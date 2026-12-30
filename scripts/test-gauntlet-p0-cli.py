#!/usr/bin/env python3
"""Regression checks for the standalone CLI, host wiring and draw lint."""
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run(cwd, *args, expected=0):
    result = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=600,
                            env=dict(os.environ, BK_BACKGROUND="1", DO_NOT_TRACK="1"))
    assert result.returncode == expected, (args, result.stderr, result.stdout)
    return result.stdout


def test_app(app):
    run(ROOT, "./bin/bk", "new", "DbSmoke", "com.example.dbsmoke", app,
        "--accent", "4F46E5,818CF8", "--background-audio")
    settings = json.loads((app / "bk.json").read_text())
    assert settings["accent"] == "4F46E5,818CF8" and settings["ios"]["background_audio"] is True

    # Exercise the real recipe without creating a persistent database. Its VM tests
    # only call pure helpers. The generated hosts must supply both Db and Env.
    src = app / settings["app"] / "src"
    test_lint(app, src)
    for path in (ROOT / "recipes/sqlite-store/src").glob("*.blood"):
        code = path.read_text().replace("namespace recipe_sqlite_store", "namespace " + settings["app"])
        code = code.replace('Db.open("notes.sqlite"', 'Db.open(""')
        code = code.replace("pub struct Win {}", "pub struct Win { pub scene: str }")
        code = code.replace("pub fn init_win() -> Win { Win {} }", '''pub fn init_win() -> Win needs { std.sys.Env } {
    Win { scene: std.sys.Env.var("BK_LOOK_SCENE") ?? "Notes" }
}''')
        code = code.replace("let win = init_win()", 'let win = Win { scene: "Notes" }')
        (src / path.name).write_text(code.replace('app.title("Notes")', 'app.title(win.scene.clone())'))
    state = (src / "state.blood").read_text()
    assert 'Db.open(""' in state and 'std.sys.Env.var("BK_LOOK_SCENE")' in state
    assert "needs { bloodkit.BkDbHost }" in state.split("pub fn on(", 1)[1]
    report = json.loads(run(app, "./bin/bk", "audit", "--json"))
    assert report["engine"] == "native" and all(report[k] > 0 for k in ("frames", "controls", "texts")), report
    print("PASS bk new and native SQLite audit", report["frames"], "frames", flush=True)

    # The scorecard actually builds both binaries. Its process can exit 0 even
    # when a layer fails, so check the decisions and the binary sizes too.
    card = json.loads(run(app, "./bin/bk", "scorecard", "--brief", "--json"))
    assert card["ok"] and not card["failed"], card
    assert all(card["bytes"][platform] > 0 for platform in ("mac", "ios")), card
    print("PASS SQLite scorecard and Mac/iOS builds with BK_LOOK_SCENE", flush=True)


def test_lint(app, src):
    state = src / "state.blood"
    state.write_text(state.read_text().replace("pub struct Win {", """pub struct Win {
    pub rows: bloodkit.Derived<u64, Vec<u64>>
    pub count: bloodkit.Derived<u64, u64>
    """).replace("Win { selected:", """Win {
    rows: bloodkit.Derived.new(Vec.new<u64>()), count: bloodkit.Derived.new(0u64), selected:"""))
    draw = src / "draw.blood"
    view = """namespace db_smoke

fn ordered(data: Data) -> Vec<u64> {
    let ids: Vec<u64> = Vec.new()
    for i in 0..data.items.len() { ids.push(data.items[i].id) }
    ids.sort()
    ids
}

fn cached(data: Data, mut win: Win) {
    let _ = win.rows.ensure(data.next_id) { _ => ordered(data) }
}

fn count_items(data: Data, mut win: Win) {
    let _ = win.count.ensure(data.next_id, { _ =>
        let count = 0u64
        for i in 0..data.items.len() { if data.items[i].done { count = count + 1u64 } }
        count
    })
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    cached(data, mut win)
    count_items(data, mut win)
    let ios = app.is_ios()
    let kind = 0u64
    app.page("items", "Items") { p =>
        p.toolbar_button("add", "Add", "plus", .Plain, .Add)
        p.form { f => f.section("") { s =>
            s.stack("summary", "Summary") { st => st.badge("Weekly Insight", .Accent) }
            if ios { s.picker("kind", "Kind", mut kind, ["A", "B"]) }
            else { s.segmented("kind", "Kind", mut kind, ["A", "B"]) }
        } }
        p.virtual_list("rows", win.rows.val.len()) { r =>
            r.id("row_${r.index}")
            r.badge("New", .Accent)
            r.on_tap(.Toggle("row"))
        }
    }
}
"""
    draw.write_text(view)
    clean = json.loads(run(app, "./bin/bk", "lint", "--json"))
    assert clean["ok"] and not any(d["code"].startswith("bk/") for d in clean["diagnostics"]), clean

    bad = view.replace('s.picker(', 's.button("kind", "Again", .Add); s.picker(')
    bad = bad.replace('"plus"', '"trash.bin"').replace('let ios =', 'let _ = ordered(data); let ios =')
    draw.write_text(bad)
    result = json.loads(run(app, "./bin/bk", "lint", "--json", expected=1))
    codes = Counter(d["code"] for d in result["diagnostics"] if d["code"].startswith("bk/"))
    assert codes == {"bk/duplicate-id": 1, "bk/unknown-symbol": 1, "bk/draw-sort": 1}, result
    print("PASS badge text, cached work, branch IDs and genuine lint findings", flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="bk_gauntlet_") as tmp:
        test_app(Path(tmp) / "app")
