#!/usr/bin/env python3
"""Acceptance test of the R3-P1 agent toolchain: each target is measured and printed, then judged.

Needs Xcode (cc, actool) and the pinned Blood compiler. Everything it writes is in a temporary folder.
`--only daemon,mcp,accent,diag,store,plan,verify,trace,settings` runs a part.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time
import zlib

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
FAILED, MISSED = [], []
ENV = dict(os.environ, PATH=os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + os.environ.get("PATH", ""))
for name in ("BK_DEV_DIR", "BK_TRACE_DX", "BK_TRACE_DX_DIR", "DO_NOT_TRACK", "BK_TRACE_DX_CHILD", "BK_TRACE_SESSION"):
    ENV.pop(name, None)

# A dev app: it answers `req` with `res` in its state folder, as bloodkit/dev/bloodkit_dev.m does.
APP = r'''
import json, os, select, sys
folder = sys.argv[1]
queue = select.kqueue()
queue.control([select.kevent(os.open(folder, os.O_RDONLY), select.KQ_FILTER_VNODE,
                             select.KQ_EV_ADD | select.KQ_EV_CLEAR, select.KQ_NOTE_WRITE)], 0)
tree = {"groups": [{"name": "main", "nodes": [{"role": "button", "id": "add", "ref": "n1", "label": "Add", "value": ""}]}]}
seen = None
print("ready", flush=True)
while True:
    try:
        with open(os.path.join(folder, "req"), "rb") as f:
            req = json.loads(f.read())
    except (OSError, ValueError):
        req = None
    if req and req["id"] != seen:
        seen = req["id"]
        body = json.dumps(tree) if req["op"] == "inspect" else '- button "Add" [ref=n1]\n'
        with open(os.path.join(folder, ".res"), "w") as f:
            f.write(json.dumps({"id": seen, "ok": True, "frames": 2, "active": False}) + "\n" + body)
        os.replace(os.path.join(folder, ".res"), os.path.join(folder, "res"))
    queue.control(None, 4, 1.0)
'''

PODCAST = {
    "schema": 1,
    "app": {"title": "Podcasts", "targets": ["mac", "ios"], "nav_path": True, "accessory": "player_bar",
            "settings": {"mac_window": True}},
    "destinations": [
        {"id": "shows", "title": "Shows", "symbol": "mic.fill", "platform": "all",
         "content": {"kind": "adaptive", "entity": "Show", "selection": "single", "search": True, "sort": True},
         "empty": {"symbol": "mic.slash", "title": "No Shows", "body": "Add a show.", "action": "add_show"},
         "empty_filtered": {"symbol": "magnifyingglass", "title": "No Matches", "body": "Try another query."},
         "detail": {"id": "show_detail", "entity": "Show", "view": "adaptive", "adapt": "pushed_page"},
         "actions": [{"id": "add_show", "label": "Add Show", "symbol": "plus", "placement": "toolbar", "msg": "OpenAddShow"},
                     {"id": "remove_show", "label": "Remove", "symbol": "trash", "placement": "row_swipe_trailing",
                      "destructive": True, "msg": "RemoveShow"}]},
        {"id": "settings", "title": "Settings", "symbol": "gearshape.fill", "platform": "ios_only",
         "content": {"kind": "form"}, "settings": {"mac_window": True}}],
    "sheets": [{"id": "show_edit", "title": "Add Show", "trigger_action": "add_show", "entity": "Show", "mode": "create",
                "fields": [{"name": "title", "kind": "text_field", "required": True}], "dirty_guard": "ask_discard",
                "cancel_msg": "CancelShowDraft", "confirm_msg": "SaveShowDraft",
                "confirm_enabled_when": "required_filled"}],
    "data_entities": [{"name": "Show", "id_field": "id", "row_id_template": "show_${id}", "storage": "keyed_json",
                       "fields": [{"name": "id", "type": "u64"}, {"name": "title", "type": "str"}],
                       "mutations": [{"name": "RemoveShow", "kind": "delete", "undo": "notice"}]}],
    "win_state": [{"name": "path", "type": "bloodkit.NavPath", "scope": "win", "role": "path"},
                  {"name": "selected", "type": "bloodkit.SelectionSet", "scope": "win", "role": "selection"},
                  {"name": "search", "type": "str", "scope": "win", "role": "search"},
                  {"name": "draft", "type": "ShowDraft", "scope": "win", "role": "draft", "for_sheet": "show_edit"}],
    "effects": [{"kind": "load_data", "key": "store", "file": "p.json", "trigger": "on_startup", "result_msg": "Loaded"},
                {"kind": "save_data", "key": "store", "file": "p.json", "trigger": "SaveShowDraft"},
                {"kind": "undo", "trigger": "RemoveShow", "label": "Remove Show", "replay_msg": "Replay"},
                {"kind": "notice", "trigger": "RemoveShow", "text": "Removed", "label": "Undo", "result_msg": "Undo"}],
    "recipes_used": ["keyed-store", "search-filter", "sheet-form", "adaptive-grid", "undo-redo", "tabbed-settings",
                     "media-player"],
}


def check(ok, text):
    print(("ok   " if ok else "FAIL ") + text, flush=True)
    if not ok:
        FAILED.append(text)


def note(met, text):
    print(("ok   " if met else "MISS ") + text, flush=True)
    if not met:
        MISSED.append(text)


def check_timed(ok, within_budget, text):
    # Shared runners measure latency, but only dedicated local runs enforce it.
    if ok and os.environ.get("CI"):
        note(within_budget, text)
    else:
        check(ok and within_budget, text)


def run(command, cwd=ROOT, env=None, **more):
    return subprocess.run([str(c) for c in command], cwd=cwd, env=env or ENV, capture_output=True, text=True,
                          errors="replace", timeout=600, **more)


def timed(command, times, **more):
    """(p50 in ms, the last result), after one call that warms up whatever it starts."""
    run(command, **more)
    spent = []
    for _ in range(times):
        start = time.perf_counter()
        done = run(command, **more)
        spent.append((time.perf_counter() - start) * 1000)
    return statistics.median(spent), done


class DevApp:
    def __init__(self, tmp):
        self.state = tmp / "state"
        self.state.mkdir(parents=True, exist_ok=True)

    def __enter__(self):
        self.proc = subprocess.Popen([sys.executable, "-c", APP, str(self.state)], stdout=subprocess.PIPE, text=True)
        self.proc.stdout.readline()
        return self

    def __exit__(self, *_):
        self.proc.kill()
        self.proc.wait()


def daemon(tmp):
    client = tmp / "bkclient"
    run(["cc", "-O2", "-Wall", "-Wextra", "-Werror", SCRIPTS / "bkclient.c", "-o", client]).check_returncode()
    with DevApp(tmp / "daemon") as app:
        env = dict(ENV, BKD_SOCK=str(tmp / "bkd.sock"), BK_BKD_SCRIPT=str(SCRIPTS / "bkd.py"), BK_DEV_DIR=str(app.state))
        try:
            for words, expect in ((["inspect"], '"ref": "n1"'), (["a11y"], "[ref=n1]"),
                                  (["api", "show", "p.virtual_list"], "Page.virtual_list")):
                p50, done = timed([client, *words], 40, env=env)
                before, _ = timed(["/bin/bash", ROOT / "bin/bk", *words], 7, env=env)
                check_timed(done.returncode == 0 and expect in done.stdout, p50 <= 6,
                            f"bkclient {words[0]}: p50 {p50:.2f} ms (<=6), bin/bk {before:.1f} ms, {before / p50:.1f}x")
            done = run([client, "act", "tap", "add"], env=env)
            check(done.returncode == 0, "bkclient act tap answers in-process")
            done = run([client, "inspect", "nope"], env=env)
            check(done.returncode == 1 and "nothing on screen" in done.stderr, "bkclient keeps bk's errors and exit codes")
            done = run([client, "recipe", "show", "zzz"], env=env)
            check(done.returncode == 1 and "did you mean" in done.stderr, "bkclient recipe answers in-process")
        finally:
            run([client, "__quit__"], env=env)


def mcp(tmp):
    with DevApp(tmp / "mcp") as app:
        env = dict(ENV, BK_DEV_DIR=str(app.state))

        def call(i, name, **arguments):
            return {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": arguments}}

        requests = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            call(3, "bk_observe"), call(4, "bk_observe", delta=True), call(5, "bk_act", verb="tap", target="add"),
            call(6, "bk_lookup", kind="api", q="p.virtual_list"), call(7, "bk_act", verb="shake", target="add"),
            {"jsonrpc": "2.0", "id": 8, "method": "resources/read", "params": {"uri": "bloodkit://api/index"}},
            {"jsonrpc": "2.0", "id": 9, "method": "server/discover",
             "params": {"_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28"}}},
        ]
        done = run(["/bin/bash", ROOT / "bin/bk", "mcp"], env=env, input="".join(json.dumps(r) + "\n" for r in requests))
    answers = {m["id"]: m for m in map(json.loads, done.stdout.splitlines())}
    tools = answers[2]["result"]["tools"]
    size = len(json.dumps(tools, separators=(",", ":")).encode())
    check(len(tools) == 5 and size <= 1600, f"bk mcp tools/list: {len(tools)} tools, {size} bytes (<=1600)")
    text = {i: a["result"]["content"][0]["text"] for i, a in answers.items() if "content" in a.get("result", {})}
    check("[ref=n1]" in text[3] and text[4] == "unchanged", "bk_observe outlines, and a delta says 'unchanged'")
    check(text[5] == "ok frames=2 active=0", f"bk_act only acknowledges: {text[5]!r}")
    check("Page.virtual_list" in text[6], "bk_lookup returns the signature")
    check("error" in answers[7] and "structuredContent" not in done.stdout, "bad arguments are refused; no structuredContent")
    check(answers[8]["result"]["contents"][0]["text"] != "" and answers[9]["result"]["resultType"] == "complete",
          "resources and the stateless 2026-07-28 revision answer")


def accent(tmp):
    cache = tmp / "actool"
    env = dict(ENV, BK_ACTOOL_CACHE=str(cache))
    for platform, minimum in (("iphonesimulator", "17.4"), ("macosx", "14.0")):
        digests, spent, cold = set(), [], 0.0
        for i in range(10):
            folder = tmp / f"accent-{platform}-{i}"
            folder.mkdir()
            (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleName": "T"}))
            start = time.perf_counter()
            done = run([SCRIPTS / "accent-color.sh", "3366FF,99BBFF", platform, minimum, folder, folder / "Info.plist"], env=env)
            millis = (time.perf_counter() - start) * 1000
            if done.returncode:
                return check(False, f"accent-color.sh {platform}: {done.stderr[-300:]}")
            if i:
                spent.append(millis)
            else:
                cold = millis
            digests.add(hashlib.sha256((folder / "Assets.car").read_bytes() + (folder / "Info.plist").read_bytes()).hexdigest())
        p50 = statistics.median(spent)
        check_timed(len(digests) == 1, p50 <= 20,
                    f"accent-color.sh {platform}: warm p50 {p50:.1f} ms (<=20), cold {cold:.0f} ms, "
                    f"Assets.car and Info.plist byte-identical: {len(digests) == 1}")


def diag(tmp):
    done = run([sys.executable, "-B", SCRIPTS / "test-bk-diag.py"])
    line = next((x for x in done.stdout.splitlines() if x.startswith("diag: ") and "top-1" in x), "no summary")
    check(done.returncode == 0 and "0 corrupted" in line, "test-bk-diag.py: " + line)


def png(path, colour):
    def chunk(tag, body):
        return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag + body))

    row = b"\0" + bytes(1024 * {2: 3, 6: 4}[colour])
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1024, 1024, 8, colour, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(row * 1024, 1)) + chunk(b"IEND", b""))


def small_app(folder, settings=None, files=None):
    (folder / "app/src").mkdir(parents=True)
    (folder / "workspace.blood").write_text('Workspace {\n    toolchain: "0.0.25"\n    members: ["app"]\n}\n')
    (folder / "app/package.blood").write_text('Package { name: "app" }\n')
    (folder / "app/src/state.blood").write_text("namespace app\n")
    (folder / "bk.json").write_text(json.dumps(dict(app="app", name="App", bundle_id="x.y.app", **(settings or {}))))
    for name, text in (files or {}).items():
        (folder / name).parent.mkdir(parents=True, exist_ok=True)
        (folder / name).write_text(text)
    return folder


def store(tmp):
    bare = {"PATH": "/usr/bin:/bin", "HOME": os.environ["HOME"]}
    command = ["/usr/bin/python3", "-B", SCRIPTS / "store_audit.py", "--json", "--root", ROOT, "--app", "examples/rows100k"]
    assert shutil.which("blood", path=bare["PATH"]) is None
    p50, done = timed(command, 7, env=bare)
    check_timed(done.returncode == 0, p50 <= 120,
                f"bk audit --store examples/rows100k without blood: p50 {p50:.1f} ms (<=120), "
                f"exit {done.returncode}, engine {json.loads(done.stdout)['millis']} ms")
    secret = "sk-" + "proj4bT9qLm2Xz7Kd0Vw3Rn8Ya5Hc1Ef6Gj"
    manifest = plistlib.dumps({"NSPrivacyAccessedAPITypes": [{
        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
        "NSPrivacyAccessedAPITypeReasons": ["XXXX.9"]}]}).decode()
    alpha = small_app(tmp / "alpha", {"ios": {"icon": "Icon.png"}})
    png(alpha / "Icon.png", 6)
    planted = (
        ("alpha PNG icon", alpha, "store/itms-90717"),
        ("missing NSCameraUsageDescription",
         small_app(tmp / "camera", files={"app/src/cam.m": "AVCaptureSession *s;\n"}), "store/itms-90683"),
        ("invalid privacy reason",
         small_app(tmp / "privacy", {"ios": {"privacy_manifest": "P.xcprivacy"}}, {"P.xcprivacy": manifest}),
         "store/itms-91055"),
        ("hardcoded sk- secret",
         small_app(tmp / "secret", files={"app/src/key.blood": f'fn key() -> str {{ "{secret}" }}\n'}),
         "store/secret-hardcoded"),
    )
    for label, folder, rule in planted:
        done = run(["/usr/bin/python3", "-B", SCRIPTS / "store_audit.py", "--json", "--root", folder], env=bare)
        rules = [f["rule"] for f in json.loads(done.stdout)["findings"] if f["severity"] == "error"]
        check(done.returncode == 1 and rule in rules and secret[3:] not in done.stdout,
              f"store audit catches the {label}: exit {done.returncode}, {rule}")
    fixed = small_app(tmp / "fixed", {"ios": {"info_plist": {
        "NSCameraUsageDescription": "Take a photo for the cover of your note."}}},
        {"app/src/cam.m": "AVCaptureSession *s;\n"})
    done = run(["/usr/bin/python3", "-B", SCRIPTS / "store_audit.py", "--root", fixed], env=bare)
    check(done.returncode == 0, "ios.info_plist in bk.json fixes ITMS-90683")
    # The findings print non-ASCII punctuation; an ASCII locale must not turn that into a crash (exit 1).
    bundle = tmp / "ascii" / "A.app"
    bundle.mkdir(parents=True)
    (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleName": "A"}))
    done = run([ROOT / "bin" / "bk", "audit", "--store", "--app", "examples/rows100k", "--bundle", bundle],
               env={**bare, "LC_ALL": "en_US.US-ASCII"})
    check("Traceback" not in done.stderr and "store audit:" in done.stdout,
          f"bk audit --store reports under an ASCII locale: exit {done.returncode}")


def plan(tmp):
    import copy
    folder = tmp / "plan"
    folder.mkdir()
    spec = folder / "ui_spec.json"
    spec.write_text(json.dumps(PODCAST, indent=1))
    command = ["/usr/bin/python3", "-B", SCRIPTS / "bk_plan.py", "check", spec, "--json", "--strict"]
    cold, done = timed(command, 15)
    python, _ = timed(["/usr/bin/python3", "-c", "pass"], 15)
    check(done.returncode == 0, f"bk plan check --strict passes the podcast plan: {done.stdout[:200] if done.returncode else 'ok'}")
    client = tmp / "planclient"
    run(["cc", "-O2", SCRIPTS / "bkclient.c", "-o", client]).check_returncode()
    env = dict(ENV, BKD_SOCK=str(tmp / "plan.sock"), BK_BKD_SCRIPT=str(SCRIPTS / "bkd.py"))
    try:
        warm, served = timed([client, "plan", "check", spec, "--json"], 30, env=env)
    finally:
        run([client, "__quit__"], env=env)
    check_timed(served.returncode == 0, warm <= 30, f"bkclient plan check --json: p50 {warm:.2f} ms (<=30)")
    # A fresh interpreter takes most of 30 ms by itself on this class of Mac, so a cold miss is told, not failed.
    note(cold <= 30, f"cold `python3 bk_plan.py check --json`: p50 {cold:.1f} ms (<=30); bare python3 alone {python:.1f} ms")

    def broken(change):
        data = copy.deepcopy(PODCAST)
        change(data)
        return json.dumps(data, indent=1)

    cases = {
        "plan/parse": "{ nope",
        "plan/schema-version": broken(lambda d: d.update(schema=2)),
        "plan/unknown-key": broken(lambda d: d["destinations"][0].update(width=300)),
        "plan/id-duplicate": broken(lambda d: d["destinations"][1].update(id="shows")),
        "plan/ref-entity": broken(lambda d: d["destinations"][0]["content"].update(entity="Nope")),
        "plan/empty-missing": broken(lambda d: d["destinations"][0].pop("empty")),
        "plan/undo-missing": broken(lambda d: d["data_entities"][0]["mutations"][0].pop("undo")),
        "plan/ios-nav-missing": broken(lambda d: d["app"].pop("nav_path")),
        "plan/sheet-cancel": broken(lambda d: d["sheets"][0].pop("cancel_msg")),
        "plan/storage-effects": broken(lambda d: d["effects"].pop(1)),
    }
    caught = []
    for code, text in cases.items():
        spec.write_text(text)
        done = run(["/usr/bin/python3", "-B", SCRIPTS / "bk_plan.py", "check", spec, "--json"])
        if done.returncode and any(x["code"] == code and x["severity"] == "error"
                                   for x in json.loads(done.stdout)["diagnostics"]):
            caught.append(code)
    check(len(caught) == len(cases), f"broken plans caught: {len(caught)}/{len(cases)}"
          + "".join(f" missed {c}" for c in cases if c not in caught))
    done = run(["/bin/bash", ROOT / "bin/bk", "plan", "check"], cwd=ROOT)
    check(done.returncode == 0 and not done.stdout, "no ui_spec.json is silent and passes")


def verify(tmp):
    import bk_verify
    work = tmp / "vendor-app"
    (work / "vendor/bloodkit/src").mkdir(parents=True)
    (work / "workspace.blood").write_text('Workspace {\n    toolchain: "0.0.25"\n}\n')
    source = work / "vendor/bloodkit/src/ui.blood"
    source.write_text("namespace bloodkit\n")
    first = bk_verify.collect_stage_inputs(work, ".", "type", "fast")
    source.write_text("namespace bloodkit\npub fn changed() {}\n")
    second = bk_verify.collect_stage_inputs(work, ".", "type", "fast")
    check(first != second, f"a vendored BloodKit edit changes the stage key: {first[:8]} != {second[:8]}")

    spec = importlib.util.spec_from_file_location("diag_test", SCRIPTS / "test-bk-diag.py")
    diag_test = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(diag_test)
    probe = tmp / "verify-app"
    diag_test.make_workspace(probe, "0.0.25")
    (probe / "probe/src/state.blood").write_text(diag_test.HEAD + '''
pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.page("rows", "Rows") { p => p.virtual_list("rows", 1u64) { r => r.heading("x") } }
}
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {}
''')
    env = dict(ENV, BK_VERIFY_WORKSPACE=str(probe))
    done = run(["/usr/bin/python3", "-B", SCRIPTS / "bk_verify.py", "--json", "--stage", "type", "--app", "probe",
                "--budget-ms", "120000"], cwd=probe, env=env)
    report = json.loads((probe / "build/.verify/last.json").read_text())
    finding = next(iter(report["findings"]), {})
    check(done.returncode == 3 and "title" in finding.get("fix", "") and finding.get("data", {}).get("edits"),
          f"bk verify findings carry the fix: {finding.get('fix', done.stdout)[:80]!r}")
    check(str(probe) not in done.stdout + json.dumps(report["findings"]) and len(done.stdout.encode()) <= 1801,
          f"no absolute paths; verdict {len(done.stdout.encode())} bytes")


def files_in(folder):
    return {str(p.relative_to(folder)): p.stat() for p in folder.rglob("*") if p.is_file()} if folder.exists() else {}


def trace(tmp):
    ledger = tmp / "ledger"
    base = dict(ENV, BK_TRACE_DX_DIR=str(ledger))
    bk = ["/bin/bash", ROOT / "bin/bk"]

    def work(env):
        run(bk + ["recipe", "list", "qqqqzz"], env=env)
        run(bk + ["api", "show", "p.nothing_here"], env=env)
        run(bk + ["lint", "--app", "examples/rows100k"], env=env)

    work(base)
    check(not ledger.exists(), "trace-dx is off by default: nothing written")
    work(dict(base, DO_NOT_TRACK="1", BK_TRACE_DX="1"))
    check(not ledger.exists(), "DO_NOT_TRACK=1 wins over BK_TRACE_DX=1: 0 bytes written")
    refused = run(bk + ["trace-dx", "on"], env=dict(base, DO_NOT_TRACK="1"))
    check(refused.returncode == 1 and not ledger.exists(), "`trace-dx on` refuses under DO_NOT_TRACK")

    plain = run(bk + ["recipe", "list", "qqqqzz"], env=base)
    run(bk + ["trace-dx", "on", "--capture-queries"], env=base).check_returncode()
    traced = run(bk + ["recipe", "list", "qqqqzz"], env=base)
    check((plain.returncode, plain.stdout, plain.stderr) == (traced.returncode, traced.stdout, traced.stderr),
          "tracing leaves the command's output and exit code alone")
    modes = {ledger.stat().st_mode & 0o777} | {s.st_mode & 0o777 for s in files_in(ledger).values()}
    check(modes == {0o700, 0o600}, f"folder 0700, files 0600: {sorted(oct(m) for m in modes)}")

    finding = {"stage": "blood.check", "code": "dot_call", "message": "no method `.heading` on `bloodkit.Row<Msg>`",
               "receiver": {"owner": "Row"}, "suggestions": [{"member": "title", "applicability": "machine"}],
               "file": str(ROOT / "examples/rows100k/src/draw.blood"), "line": 3}
    script = ("import sys, json; sys.path.insert(0, sys.argv[1]); import trace_dx; "
              "trace_dx.command('check', [json.loads(sys.argv[2])], False); trace_dx.command('check', [], True); "
              "trace_dx.lookup('recipe', 'list', 'unsaved changes guard', False); "
              "trace_dx.lookup('recipe', 'show', 'sheet-form', True, 'sheet-form')")
    for session in "abc":
        run([sys.executable, "-B", "-c", script, SCRIPTS, json.dumps(finding)],
            env=dict(base, BK_TRACE_SESSION=session)).check_returncode()
    out = tmp / "dx"
    done = run(bk + ["dx-report", "--json", "--write-regressions", out], env=base)
    report = json.loads(done.stdout)
    top = next((r for r in report["top"] if r["key"] == "diag:dot_call:Row.heading->title"), {})
    check(top.get("sessions") == 3 and top.get("unresolved") == 0 and report["chain_broken"] == 0,
          f"dx-report ranks the wrong method: impact {top.get('impact')}, 3 sessions, hash chain intact")
    cases = json.loads((out / "dx-cases.json").read_text())
    queries = json.loads((out / "dx-queries.json").read_text())
    check(queries == [{"query": "unsaved changes guard", "expected": "sheet-form"}], f"recipe regression: {queries}")

    spec = importlib.util.spec_from_file_location("diag_test", SCRIPTS / "test-bk-diag.py")
    diag_test = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(diag_test)
    probe = tmp / "dx-probe"
    diag_test.make_workspace(probe, "0.0.25")
    os.environ["PATH"] = ENV["PATH"]
    passed = []
    for case in cases:
        name, source, predicate = diag_test.dx_case(case)
        items = diag_test.run_check(probe, source)
        passed.append(bool(items) and predicate(items[0]))
    check(bool(cases) and all(passed), f"--write-regressions cases compile and pass: {sum(passed)}/{len(cases)}")

    anonymous = tmp / "anonymous.jsonl"
    run(bk + ["trace-dx", "export", "--anonymized", anonymous], env=base).check_returncode()
    text = anonymous.read_text()
    check(text and '"q"' not in text and str(ROOT) not in text and "unsaved" not in text,
          "the anonymized export has no search text and no paths")
    run(bk + ["trace-dx", "off"], env=base).check_returncode()
    before = {k: (s.st_size, s.st_mtime_ns) for k, s in files_in(ledger).items()}
    work(base)
    check(before == {k: (s.st_size, s.st_mtime_ns) for k, s in files_in(ledger).items()}, "off again: nothing changes")


def settings(tmp):
    good = small_app(tmp / "plist", {"documents": [{"name": "Note", "uti": "x.y.app.note", "extensions": ["bknote"],
                                                    "conforms_to": ["public.json"]}],
                                     "ios": {"files_app": True, "info_plist": {"NSCameraUsageDescription": "Scan a page."}}})
    plist = tmp / "Info.plist"
    plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "x.y.app"}))
    done = run([sys.executable, "-B", SCRIPTS / "bk_app.py", "plist", good, "ios", good / "app", plist])
    data = plistlib.loads(plist.read_bytes())
    check(done.returncode == 0 and data.get("NSCameraUsageDescription") and data.get("UIFileSharingEnabled")
          and data.get("CFBundleDocumentTypes") and data.get("UTExportedTypeDeclarations"),
          "bk.json info_plist, files_app and documents reach the Info.plist" + done.stderr[-200:])
    for label, extra in (("exporting a public.* type", {"documents": [{"name": "N", "uti": "public.note",
                                                                       "extensions": ["n"]}]}),
                         ("overriding CFBundleIdentifier", {"ios": {"info_plist": {"CFBundleIdentifier": "a.b"}}})):
        bad = small_app(tmp / f"bad-{label.split()[0]}", extra)
        done = run([sys.executable, "-B", SCRIPTS / "bk_app.py", "plist", bad, "ios", bad / "app", plist])
        check(done.returncode != 0, f"bk.json refuses {label}")


PARTS = dict(daemon=daemon, mcp=mcp, accent=accent, diag=diag, store=store, plan=plan, verify=verify, trace=trace,
             settings=settings)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--only", help="comma-separated: " + ",".join(PARTS))
    args = parser.parse_args()
    started = time.monotonic()
    print(f"load average {os.getloadavg()[0]:.1f} on {os.cpu_count()} cores")
    # Short, because a socket path has 104 bytes.
    tmp = Path(tempfile.mkdtemp(prefix="bkr3_", dir="/tmp")).resolve()
    try:
        for name in args.only.split(",") if args.only else PARTS:
            print(f"== {name}", flush=True)
            try:
                (tmp / name).mkdir()
                PARTS[name](tmp / name)
            except Exception as error:  # noqa: BLE001 - one broken part must not hide the others
                check(False, f"{name} crashed: {type(error).__name__}: {error}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"{'FAILED: ' + str(len(FAILED)) if FAILED else 'all checks passed'}"
          f"{f', {len(MISSED)} timing target(s) missed' if MISSED else ''} in {time.monotonic() - started:.1f} s")
    return 1 if FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
