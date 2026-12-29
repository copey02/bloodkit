#!/usr/bin/env python3
"""End-to-end proof for `bk verify --json`: size cap, T0 speed, cache hit, busy 75, timeout 124."""
import fcntl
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
BK = ROOT / "bin/bk"

PKG = '''Package {
    name: "probe"
    caps: [.Env, .Fs, .Stdio]
    deps: [ Dep { name: "bloodkit", allow_ffi: true } ]
    ffi: .Some { value: Ffi { symbols: ["bk_macos_live_tick", "bk_ios_app_*", "bk_app_work"] } }
}
'''

GOOD = '''namespace probe

pub struct Data { pub count: u64 }
pub struct Win { pub selected: bloodkit.SelectionSet }
pub enum Msg { Add }

test "initial count" { assert(init_data().count == 0u64) }

pub fn init_data() -> Data { Data { count: 0u64 } }
pub fn init_win() -> Win { Win { selected: bloodkit.SelectionSet.new() } }

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("Probe")
    app.page("rows", "Rows") { p =>
        p.toolbar_button("add", "Add", "plus", .Plain, .Add)
        p.form { f => f.section("") { s => s.value("Count", "${data.count}"); s.button("more", "Add", .Add) } }
    }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg { .Add => data.count = data.count + 1u64 }
}
'''

BAD_LINT = GOOD.replace('p.toolbar_button("add", "Add", "plus", .Plain, .Add)',
                        'p.toolbar_button("add", "", "plus", .Plain, .Add)')


def make_fixture():
    tmp = Path(tempfile.mkdtemp(prefix="bk_verify_test_"))
    shutil.copytree(ROOT / "bloodkit", tmp / "bloodkit",
                    ignore=shutil.ignore_patterns(".blood", ".DS_Store"))
    (tmp / "probe/src").mkdir(parents=True)
    (tmp / "probe/package.blood").write_text(PKG)
    (tmp / "probe/src/state.blood").write_text(GOOD)
    toolchain = re.search(r'toolchain:\s*"([^"]+)"', (ROOT / "workspace.blood").read_text()).group(1)
    (tmp / "workspace.blood").write_text(
        f'Workspace {{\n    toolchain: "{toolchain}"\n    members: ["probe", "bloodkit"]\n}}\n')
    (tmp / "bk.json").write_text('{"app": "probe", "name": "Probe", "bundle_id": "dev.test.probe"}\n')
    return tmp


def run_verify(tmp, *args, env=None, timeout=30):
    e = dict(os.environ)
    e["PATH"] = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + e.get("PATH", "")
    if env:
        e.update(env)
    started = time.monotonic()
    proc = subprocess.run([str(BK), "verify", "--json", *args], cwd=tmp, env=e,
                          capture_output=True, text=True, timeout=timeout)
    elapsed = time.monotonic() - started
    data = proc.stdout.encode()
    try:
        report = json.loads(proc.stdout)
    except ValueError:
        raise AssertionError(f"verify did not emit JSON (rc={proc.returncode}): {proc.stdout[:500]!r} {proc.stderr[:500]!r}")
    return proc, report, elapsed, data


def tokens_upper_bound(data):
    return len(data) // 4 + 1


