#!/usr/bin/env python3
"""`platforms` in bk.json on a Mac with an older iOS SDK, and bk upgrade that waits for its conflicts.

The iOS SDK is a stand-in: an xcrun first on PATH that says 27.0 and compiles nothing for iOS.
    ./scripts/test-v070-polish.py [platforms|upgrade]
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
from unittest.mock import patch

sys.dont_write_bytecode = True
import bk_upgrade
import bk_vendor
import bk_verify

ROOT = Path(__file__).resolve().parents[1]
STATE = bk_upgrade.STATE
LINT, DOC = "scripts/bk_lint.py", "docs/LOW_LEVEL_API.md"
ENV = dict(os.environ, BK_BACKGROUND="1", DO_NOT_TRACK="1", PYTHONDONTWRITEBYTECODE="1", GIT_CONFIG_COUNT="1",
           GIT_CONFIG_KEY_0="merge.conflictStyle", GIT_CONFIG_VALUE_0="diff3")
XCRUN = """#!/bin/bash
case " $* " in
    *" iphoneos "*|*" iphonesimulator "*)
        echo "$*" >> "$BK_TEST_XCRUN_LOG"
        case " $* " in *" --show-sdk-version "*) echo 27.0; exit 0 ;; esac
        echo "no such SDK" >&2; exit 1 ;;
