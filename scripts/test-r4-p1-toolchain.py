#!/usr/bin/env python3
"""R4 end-to-end release, verification, upgrade and cold-cache acceptance gates."""
import base64
import fcntl
import gzip
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from unittest.mock import patch

sys.dont_write_bytecode = True
import bk_lint
import bk_ship
import bk_vendor
import bk_verify
import bk_warmup
import grade_app

ROOT = Path(__file__).resolve().parents[1]
BK = ROOT / "bin/bk"
CI = bool(os.getenv("CI"))
ENV = dict(os.environ, BK_BACKGROUND="1", BK_SIGN_ADHOC="1", DO_NOT_TRACK="1", PYTHONDONTWRITEBYTECODE="1")


def run(cwd, *args, code=0, **overrides):
    proc = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=1500, env=dict(ENV, **overrides))
    assert proc.returncode == code, (args, proc.returncode, proc.stderr[-800:], proc.stdout[-2000:])
    return proc


def bk(root, *args, **kwargs):
    out = run(root, "./bin/bk", *args, "--json", **kwargs).stdout
    if "--brief" in args or args[0] == "verify" and "--plan" not in args:
        assert len(out.encode()) <= 1800
    return json.loads(out)


def test_verify(app):
    tiers = ["lint", "type", "vm", "audit"]
    # Four cold tiers can outlast the default 20 s on a shared runner.
    result = bk(app, "verify", *(("--budget-ms", "120000") if CI else ()))
    assert [s["name"] for s in result["stages"] if s["ok"] and not s.get("skipped")] == tiers
    assert "ios-sim" in bk(app, "verify", "--full", "--plan")["tiers"]
    assert bk(app, "verify", "--ios-sim", "--plan")["tiers"] == tiers + ["ios-sim"]
    run(app, "git", "init", "-q")
    run(app, "git", "add", ".")
    run(app, "git", "-c", "user.name=copey02", "-c", "user.email=28310613+copey02@users.noreply.github.com",
        "-c", "commit.gpgsign=false", "commit", "-qm", "Record clean starter")
    assert bk(app, "verify", "--plan")["tiers"] == tiers
    source = app / "smoke/src/draw.blood"
    saved = source.read_text()
    source.write_text(saved.replace("app.title(APP_TITLE)", 'app.title(APP_TITLE)\n    app.inputs.clicked_id = "add"'))
    assert bk(app, "verify", "--stage", "lint", "--allow-warnings")["ok"]
    result = bk(app, "verify", code=1)
    assert result["findings"][0]["rule"] == "bk/internal-inputs-in-draw"
    assert all(s["ok"] is None and "skipped" in s for s in result["stages"][1:])
    source.write_text(saved)
    for _ in range(2):
        stage = bk(app, "verify", "--stage", "live")["stages"][0]
        assert stage.get("skipped") and stage["ok"] is None and "cache" not in stage
    calls = []
    def vm(cmd, *_):
        calls.append(cmd[2])
        return 0, json.dumps(dict(ok=True, refused=int(cmd[2] == "second"))), 1, False
    with patch.object(bk_verify, "run_command", vm):
        plan = dict(selected=dict(packages=["first", "second", "third"]))
        result = bk_verify.stage_vm(app, plan, None, {}, time.monotonic()+5, app)
        assert result[0] == "fail" and calls == plan["selected"]["packages"]
    code = 'fn page_draw() { f.emitted.push(.Add); app.inputs.foo; r.icon("chevron.left") }'
    codes = {d["code"] for d in bk_lint.scan("fixture", code, bk_lint.tokenize(code), set(), None)}
    assert {"bk/draw-emitted-push", "bk/internal-inputs-in-draw", "bk/raw-directional-symbol"} <= codes
    print("PASS four tiers on non-git + clean git app, warnings, skips, refused VM and all packages", flush=True)


def test_audit(app):
    times = []
    for _ in range(3):
        start = time.monotonic()
        result = bk(ROOT, "audit", "--app", app)
        times.append(time.monotonic() - start)
        assert result["engine"] == "vm" and all(result[k] > 0 for k in ("frames", "controls", "texts")), result
    print("VM audit", result, "seconds", [round(t, 3) for t in times], flush=True)
    assert max(times[1:]) < (5 if CI else 1.5)
    if "fn ui_audit_app_vm_ex" in (app / "vendor/bloodkit/src/ui_audit.blood").read_text():
        assert bk(app, "audit", "--stress")["frames"] > 0
    else:
        assert "ui_audit_app_vm_ex" in run(app, "./bin/bk", "audit", "--stress", code=2).stderr