def main():
    tmp = make_fixture()
    try:
        # Warm the project's compiler store, as any normal build/test cycle has.
        warm_env = dict(os.environ)
        warm_env["PATH"] = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + warm_env.get("PATH", "")
        subprocess.run(["blood", "check", "--all-errors", "probe"], cwd=tmp, capture_output=True, env=warm_env)
        # 1. T0 lint fail is fast, structured, and small.
        (tmp / "probe/src/state.blood").write_text(BAD_LINT)
        proc, report, elapsed, data = run_verify(tmp, "--stage", "lint", "--strict", "--no-cache")
        assert proc.returncode == 1, (proc.returncode, proc.stdout, proc.stderr)
        assert report["ok"] is False and report["status"] == "failed" and report["tier"] == "lint"
        assert report["exit"] == 1 and report["stages"][0]["name"] == "lint" and report["stages"][0]["ok"] is False
        assert report["findings"] and any(f["rule"] == "bk/missing-ax-label" for f in report["findings"])
        assert len(data) <= 1800, f"verdict {len(data)} bytes > 1800"
        assert tokens_upper_bound(data) <= 500
        print(f"ok   T0 lint fail: exit 1 in {elapsed * 1000:.0f} ms, verdict {len(data)} bytes")
        # Measure on shared runners too, but only enforce wall-clock budgets locally.
        ci = bool(os.environ.get("CI"))
        lint_limit = 0.300
        best = elapsed
        for _ in range(2):
            if best < lint_limit:
                break
            _, report2, elapsed2, data2 = run_verify(tmp, "--stage", "lint", "--strict", "--no-cache")
            best = min(best, elapsed2)
        print(f"     T0 lint fail best-of-3: {best * 1000:.0f} ms")
        if not ci:
            assert best < lint_limit, f"T0 lint fail took {best:.3f}s >= {lint_limit:.3f}s"

        # 2. Fixed pass verdict and cache-hit 0 ms execution.
        (tmp / "probe/src/state.blood").write_text(GOOD)
        proc, report, elapsed, data = run_verify(tmp, "--stage", "lint")
        assert proc.returncode == 0 and report["ok"] is True and report["status"] == "passed"
        assert report["stages"][0]["cache"] == "miss" and len(data) <= 1800
        proc, report, elapsed, data = run_verify(tmp, "--stage", "lint")
        assert proc.returncode == 0 and report["ok"] is True
        stage = report["stages"][0]
        assert stage["cache"] == "hit" and stage["ms"] == 0, stage
        assert len(data) <= 1800 and tokens_upper_bound(data) <= 500
        print(f"ok   cache hit: stage ms=0 cache=hit, wall {elapsed * 1000:.0f} ms, verdict {len(data)} bytes")

        # 3. Default clean workspace verdict and plan shape.
        plan_proc = subprocess.run([str(BK), "verify", "--json", "--plan"], cwd=tmp,
                                   capture_output=True, text=True, check=True)
        plan = json.loads(plan_proc.stdout)
        assert plan["tiers"] == ["lint", "type", "vm", "audit"] and plan["selected"]["app"] == "probe"
        # Four cold tiers can outlast the default 20 s on a shared runner.
        slow = ("--budget-ms", "120000") if ci else ()
        proc, report, elapsed, data = run_verify(tmp, *slow, timeout=150)
        assert proc.returncode == 0 and report["ok"] is True and len(data) <= 1800, report
        assert all(s["ok"] and "skipped" not in s for s in report["stages"]), report
        print(f"ok   fast pass: {len(data)} bytes, stages {[s['name'] for s in report['stages']]}")

        # 4. Held verify lock returns exit 75 with busy status and no hang.
        lock_dir = tmp / "build/.verify/locks"
        lock_dir.mkdir(parents=True, exist_ok=True)
        lock_path = lock_dir / "verify.lock"
        fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o644)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.ftruncate(fd, 0)
        os.write(fd, b"999999 test-holder\n")
        try:
            proc, report, elapsed, data = run_verify(tmp, "--stage", "lint", "--no-cache")
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        assert proc.returncode == 75, (proc.returncode, report)
        assert report["ok"] is False and report["status"] == "busy" and report["exit"] == 75
        assert "lock held by" in report["next"]["hint"] and len(data) <= 1800
        print(f"ok   busy lock: exit 75 in {elapsed * 1000:.0f} ms")

        # 5. Budget timeout returns exit 124 with an incomplete verdict.
        proc, report, elapsed, data = run_verify(tmp, "--stage", "type", "--budget-ms", "1", "--no-cache")
        assert proc.returncode == 124, (proc.returncode, report)
        assert report["ok"] is False and report["status"] == "incomplete" and report["exit"] == 124
        assert "type" in report.get("timed_out", []) and len(data) <= 1800
        if not ci:
            assert elapsed < 2.0, f"timeout took {elapsed:.2f}s"
        assert "--budget-ms 120000" in report["next"]["rerun"]
        print(f"ok   timeout: exit 124 in {elapsed * 1000:.0f} ms")

        # 6. A failed stage is not cached; fixing the file passes.
        (tmp / "probe/src/state.blood").write_text(BAD_LINT)
        proc, report, _, _ = run_verify(tmp, "--stage", "lint", "--strict", "--no-cache")
        assert proc.returncode == 1
        (tmp / "probe/src/state.blood").write_text(GOOD)
        proc, report, _, data = run_verify(tmp, "--stage", "lint", "--strict")
        assert proc.returncode == 0 and report["ok"] is True and len(data) <= 1800
        print("ok   only ok:true stages are cached")

        # 7. Compile error exits 3; unknown stage/usage exits 2 with JSON.
        (tmp / "probe/src/state.blood").write_text(GOOD.replace("data.count = data.count + 1u64", 'data.count = "bad"'))
        proc, report, elapsed, data = run_verify(tmp, "--stage", "type", "--no-cache")
        assert proc.returncode == 3, (proc.returncode, report)
        assert report["ok"] is False and report["status"] == "failed" and report["exit"] == 3
        assert len(data) <= 1800
        print(f"ok   compile error: exit 3 in {elapsed * 1000:.0f} ms")
        proc, report, elapsed, data = run_verify(tmp, "--stage", "nope")
        assert proc.returncode == 2 and report["exit"] == 2 and report["status"] == "error"
        print("ok   usage error: exit 2 with JSON")

        print("verify: all passed")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