esac
exec /usr/bin/xcrun "$@"
"""
GOOD = '#!/bin/bash\necho \'{"ok":true,"exit_code":0,"stages":[{"name":"stub","ok":true}],"diagnostics":[]}\'\n'
BAD = '#!/bin/bash\necho \'{"ok":false,"exit_code":1,"stages":[{"name":"stub","ok":false}],"diagnostics":["broken by the test"]}\'\nexit 1\n'


def run(cwd, *args, code=0):
    proc = subprocess.run([str(a) for a in args], cwd=cwd, capture_output=True, text=True, timeout=900, env=ENV)
    assert proc.returncode == code, (args, proc.returncode, proc.stderr[-1500:], proc.stdout[-2500:])
    return proc


def bk(app, *args, code=0):
    return json.loads(run(app, "./bin/bk", *args, "--json", code=code).stdout)


def upgrade(app, *args, code=0):
    """With the script itself, for an app whose bin/bk is a stub."""
    return json.loads(run(app, sys.executable, "-B", "scripts/bk_upgrade.py", *args, "--json", code=code).stdout)


def configure(app, **settings):
    path = app / "bk.json"
    whole = {k: v for k, v in json.loads(path.read_text()).items() if k != "platforms"}
    path.write_text(json.dumps(dict(whole, **settings), indent=2) + "\n")


def files(app):
    """Every file but what is built, with its mode."""
    return {str(p.relative_to(app)): (p.read_bytes(), p.stat().st_mode & 0o777) for p in sorted(app.rglob("*"))
            if p.is_file() and p.relative_to(app).parts[0] not in ("build", ".blood", ".git") and ".blood" not in p.parts}


def ios_calls():
    log = Path(ENV["BK_TEST_XCRUN_LOG"])
    return log.read_text().splitlines() if log.exists() else []


def sdk_copy(tmp):
    sdk = tmp / "release"
    sdk.mkdir()
    for folder in ("scripts", "docs", "bloodkit", "recipes", "bin"):
        shutil.copytree(ROOT / folder, sdk / folder, ignore=shutil.ignore_patterns(".build", "__pycache__", ".blood"))
    for name in ("LICENSE", "THIRD-PARTY-NOTICES.md", "AGENTS.md", "VERSION"):
        shutil.copy2(ROOT / name, sdk / name)
    return sdk


def edit(path, old, new):
    text = path.read_text()
    assert text.count(old) == 1, (path, old, text.count(old))
    path.write_text(text.replace(old, new))


def test_platforms(app):
    saved = (app / "bk.json").read_text()
    ask = [sys.executable, "-B", "scripts/bk_app.py", "platforms", app]
    for value, want in ((None, "macos ios"), (["macos"], "macos"), (["ios"], "ios"), (["ios", "macos"], "macos ios")):
        configure(app, **({} if value is None else {"platforms": value}))
        assert run(app, *ask).stdout.split("\0")[:-1] == want.split(), value
        # It is no setting of a build, so a build must not trip over it
        for platform in ("mac", "ios"):
            assert "--bundle-id" in run(app, sys.executable, "-B", "scripts/bk_ship.py", "_app", "settings", app, platform, app).stdout
    for value in ("macos", [], ["mac"], ["macos", "macos"], ["macos", "watchos"], [1], {"macos": True}, None, [["ios"]]):
        (app / "bk.json").write_text(json.dumps(dict(json.loads(saved), platforms=value)))
        error = run(app, *ask, code=1).stderr
        assert '"platforms" must be a list with "macos", "ios" or both' in error and json.dumps(value) in error, error
    result = bk(app, "check", code=1)
    assert '"platforms" must be' in result["diagnostics"][0]["message"] and not result["ok"], result
    assert '"platforms" must be' in bk(app, "verify", code=2)["next"]["hint"]
    assert '"platforms" must be' in bk(app, "upgrade", "--from", ROOT, "--dry-run", code=2)["error"]
    (app / "bk.json").write_text(saved)
    print("PASS platforms: macos, ios, both and neither; nine wrong values are refused by check, verify and upgrade", flush=True)


def test_check(app):
    configure(app)
    result = bk(app, "check", code=1)
    failed = [s["name"] for s in result["stages"] if not s["ok"]]
    assert failed == ["native code, iphonesimulator", "native code, iphoneos"], result
    assert "needs the iOS 27.1 SDK or newer; found 27.0" in str(result["diagnostics"]) and ios_calls()
    before = ios_calls()
    configure(app, platforms=["macos"])
    result = bk(app, "check")
    skipped = {s["name"]: s["skipped"] for s in result["stages"] if s.get("skipped")}
    assert list(skipped) == failed and set(skipped.values()) == {'"platforms" in bk.json: macos'}, result
    assert result["ok"] and not result["diagnostics"] and len(result["stages"]) == 6 and ios_calls() == before
    text = run(app, "./bin/bk", "check").stdout
    assert 'SKIP  native code, iphoneos ("platforms" in bk.json: macos)' in text and "all 4 passed, 2 skipped." in text, text
    assert ios_calls() == before, "a Mac-only check asked for the iOS SDK"
    print("PASS bk check with the iOS SDK 27.0: both platforms fail, a Mac-only app passes and doesn't ask for it", flush=True)


def test_verify(app):
    args = SimpleNamespace(strict=False, allow_warnings=False)
    plan = dict(changed=["vendor/bloodkit/mac/bloodkit_net.m"], selected=dict(app="smoke", packages=["smoke"]))
    for value, sdks, note in ((["macos"], ["macosx"], "iphonesimulator, iphoneos"), (["ios"], ["iphonesimulator", "iphoneos"], "macosx"),
                              (["macos", "ios"], ["macosx", "iphonesimulator", "iphoneos"], None)):
        configure(app, platforms=value)
        seen = []

        def command(cmd, *_):
            if cmd[0] == "xcrun":
                seen.append(cmd[2])
            return 0, '{"ok": true, "diagnostics": []}', 1, False
        with patch.object(bk_verify, "run_command", command):
            result = bk_verify.stage_type(app, plan, args, {}, time.monotonic() + 5, app)
        assert result[0] == "pass" and seen == sdks and (result[3].endswith(": " + note) if note else result[3] is None), result
    configure(app, platforms=["macos"])
    stage = bk(app, "verify", "--stage", "ios-sim")["stages"][0]
    assert stage["ok"] is None and stage["skipped"] == "platforms in bk.json", stage
    assert bk(app, "verify", "--stage", "lint")["ok"]
    print("PASS bk verify: only the SDKs that the app is for, with a note, and no iOS build of a Mac-only app", flush=True)


def test_real_upgrade(app, sdk):
    """Conflicts, --continue and --abort with the app's own bk and a real check, on the Mac with the old iOS SDK."""
    configure(app, platforms=["macos"])
    first = '"""' + (app / LINT).read_text().split('"""')[1] + '"""'
    edit(app / LINT, first, '"""Mine."""')
    edit(sdk / LINT, first, '"""Theirs."""')
    (sdk / DOC).write_text((sdk / DOC).read_text() + "\nA line from upstream.\n")
    before, calls = files(app), ios_calls()
    result = bk(app, "upgrade", "--from", sdk, "--dry-run", code=1)
    assert result["conflicts"] == [LINT] and files(app) == before and not result.get("paused")

    result = bk(app, "upgrade", "--from", sdk, code=1)
    assert result["paused"] and result["conflicts"] == [LINT] and not result["rolled_back"] and "--continue" in result["next"]
    text = (app / LINT).read_text()
    assert '<<<<<<< local\n"""Mine."""\n=======\n"""Theirs."""\n>>>>>>> upstream\n' in text and "|||||||" not in text, text[:300]
    assert (app / DOC).read_text().endswith("A line from upstream.\n"), "files without a conflict are not merged"
    state = json.loads((app / STATE).read_text())
    assert state["conflicts"] == [LINT] and (app / state["backup"] / "journal.json").is_file() and state["manifest"]
    assert (app / bk_vendor.MANIFEST).read_bytes() == before[bk_vendor.MANIFEST][0], "the manifest is ahead of the app"
    paused = files(app)

    for args in (("--from", sdk), ("--from", sdk, "--dry-run")):  # a second upgrade must not take the first one's backup
        assert "waiting for its conflicts" in bk(app, "upgrade", *args, code=2)["error"]
    human = run(app, "./bin/bk", "upgrade", "--continue", code=1).stderr
    assert "conflict: " + LINT in human and "upgrade --continue" in human and "upgrade --abort" in human, human
    for left in ("<<<<<<< local\n", "=======\n", ">>>>>>> upstream\n"):
        (app / LINT).write_text('"""Mine, and theirs."""\n' + left)
        assert bk(app, "upgrade", "--continue", code=1)["conflicts"] == [LINT], left
    assert (app / STATE).exists()

    # Aborted: every byte and mode as before
    assert bk(app, "upgrade", "--abort")["restored"]
    assert files(app) == before and not (app / STATE).exists() and not (app / state["backup"]).exists()
    assert "no upgrade is waiting" in bk(app, "upgrade", "--abort", code=2)["error"]
    assert "no upgrade is waiting" in bk(app, "upgrade", "--continue", code=2)["error"]

    # Again, and resolved. The first check fails and the upgrade goes on waiting
    assert bk(app, "upgrade", "--from", sdk, code=1)["paused"] and files(app) == paused
    text = text.replace('<<<<<<< local\n"""Mine."""\n=======\n"""Theirs."""\n>>>>>>> upstream\n', '"""Mine, and theirs."""\n')
    (app / LINT).write_text(text)
    draw = app / "smoke/src/draw.blood"
    good = draw.read_text()
    draw.write_text(good + "\npub fn broken() -> u64 { \"no\" }\n")
    result = bk(app, "upgrade", "--continue", code=3)
    assert "bk check failed" in result["error"] and not result["rolled_back"] and "still waiting" in result["next"]
    assert (app / STATE).exists() and (app / LINT).read_text() == text and (app / bk_vendor.MANIFEST).read_bytes() == before[bk_vendor.MANIFEST][0]
    draw.write_text(good)
    result = bk(app, "upgrade", "--continue")
    assert result["ok"] and result["resolved"] == [LINT] and result["skipped"] == ["native code, iphonesimulator", "native code, iphoneos"], result
    assert not (app / STATE).exists() and not (app / state["backup"]).exists() and ios_calls() == calls
    manifest = (app / bk_vendor.MANIFEST).read_text()
    assert "keep-local" not in manifest and bk_vendor.digest((sdk / LINT).read_bytes()) + "  " + LINT in manifest
    assert (app / LINT).read_text() == text

    # Not pinned: the next upgrade merges the resolved file, and both changes stay
    (sdk / LINT).write_text((sdk / LINT).read_text() + "\n# a later change\n")
    result = bk(app, "upgrade", "--from", sdk)
    assert result["merged"] == [LINT] and not result["conflicts"], result
    assert (app / LINT).read_text() == text + "\n# a later change\n"
    print("PASS upgrade: markers, refused --continue, --abort byte for byte, a failed check that waits, --continue without a pin, and a later merge", flush=True)