def test_upgrade(tmp, app):
    sdk = tmp / "release"
    sdk.mkdir()
    for folder in ("scripts", "docs", "bloodkit", "recipes", "bin"):
        shutil.copytree(ROOT / folder, sdk / folder, ignore=shutil.ignore_patterns(".build", "__pycache__", ".blood"))
    for name in ("LICENSE", "THIRD-PARTY-NOTICES.md", "AGENTS.md", "VERSION"):
        shutil.copy2(ROOT / name, sdk / name)
    rel = "scripts/bk_lint.py"
    local, upstream = app / rel, sdk / rel
    local.write_text(local.read_text() + "\n# local extension\n")
    upstream.write_text("# upstream change\n" + upstream.read_text())
    args = ["upgrade", "--from", sdk]
    result = bk(app, *args, "--dry-run")
    assert rel in result["merged"] and not local.read_text().startswith("# upstream")
    assert bk(app, *args)["ok"]
    assert local.read_text().startswith("# upstream") and local.read_text().endswith("# local extension\n")
    manifest = app / bk_vendor.MANIFEST
    assert bk_vendor.digest(upstream.read_bytes()) + "  " + rel in manifest.read_text()
    saved = manifest.read_bytes(), local.read_bytes(), (app / "bin/bk").read_bytes()
    upstream.write_text("# another update\n" + upstream.read_text())
    (sdk / "bin/bk").write_text('#!/bin/bash\necho \'{"ok":false,"diagnostics":["broken"]}\'\nexit 1\n')
    assert bk(app, *args, code=3)["rolled_back"]
    assert saved == (manifest.read_bytes(), local.read_bytes(), (app / "bin/bk").read_bytes())
    print("PASS diff3, upstream baseline, dry run and check rollback", flush=True)


def test_ship(app):
    script = app / "scripts/store_audit.py"
    original = script.read_bytes()
    script.write_text("raise SystemExit(2)\n")
    for missing in (False, True):
        if missing:
            script.unlink()
        proc = run(app, "./scripts/archive-ios.sh", "--app", "smoke", code=2)
        assert "audit" in proc.stderr
    script.write_bytes(original)
    assert not bk(app, "audit", "--store", "--platform", "mac")["summary"]["errors"]
    assert bk(app, "audit", "--store", "--platform", "mac", "--distribution", "app-store", code=1)["summary"]["errors"]
    assert "UDZO" in str(bk(app, "ship", "mac", "--dry-run", code=1)["steps"])
    assert bk(app, "ship", "ios", "--team", "ABCDE12345", "--dry-run")["ok"]
    assert not (app / "dist").exists()
    for status in ("Invalid", "Rejected", "accepted", None):
        try:
            bk_ship.accepted(json.dumps({"status": status}))
        except ValueError:
            continue
        raise AssertionError(status)
    bk_ship.accepted('{"status":"Accepted"}')
    print("PASS missing/failed store gate, distribution checks, dry runs and strict notarization", flush=True)


