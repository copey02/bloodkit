#!/usr/bin/env python3
"""Closure/arity/dialect enrichment suite and bounded --sweep proof."""
import json
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import queue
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


# Blood 0.0.25 cases: (name, source, code, text the fixed file must contain).
# Each fix is applied and recompiled, so a corrupted edit cannot pass.
ON = "pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}\n"
DRAW = "pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {\n}\n"


def in_draw(body):
    return "pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {\n" + body + "\n}\n" + ON


def top(source):
    return source + "\n" + DRAW + ON


FIXES = [
    ("method ordinal: s.text_field wants mut",
     in_draw('    app.page("r", "R") { p => p.form { f => f.section("S") { s => s.text_field("id", "L", data.name, "p") } } }'),
     "convention_mismatch", '"L", mut data.name, "p")'),
    ("free function wants mut", top("fn bump(mut x: u64) {}\nfn g() {\n    let n = 1u64\n    bump(n)\n}"),
     "convention_mismatch", "bump(mut n)"),
    ("method keeps its argument", top("pub struct B { pub v: Vec<str> }\nfn keep(s: str, mut b: B) { b.v.push(s) }"),
     "convention_mismatch", "b.v.push(s.clone())"),
    ("read-only callee, drop mut", top("fn f(a: str) {}\nfn g(mut a: str) { f(mut a) }"),
     "convention_mismatch", "{ f(a) }"),
    ("closure wants move", top('fn each(f: (move str) -> ()) { f(move "a".clone()) }\nfn g() { each({ x => () }) }'),
     "convention_mismatch", "{ move x => () }"),
    ("closure wants view", top('fn each(f: str -> ()) { f("a") }\nfn g() { each({ move x => () }) }'),
     "convention_mismatch", "{ x => () }"),
    ('"$data.count" gets braces, never a derive', in_draw('    app.title("$data.count")'),
     "trait_impl", '"${data.count}"'),
    ('"$win.selected" after non-ASCII text', in_draw('    app.title("h\u00e9llo \u2026 $win.selected.len()")'),
     "trait_impl", "${win.selected.len()}"),
    ("show a struct: derive", in_draw('    let s = "v ${data}"'), "trait_impl", "@derive(std.Show)\npub struct Data"),
    ("compare structs: derive Eq", top("pub struct S { pub a: u64 }\nfn f(a: S, b: S) -> bool { a == b }"),
     "trait_impl", "@derive(std.Eq)\npub struct S"),
    ("iterate a map", top("fn f(m: std.Map<str, u64>) { for k in m {} }"), "trait_impl",
     "for (k, _value) in m.entries()"),
    ("@derive(Clone)", top("@derive(std.Show, Clone)\npub struct S { pub a: u64 }"), "derive_attr",
     "@derive(std.Show)\n"),
    ("inner type lacks Json", top("pub struct Inner { pub a: u64 }\n@derive(std.Json)\npub struct Outer { pub i: Inner }"),
     "derive_attr", "@derive(std.Json)\npub struct Inner"),
    ("Copy on a text struct", top("@derive(Copy)\npub struct S { pub a: str }"), "invalid_copy",
     "\npub struct S"),
    ("moved_read_param", top("fn keep(v: Vec<str>) -> Vec<str> { v }"), "moved_read_param", "{ v.clone() }"),
    ("view_escapes", top("fn first(v: Vec<str>) -> str { v[0u64] }"), "view_escapes", "{ v[0u64].clone() }"),
    ("live_view", top('fn f(mut v: Vec<str>) {\n    let a = v[0u64]\n    v.push("x")\n    let n = a.len()\n}'),
     "live_view", "let a = v[0u64].clone()"),
    ("use_after_move", top("fn take(move s: Vec<u64>) {}\nfn f() {\n    let a = Vec.new<u64>()\n    take(move a)\n    let n = a.len()\n}"),
     "use_after_move", "take(move a.clone())"),
    ("Some without a dot", top("fn f() -> std.Option<u64> { Some(1u64) }"), "unbound_name", ".Some(1u64)"),
    ("usize", top("fn f(a: usize) {}"), "unbound_name", "a: u64"),
    ("nil", top("fn f() -> std.Option<u64> { nil }"), "unbound_name", "{ .None }"),
    ("String type", top("fn f(a: String) {}"), "syntax_error", "a: str"),
    ("#[derive]", top("#[derive(Clone, Debug, PartialEq)]\npub struct S { pub a: u64 }"), "syntax_error",
     "@derive(std.Show, std.Eq)"),
    ("while let", top("fn n() -> std.Option<u64> { .None }\nfn f() { while let Some(x) = n() { } }"), "syntax_error",
     "while n() is .Some(x)"),
    ("fails before needs", top("fn f() -> u64 fails { std.NotFound } needs { std.sys.Fs } { 1u64 }"), "syntax_error",
     "needs { std.sys.Fs } fails { std.NotFound }"),
    ("block comment", top("/* hi */\nfn f() {}"), "syntax_error", "// hi"),
    ("func", top("func f() {}"), "syntax_error", "\nfn f() {}"),
    ("var", top("fn f() { var x = 1u64 }"), "syntax_error", "let x = 1u64"),
    ("vec! macro", top("fn f() { let s = vec![1u64] }"), "syntax_error", "let s = [1u64]"),
    ("contains_key", top('fn f(m: std.Map<str, u64>) -> bool { m.contains_key("a") }'), "dot_call",
     'm.contains_str("a")'),
    ("to_uppercase", top("fn f(m: str) -> str { m.to_uppercase() }"), "dot_call", "m.upper()"),
    ("to_string on a number", top("fn f(m: u64) -> str { m.to_string() }"), "dot_call", "std.text.show(m)"),
    ("to_owned on str", top("fn f(m: str) -> str { m.to_owned() }"), "dot_call", "m.clone()"),
    ("std.Option.unwrap", top("fn f(o: std.Option<u64>) -> u64 { o.unwrap() }"), "dot_call", "(o ?? 0u64)"),
    (".iter() in a for loop", top("fn f(v: Vec<u64>) { for x in v.iter() {} }"), "dot_call", "for x in v {}"),
    ("std.Json.encode", top("fn f(v: u64) -> str { std.Json.encode(v) }"), "dot_call", "std.json.encode(v)"),
    ("unhandled NotFound", top("fn f(v: Vec<u64>) -> u64 { v.get(0u64)? }"), "unhandled_failure",
     "fails { std.NotFound }"),
    ("u32 to u64", top("fn f(a: u32) -> u64 { a }"), "type_mismatch", "{ a.to_u64() }"),
    ("if without else", top("fn f(a: bool) -> u64 { if a { 1u64 } }"), "type_mismatch", "else { 0u64 }"),
    ("Option<view str>", top('pub struct H { pub m: std.Map<str, str> }\nfn f(h: H) -> std.Option<str> { h.m.get_view("a") }'),
     "type_mismatch", "get_cloned"),
    ("while true with a value", top("fn f() -> u64 {\n    let x = while true { break 1u64 }\n    x\n}"),
     "loop_break_type_mismatch", "let x = loop {"),
    ("str + str", top("fn f(a: str, b: str) -> str { a + b }"), "invalid_operator", '"${a}${b}"'),
    ('"x: " + a', top('fn f(a: str) -> str { "x: " + a }'), "invalid_operator", '"x: ${a}"'),
    ("missing struct field", top("pub struct S { pub a: u64, pub b: u64 }\nfn f() -> S { S { a: 1u64 } }"),
     "missing_struct_field", "a: 1u64, b: 0u64"),
    ("misspelled struct field", top('pub struct S { pub title: str }\nfn f() -> S { S { titl: "x" } }'),
     "extra_struct_field", 'S { title: "x" }'),
    ("non-exhaustive match", top("fn f(o: std.Option<u64>) { match o { .Some(x) => (), } }"),
     "non_exhaustive_match", ".None => ()"),
    ("refutable let", top("fn f(o: std.Option<u64>) {\n    let .Some(x) = o\n}"), "refutable_let",
     "else { return }"),
    ("missing needs", top("fn g() needs { std.sys.Clock } {}\nfn f() { g() }"), "service_wiring",
     "fn f() needs { std.sys.Clock } { g() }"),
    ("move out of a list", top("fn take(move s: str) {}\nfn f(v: Vec<str>) { take(move v[0u64]) }"),
     "move_from_index", "v[0u64].clone()"),
    ("push while iterating", top("fn f(mut v: Vec<u64>) { for x in v { v.push(x) } }"), "aliased_loop_source",
     "for x in v.clone()"),
    ("write through a loop binder", top("pub struct S { pub a: u64 }\nfn f(mut v: Vec<S>) { for x in v { x.a = 1u64 } }"),
     "cannot_mutate_immutable_borrow", "for x in mut v"),
]