def test_tools_in_conflict(app, sdk):
    """Conflicts in what the upgrade itself runs on, with a check that is a stub."""
    tool, own = "scripts/bk_vendor.py", "bin/bk"
    first = '"""Canonical inputs and upstream byte hashes for standalone BloodKit apps."""'
    edit(app / tool, first, '"""Mine."""')
    edit(sdk / tool, first, '"""Theirs."""')
    before = files(app)
    assert bk(app, "upgrade", "--from", sdk, code=1)["conflicts"] == [tool]
    run(app, sys.executable, "-B", tool, app, code=1)  # broken by its markers
    assert bk(app, "upgrade", "--continue", code=1)["conflicts"] == [tool]
    assert bk(app, "upgrade", "--abort")["restored"] and files(app) == before
    (app / own).write_text((app / own).read_text().replace("# One front door", "# My front door", 1))
    edit(sdk / own, "# One front door", "# Their front door")
    before = files(app)
    result = bk(app, "upgrade", "--from", sdk, code=1)
    assert result["conflicts"] == [own, tool] and "/usr/bin/python3 -B " in result["next"], result
    assert "./bin/bk" not in result["next"]
    direct = ["/usr/bin/python3", "-B", bk_upgrade.BACKUP + "/tools/bk_upgrade.py"]
    assert json.loads(run(app, *direct, "--continue", "--json", code=1).stdout)["conflicts"] == [own, tool]
    assert json.loads(run(app, *direct, "--abort", "--json").stdout)["restored"] and files(app) == before
    print("PASS conflicts in bin/bk and in the upgrade's own modules can be continued and aborted", flush=True)