def test_warmup(tmp, app):
    helper = (ROOT / "scripts/bk_host_cache.py").read_bytes()
    for platform in ("mac", "ios"):
        script = (ROOT / f"scripts/build-{platform}.sh").read_text()
        data = re.search(r"<<'BK_HOST_CACHE_B64'.*?\n(.*?)\nBK_HOST_CACHE_B64", script, re.S)[1]
        assert gzip.decompress(base64.b64decode(data)) == helper
        assert hashlib.sha256(helper).hexdigest()[:12] in script
    locked = tmp / "locked"
    locked.mkdir(mode=0o500)
    result = bk(app, "doctor", code=1, BK_HOST_CACHE_ROOT=str(locked))
    assert any(c["id"] == "cache.root" and c["status"] == "fail" for c in result["checks"])
    proc = run(app, "./bin/bk", "build", "mac", code=1, BK_HOST_CACHE_ROOT=str(locked))
    assert "BK_HOST_CACHE_ROOT" in proc.stderr, proc.stderr
    locked.chmod(0o700)
    cache = tmp / "hosts"
    ENV.update(BK_HOST_CACHE_ROOT=str(cache), BKD_SOCK=str(tmp / "test.sock"))
    # Shared CI runners can take >4 minutes booting a cold simulator while compiling hosts.
    if CI:
        ENV["BK_WARMUP_NO_SIM"] = "1"
    for i, limit in enumerate((300, 10) if CI else (8, 1.5)):
        start = time.monotonic()
        report = bk(app, "warmup")
        elapsed = time.monotonic() - start
        hosts = [s["cache"] for s in report["steps"] if s["id"].startswith("host.")]
        print("warmup", round(elapsed, 3), hosts, flush=True)
        assert report["ok"] and elapsed < limit and hosts == ["hit" if i else "built"] * 2, report
    with bk_warmup.LOCK.open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert bk(app, "warmup", code=75)["busy"]
    assert bk(app, "doctor", "--fix", "--offline")["ok"]
    client = cache / "bin/bkclient"
    assert Path(ENV["BKD_SOCK"] + ".pid").exists()
    run(app, client, "__quit__")
    with socket.socket(socket.AF_UNIX) as server:
        wedged = str(tmp / "wedged.sock")
        server.bind(wedged)
        server.listen(1)
        run(app, client, "version", code=124, BKD_SOCK=wedged, BK_CLIENT_TIMEOUT_MS="80")
    run(app, client, "version", code=125, BKD_SOCK=str(tmp / "missing.sock"), BK_BKD_SCRIPT="/missing")
    del ENV["BKD_SOCK"]
    config = app / "bk.json"
    saved = config.read_text()
    config.write_text(json.dumps(dict(json.loads(saved), mac=dict(version="2.3.4", build="42",
                                      category="public.app-category.productivity"))))
    for platform in ("mac", "ios"):
        trace = tmp / (platform + ".trace")
        run(app, "./bin/bk", "build", platform, BK_HOST_CACHE_TRACE=str(trace))
        lines = trace.read_text().splitlines()
        compiles = [line for line in lines if line.startswith("real-compile") or
                    line.startswith("exec") and (" -c " in line or " -E " in line)]
        hits = sum(line.startswith("hit") for line in lines)
        assert not compiles and hits, (platform, lines[:4])
        print(platform, "real host compiles", len(compiles), "hits", hits, flush=True)
    info = plistlib.loads((app / "build/Smoke.app/Contents/Info.plist").read_bytes())
    assert info["CFBundleVersion"] == "42" and info["CFBundleShortVersionString"] == "2.3.4"
    assert info["LSApplicationCategoryType"] == "public.app-category.productivity"
    config.write_text(saved)


def main():
    with tempfile.TemporaryDirectory(prefix="bk_r4_", dir="/tmp") as folder:
        tmp = Path(folder).resolve()
        # Keep the benchmark database separate from simultaneous repository builds.
        ENV["BLOOD_CACHE_DIR"] = str(tmp / "blood-cache")
        app = tmp / "starter"
        run(ROOT, BK, "new", "Smoke", "com.example.smoke", app)
        assert all((app / "scripts" / name).is_file() for name in bk_vendor.SCRIPTS)
        assert ".Clock, .Scheduler" in (app / "smoke/package.blood").read_text()
        assert "--app examples/rows100k" not in (app / "AGENTS.md").read_text()
        run(app, "shasum", "-a", "256", "-c", bk_vendor.MANIFEST)
        test_audit(app)
        test_verify(app)
        test_ship(app)
        test_warmup(tmp, app)
        test_upgrade(tmp, app)
        card = json.loads(run(ROOT, sys.executable, "scripts/grade_app.py", "--self-test", "--json").stdout)
        assert card["stable_digest"] == card["repeat_digest"] and card["swiftui_rejected"]
        assert card["ok"] and card["NCS"] >= 90 and not card["catalyst"] and not card["swiftui_linked"]
        brief = json.dumps(grade_app.brief(card), separators=(",", ":")).encode()
        assert len(brief) + 1 <= 1800
        print("brief bytes", len(brief) + 1)
        print("stable digest", card["stable_digest"], "NCS", card["NCS"], card["layers"]["L5"])
        print("R4-P1 PASS")


if __name__ == "__main__":
    main()