def apply_edits(tmp, edits):
    for rel in {e["file"] for e in edits}:
        path = tmp / rel
        data = path.read_bytes()
        for e in sorted((e for e in edits if e["file"] == rel), key=lambda e: e["start_byte"], reverse=True):
            data = data[:e["start_byte"]] + e["replacement"].encode() + data[e["end_byte"]:]
        path.write_bytes(data)


def run_fix(tmp, source, code, want):
    items = run_check(tmp, source)
    if not items:
        return "no diagnostic", False
    d = items[0]
    if d["code"] != code:
        return f"code {d['code']}: {d['message'][:160]}", False
    edits = d.get("edits") or (d.get("suggestions") or [{}])[0].get("edits")
    if not edits:
        return "no edit: " + d["message"][:200], False
    apply_edits(tmp, edits)
    fixed = (tmp / "probe/src/state.blood").read_text()
    if want not in fixed:
        return f"wrong edit {edits}", True
    after = subprocess.run(["blood", "check", "--all-errors", "--json", "probe"],
                           cwd=tmp, capture_output=True, text=True)
    left = list(diagnostics.blood(json.loads(after.stdout), "blood.check"))
    if left:
        return f"still fails after the fix: {left[0]['code']} {left[0]['message'][:160]}", True
    return d.get("fix") or "", None