def test_choices(app, sdk):
    """--keep-local, --take-upstream, files that hold no markers, a rollback, and damaged or missing state."""
    (sdk / "bin/bk").write_text(GOOD)
    (app / "bin/bk").write_text((app / "bin/bk").read_text().replace("# My front door", "# One front door", 1))
    shutil.copy2(sdk / "scripts/bk_vendor.py", app / "scripts/bk_vendor.py")
    title, gone = "recipes/starter/src/tests.blood", "recipes/starter/src/draw.blood"
    clean = files(app)

    def reset():
        for rel in files(app).keys() - clean.keys():
            (app / rel).unlink()
        for rel, (data, mode) in clean.items():
            (app / rel).parent.mkdir(parents=True, exist_ok=True)
            (app / rel).write_bytes(data)
            (app / rel).chmod(mode)

    theirs = {}
    for rel in (DOC, title):
        lines = (app / rel).read_text().splitlines(keepends=True)
        (app / rel).write_text("mine\n" + "".join(lines[1:]))
        (sdk / rel).write_text("theirs\n" + "".join(lines[1:]))
        theirs[rel] = (sdk / rel).read_bytes()
    clean = files(app)
    pinned = lambda: [line[14:] for line in (app / bk_vendor.MANIFEST).read_text().splitlines() if line.startswith("# keep-local: ")]

    result = upgrade(app, "--from", sdk, "--take-upstream", DOC, "--keep-local", title)
    assert result["ok"] and result["taken"] == [DOC] and (app / DOC).read_bytes() == theirs[DOC], result
    assert pinned() == [title] and (app / title).read_bytes() == clean[title][0]
    reset()
    # One is chosen, the other waits, and the choice is in the manifest afterwards
    result = upgrade(app, "--from", sdk, "--keep-local", title, code=1)
    assert result["paused"] and result["conflicts"] == [DOC]
    (app / DOC).write_text((app / DOC).read_text().replace("<<<<<<< local\nmine\n=======\ntheirs\n>>>>>>> upstream\n", "both\n"))
    assert upgrade(app, "--continue")["ok"] and pinned() == [title] and (app / DOC).read_text().startswith("both\n")
    reset()
    assert upgrade(app, "--from", sdk, "--take-upstream")["taken"] == [DOC, title] and not pinned()
    reset()

    # Deleted here and changed there: no file for the markers, so nothing is written
    (app / gone).unlink()
    (sdk / gone).write_text((sdk / gone).read_text() + "\n")
    before = files(app)
    result = upgrade(app, "--from", sdk, code=1)
    assert set(result["conflicts"]) == {DOC, title, gone} and not result.get("paused") and files(app) == before
    assert "--take-upstream PATH" in result["next"] and result["next"].endswith(": " + gone) and not (app / STATE).exists()
    assert upgrade(app, "--from", sdk, "--take-upstream", gone, code=1)["paused"] and (app / gone).exists()
    assert upgrade(app, "--abort")["restored"] and files(app) == before
    reset()

    # Without conflicts a failed check takes everything back, as before
    (sdk / "bin/bk").write_text(BAD)
    before = files(app)
    result = upgrade(app, "--from", sdk, "--take-upstream", code=3)
    assert result["rolled_back"] and "broken by the test" in result["error"] and files(app) == before and not (app / STATE).exists()

    for args in (("--continue", "--abort"), ("--continue", "--dry-run"), ("--abort", "--keep-local"), ("--keep-local", DOC, "--take-upstream", DOC)):
        run(app, sys.executable, "-B", "scripts/bk_upgrade.py", *args, code=2)
    # The backup is gone with build/: --abort says so, and --continue needs only the state
    (sdk / "bin/bk").write_text(GOOD)
    assert upgrade(app, "--from", sdk, code=1)["paused"]
    shutil.rmtree(app / bk_upgrade.BACKUP)
    assert "Take them from git" in upgrade(app, "--abort", code=2)["error"]
    for rel in (DOC, title):
        (app / rel).write_bytes(theirs[rel])
    assert upgrade(app, "--continue")["ok"] and not (app / STATE).exists()
    for broken in ("{", "[]", '{"schema_version": 1}', json.dumps(dict(schema_version=1, backup="../..", conflicts=[DOC], manifest="# bk-vendor-manifest 1\n"))):
        (app / STATE).write_text(broken)
        assert "is damaged" in upgrade(app, "--abort", code=2)["error"], broken
    (app / STATE).unlink()
    print("PASS --keep-local, --take-upstream, files without room for markers, rollback, and a lost or damaged state", flush=True)


