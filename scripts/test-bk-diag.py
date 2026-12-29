#!/usr/bin/env python3
"""Closure/arity/dialect enrichment suite and bounded --sweep proof."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
import bk_diag
import diagnostics

PKG = '''Package {
    name: "probe"
    caps: [.Env, .Fs, .Stdio]
    deps: [ Dep { name: "bloodkit", allow_ffi: true } ]
    ffi: .Some { value: Ffi { symbols: ["bk_macos_live_tick", "bk_ios_app_*", "bk_app_work"] } }
}
'''

HEAD = '''namespace probe

pub struct Data { pub count: u64, pub name: str }
pub struct Win { pub selected: bloodkit.SelectionSet }
pub enum Msg { Pick(str) }

pub fn init_data() -> Data { Data { count: 1u64, name: "x" } }
pub fn init_win() -> Win { Win { selected: bloodkit.SelectionSet.new() } }
'''

CASES = [
    ("closure typo text_fild -> Section.text_field",
     '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p => p.form { f => f.section("S") { s => s.text_fild("id", "L", "t", "p") } } }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: (d.get("receiver") or {}).get("owner") == "Section"
     and any(s["member"] == "text_field" for s in d.get("suggestions", []))
     and any(e["replacement"] == "text_field" for e in d.get("edits", []))),
    ("closure synonym heading -> Row.title",
     '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p => p.virtual_list("rows", 1u64) { r => r.heading("Hello") } }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: (d.get("receiver") or {}).get("owner") == "Row"
     and any(s["member"] == "title" for s in d.get("suggestions", []))
     and any(e["replacement"] == "title" for e in d.get("edits", []))),
    ("typed typo fx.notce -> Effects.notice",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg { .Pick(id) => { fx.notce("hi", "ok", .Pick(id)) } }
}''',
     lambda d: (d.get("receiver") or {}).get("owner") == "Effects"
     and any(e["replacement"] == "notice" for e in d.get("edits", []))
     and "Effects.notice" in (d.get("fix") or "")),
    ("typed typo fx.haptc -> Effects.haptic",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg { .Pick(id) => { fx.haptc(bloodkit.HAPTIC_GENERIC) } }
}''',
     lambda d: any(e["replacement"] == "haptic" for e in d.get("edits", []))),
    ("closure typo p.hero_imag -> Page.hero_image",
     '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p => p.hero_imag("", 120.0, "photo") }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: (d.get("receiver") or {}).get("owner") == "Page"
     and any(e["replacement"] == "hero_image" for e in d.get("edits", []))),
    ("cross-owner r.column -> Collection.column",
     '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p => p.virtual_list("rows", 1u64) { r => r.column("a", 1.0, 1.0) } }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: any(s.get("member") == "Collection.column" for s in d.get("suggestions", []))
     and "belongs on Collection, not Row" in (d.get("fix") or "")),
    ("cross-owner s.on_tap -> Row.on_tap hint",
     '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p => p.form { f => f.section("S") { s => s.on_tap(.Pick("x")) } } }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: any(s.get("hint") == "on_tap belongs on Row, not Section" for s in d.get("suggestions", [])[:1])),
    ("argument arity r.icon gets exact signature",
     '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p => p.virtual_list("rows", 1u64) { r => r.icon("star") } }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: d.get("code") == "argument_arity_mismatch"
     and "Row.icon" in (d.get("signature") or "") and "tint: UiTint" in (d.get("signature") or "")),
    ("dialect n as f64 -> n.to_f64()",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    let n = 1u64
    let m = n as f64
}''',
     lambda d: any(e["replacement"] == "n.to_f64()" for e in d.get("edits", []))),
    ("dialect let mut n -> let n",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    let mut n = 1u64
}''',
     lambda d: any(e["replacement"] == "" for e in d.get("edits", []))),
    ("dialect Option::Some -> Option.Some",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    let o = Option::Some(1u64)
}''',
     lambda d: any(e["replacement"] == "." for e in d.get("edits", []))),
    ("dialect if let Some(x) = o -> if o is .Some(x)",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    let o = Option.Some(1u64)
    if let Some(x) = o { let _ = x }
}''',
     lambda d: any(e["replacement"] == "if o is .Some(x)" for e in d.get("edits", []))),
    ("dialect v.len property -> v.len()",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    let v: Vec<str> = Vec.new()
    let n = v.len
}''',
     lambda d: any(e["replacement"] == "len()" for e in d.get("edits", []))),
    ("unknown field did-you-mean coun -> count",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    data.coun = 1u64
}''',
     lambda d: any(e["replacement"] == "count" for e in d.get("edits", []))),
    ("enum variant typo Pik -> Pick",
     '''pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg { .Pik(s) => () }
}''',
     lambda d: any(e["replacement"] == "Pick" for e in d.get("edits", []))),
    ("missing mut at call site bump(data.count)",
     '''pub fn bump(mut x: u64) { x = x + 1u64 }
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg { .Pick(id) => { bump(data.count) } }
}''',
     lambda d: any(e["replacement"] == "mut " for e in d.get("edits", []))
     and "argument 1 of bump" in (d.get("fix") or "")),
    ("missing mut in draw signature -> canonical patch",
     '''pub fn draw(data: Data, win: Win, app: bloodkit.App<Msg>) {
    app.title("P")
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}''',
     lambda d: any(e["replacement"] == "mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>"
                   for e in d.get("edits", []))),
]


def run_check(tmp, source):
    (tmp / "probe/src/state.blood").write_text(HEAD + source + "\n")
    proc = subprocess.run(["blood", "check", "--all-errors", "--json", "probe"],
                          cwd=tmp, capture_output=True, text=True)
    try:
        obj = json.loads(proc.stdout)
    except ValueError:
        return []
    items = list(diagnostics.blood(obj, "blood.check"))
    bk_diag.enrich_all(items, root=tmp, index_root=ROOT)
    return items


def main():
    env = dict(os.environ)
    env["PATH"] = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + env.get("PATH", "")
    os.environ["PATH"] = env["PATH"]
    toolchain = re.search(r'toolchain:\s*"([^"]+)"', (ROOT / "workspace.blood").read_text()).group(1)
    tmp = Path(tempfile.mkdtemp(prefix="bk_diag_test_"))
    try:
        shutil.copytree(ROOT / "bloodkit", tmp / "bloodkit",
                        ignore=shutil.ignore_patterns(".blood", ".DS_Store"))
        (tmp / "probe/src").mkdir(parents=True)
        (tmp / "probe/package.blood").write_text(PKG)
        (tmp / "workspace.blood").write_text(f'Workspace {{\n    toolchain: "{toolchain}"\n    members: ["probe", "bloodkit"]\n}}\n')
        passed = 0
        for name, source, check in CASES:
            items = run_check(tmp, source)
            if not items:
                print(f"FAIL {name}: no diagnostic")
                continue
            diag = items[0]
            if check(diag):
                passed += 1
                print(f"ok   {name}: {(diag.get('fix') or '')[:80]}")
            else:
                print(f"FAIL {name}: {json.dumps({k: diag.get(k) for k in ('code', 'message', 'receiver', 'fix', 'edits', 'suggestions') if diag.get(k) is not None})[:600]}")
        rate = passed / len(CASES)
        print(f"diag: {passed}/{len(CASES)} top-1 exact fixes ({rate:.0%}, target >=95%)")
        assert rate >= 0.95, "enrichment top-1 rate below 95%"

        # Bounded sweep: many independent errors inside one `draw` definition.
        multi = '''pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("P")
    app.page("rows", "Rows") { p =>
        p.virtual_list("rows", data.count) { r =>
            r.id("r_0")
            r.heading("x")
            r.subtitl("y")
            r.icon("star")
            r.column("a", 1.0, 1.0)
            r.on_click(.Pick("a"))
            r.value("v")
        }
    }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}'''
        (tmp / "probe/src/state.blood").write_text(HEAD + multi + "\n")
        (tmp / ".build").mkdir(exist_ok=True)
        shutil.copy(ROOT / ".build/bk_api_index.json", tmp / ".build/bk_api_index.json") \
            if (ROOT / ".build/bk_api_index.json").exists() else None
        started = time.monotonic()
        env2 = dict(os.environ, BLOOD_CACHE_DIR=os.environ.get("BLOOD_CACHE_DIR", str(tmp / ".cache")))
        proc = subprocess.run([str(ROOT / "bin/bk"), "check", "--sweep", "--json", "probe"],
                              cwd=tmp, capture_output=True, text=True, env=env2)
        elapsed = time.monotonic() - started
        try:
            report = json.loads(proc.stdout)
        except ValueError:
            print("FAIL sweep: invalid JSON", proc.stdout[:400], proc.stderr[:400])
            return 1
        hidden = report.get("sweep", {}).get("hidden", 0)
        count = len(report.get("diagnostics", []))
        print(f"sweep: {count} diagnostics ({hidden} hidden) in {report.get('sweep', {}).get('passes')} passes, {elapsed:.1f}s")
        assert proc.returncode == 1 and report.get("ok") is False
        assert hidden >= 4 and count >= 5, f"sweep exposed only {hidden} hidden errors"
        assert report.get("sweep", {}).get("passes", 0) <= 5
        print("diag: all passed")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