def make_workspace(tmp, toolchain):
    shutil.copytree(ROOT / "bloodkit", tmp / "bloodkit",
                    ignore=shutil.ignore_patterns(".blood", ".DS_Store"))
    (tmp / "probe/src").mkdir(parents=True)
    (tmp / "probe/package.blood").write_text(PKG)
    (tmp / "workspace.blood").write_text(f'Workspace {{\n    toolchain: "{toolchain}"\n    members: ["probe", "bloodkit"]\n}}\n')


def dx_case(entry):
    """A case that `bk dx-report --write-regressions scripts --apply` wrote from real use."""
    want = entry["expect"]
    return (entry["name"], entry["source"], lambda d: d.get("code") == want["code"]
            and (d.get("receiver") or {}).get("owner") == want["owner"]
            and any(s["member"] == want["member"] for s in d.get("suggestions", []))
            and any(e["replacement"] == want["replacement"] for e in d.get("edits", [])))


if (SCRIPTS / "dx-cases.json").is_file():
    CASES += [dx_case(e) for e in json.loads((SCRIPTS / "dx-cases.json").read_text())]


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
    workers = min(6, os.cpu_count() or 2)
    try:
        spaces = queue.Queue()
        for i in range(workers):
            space = tmp / f"w{i}"
            make_workspace(space, toolchain)
            spaces.put(space)
        tmp = tmp / "w0"

        def borrow(job):
            space = spaces.get()
            try:
                return job(space)
            finally:
                spaces.put(space)

        with ThreadPoolExecutor(workers) as pool:
            checked = list(pool.map(lambda c: borrow(lambda ws: run_check(ws, c[1])), CASES))
            fixed = list(pool.map(lambda c: borrow(lambda ws: run_fix(ws, *c[1:])), FIXES))
        passed = 0
        for (name, _source, check), items in zip(CASES, checked):
            if not items:
                print(f"FAIL {name}: no diagnostic")
                continue
            diag = items[0]
            if check(diag):
                passed += 1
                print(f"ok   {name}: {(diag.get('fix') or '')[:80]}")
            else:
                print(f"FAIL {name}: {json.dumps({k: diag.get(k) for k in ('code', 'message', 'receiver', 'fix', 'edits', 'suggestions') if diag.get(k) is not None})[:600]}")
        corrupted = 0
        for (name, *_), (detail, failed) in zip(FIXES, fixed):
            corrupted += failed is True
            passed += failed is None
            print(f"{'ok  ' if failed is None else 'FAIL'} {name}: {detail[:200 if failed is not None else 80]}")
        total = len(CASES) + len(FIXES)
        rate = passed / total
        print(f"diag: {passed}/{total} top-1 exact fixes ({rate:.0%}, target >=95%); {corrupted} corrupted edits")
        assert total >= 35 and corrupted == 0, "a fix corrupted its file"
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
        shutil.rmtree(tmp.parent, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