PARTS = {"platforms": (test_platforms, test_check, test_verify), "upgrade": (test_real_upgrade, test_tools_in_conflict, test_choices)}


def part(name):
    with tempfile.TemporaryDirectory(prefix="bk_v070_", dir="/tmp") as folder:
        tmp = Path(folder).resolve()
        shims = tmp / "shims"
        shims.mkdir()
        (shims / "xcrun").write_text(XCRUN)
        (shims / "xcrun").chmod(0o755)
        ENV.update(PATH=f"{shims}:{ENV['PATH']}", BK_TEST_XCRUN_LOG=str(tmp / "xcrun.log"))
        ENV.setdefault("BLOOD_CACHE_DIR", str(tmp / "blood-cache"))
        app = tmp / "app"
        run(ROOT, ROOT / "bin/bk", "new", "Smoke", "com.example.smoke", app)
        needs = (app,) if name == "platforms" else (app, sdk_copy(tmp))
        for test in PARTS[name]:
            start = time.monotonic()
            test(*needs)
            print(f"     {time.monotonic() - start:.1f} s", flush=True)


def main():
    if sys.argv[1:]:
        for name in sys.argv[1:]:
            part(name)
        return
    # Each has an app of its own, so they run side by side
    procs = [subprocess.Popen([sys.executable, "-B", __file__, name], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
             for name in PARTS]
    outs = [proc.communicate()[0] for proc in procs]
    print("".join(outs), end="")
    if any(proc.returncode for proc in procs):
        sys.exit("V070-POLISH FAIL")
    print("V070-POLISH PASS")


if __name__ == "__main__":
    main()
