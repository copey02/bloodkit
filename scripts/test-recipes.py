#!/usr/bin/env python3
"""Audit, verify and exercise BloodKit's executable recipes."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
import bk_api

RECIPES = ROOT / "recipes"
BK_RECIPE = SCRIPTS / "bk_recipe.py"
BK_LINT = SCRIPTS / "bk_lint.py"

ALIASES = dict(bk_api.ALIASES)
ALIASES.update(dict(a="Accessory", b="ButtonRow", cv="CanvasScope", g="GridItem",
                    i="AdaptiveItem", n="NowPlaying", w="Worker"))
PRIMITIVES = {"to_i8", "to_i16", "to_i32", "to_i64", "to_u8", "to_u16", "to_u32", "to_u64",
              "to_f32", "to_f64", "to_usize", "to_isize", "len", "is_empty", "clone"}
FIELDS = {("CanvasScope", "width"), ("CanvasScope", "height"), ("Destination", "root"),
          ("AdaptiveItem", "index"), ("AdaptiveItem", "row"), ("AdaptiveItem", "tile"),
          ("NowPlaying", "index")}

QUERIES = [
    ("modal form unsaved changes", "sheet-form"),
    ("save load json file", "keyed-store"),
    ("tabs cmd+comma settings", "tabbed-settings"),
    ("right click row menu", "context-menu"),
    ("reorder drag rows", "drag-reorder"),
    ("cmd+k launcher", "command-palette"),
    ("now playing bar cover", "media-player"),
    ("http fetch pull refresh", "async-fetch"),
    ("draw bars canvas", "custom-canvas"),
    ("full page canvas scrubber", "custom-canvas-view"),
    ("two windows shared data", "multi-window"),
    ("grid of photos adaptive", "adaptive-grid"),
    ("background thread file parse", "worker"),
    ("split view pushed detail", "master-detail"),
    ("inspector side edit pane", "inspector"),
    ("search filter empty state", "search-filter"),
    ("delete undo", "undo-redo"),
    ("sqlite database", "sqlite-store"),
    ("form validation error", "form-validation"),
    ("markdown render", "rich-text"),
    ("highlight code", "rich-text"),
    ("offline scene fixture", "scene-fixtures"),
]
# Recipes newer than recipes/uncovered.txt: members only they use may still be listed there until the release
# regenerates it.
NEWER = ()
# Types the API index has listed only since recipes/uncovered.txt was last written. Their members may be missing there
# until `test-recipes.py --update-uncovered` adds them; from then on they are checked like any other.
UNTRIAGED = set("""
AdaptiveItem Chat ChatComposer ChatPrompt ChatStep ChatStepOptions ChatMessageOptions ChatPictures ChatChoices
ChatCompletion ChatQueued RichFind UiRichSelection MarkdownOptions CodeOptions DiffOptions TableColumn SwipeAction
NotifyAction CanvasDragOptions DataLoadResult UiClock
""".split())


def code_lines(folder, files=("src/state.blood", "src/draw.blood")):
    n = 0
    for rel in files:
        for line in (folder / rel).read_text().splitlines():
            stripped = line.strip()
            if stripped and not stripped.startswith("//"):
                n += 1
    return n


def run(cmd, cwd=None, env=None, check=False, timeout=120):
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    if check and proc.returncode != 0:
        raise AssertionError(f"{' '.join(map(str, cmd))} exited {proc.returncode}:\n{proc.stdout}\n{proc.stderr}")
    return proc


def dx_queries():
    """Searches that agents missed, written by `bk dx-report --write-regressions scripts --apply`."""
    path = Path(__file__).resolve().parent / "dx-queries.json"
    return [(e["query"], e["expected"]) for e in json.loads(path.read_text())] if path.is_file() else []


def audit_manifest():
    manifest = json.loads((RECIPES / "manifest.json").read_text())
    entries = manifest.get("recipes", [])
    assert manifest.get("schema") == 1, "manifest schema must be 1"
    ids = [r["id"] for r in entries]
    assert len(entries) >= 20, f"expected at least 20 recipes, got {len(entries)}"
    assert len(set(ids)) == len(ids), "duplicate recipe ids"
    assert ids[0] == "starter", "starter must be first"
    dirs = sorted(p.name for p in RECIPES.iterdir() if p.is_dir())
    assert sorted(ids) == dirs, f"manifest/dir mismatch: {sorted(ids)} vs {dirs}"
    for r in entries:
        rid = r["id"]
        assert re.fullmatch(r"[a-z][a-z0-9-]*", rid), f"bad id {rid}"
        assert len(r["use_when"].split()) <= 8, f"{rid}: use_when > 8 words"
        assert 5 <= len(r["keywords"]) <= 12, f"{rid}: keywords count {len(r['keywords'])}"
        assert all(k == k.lower() for k in r["keywords"]), f"{rid}: keywords must be lowercase"
        folder = RECIPES / rid
        for rel in ("package.blood", "src/state.blood", "src/draw.blood", "src/tests.blood"):
            assert (folder / rel).is_file(), f"{rid}: missing {rel}"
        pkg = (folder / "package.blood").read_text()
        assert f'name: "recipe_{rid}"' in pkg, f"{rid}: package name"
        ns = "recipe_" + rid.replace("-", "_")
        for rel in ("src/state.blood", "src/draw.blood", "src/tests.blood"):
            assert (folder / rel).read_text().startswith(f"namespace {ns}\n"), f"{rid}: namespace in {rel}"
        lines = code_lines(folder)
        cap = 60 if rid == "starter" else 80
        assert lines <= cap, f"{rid}: {lines} code lines exceeds {cap}"
    starter_bytes = sum((RECIPES / "starter" / rel).stat().st_size
                        for rel in ("src/state.blood", "src/draw.blood"))
    assert starter_bytes <= 2500, f"starter source is {starter_bytes} bytes > 2500"
    return entries


def audit_cli(entries):
    count = len(entries)
    first = run([sys.executable, str(BK_RECIPE), "list"], check=True)
    second = run([sys.executable, str(BK_RECIPE), "list"], check=True)
    assert first.stdout == second.stdout, "recipe list is not deterministic"
    data = first.stdout.encode()
    assert len(data) <= 1500, f"bk recipe list is {len(data)} bytes > 1500"
    assert len(first.stdout.split()) <= 200, f"recipe list too many words: {len(first.stdout.split())}"
    lines = first.stdout.splitlines()
    assert len(lines) == count and all(" — " in line for line in lines), f"expected {count} compact lines"
    listing = json.loads(run([sys.executable, str(BK_RECIPE), "list", "--json"], check=True).stdout)
    assert len(listing) == count
    for r in entries:
        shown = run([sys.executable, str(BK_RECIPE), "show", r["id"]], check=True)
        assert f"// recipes/{r['id']}/src/state.blood\n" in shown.stdout
        assert f"// recipes/{r['id']}/src/draw.blood\n" in shown.stdout
        assert "tests.blood" not in shown.stdout and "@@ " not in shown.stdout
        assert str(ROOT) not in shown.stdout, "show leaked an absolute path"
        assert shown.stdout.index("state.blood") < shown.stdout.index("draw.blood")
        assert "test \"" not in shown.stdout, "show must not print tests"
    missing = run([sys.executable, str(BK_RECIPE), "show", "zzz"])
    assert missing.returncode == 1 and "did you mean" in missing.stderr
    bad = run([sys.executable, str(BK_RECIPE), "list", "zzzzzz"])
    assert bad.returncode == 1 and "no recipe" in bad.stderr
    return len(data)


def audit_retrieval():
    wins = 0
    for query, expected in QUERIES:
        proc = run([sys.executable, str(BK_RECIPE), "list", *query.split()], check=True)
        top = proc.stdout.splitlines()[0].split(" — ", 1)[0]
        if top == expected:
            wins += 1
        else:
            print(f"  retrieval miss: {query!r} -> {top} (wanted {expected})")
    ratio = wins / len(QUERIES)
    assert ratio >= 0.90, f"retrieval top-1 {wins}/{len(QUERIES)} = {ratio:.0%} < 90%"
    return wins, len(QUERIES)


def audit_namespace_rewrite():
    with tempfile.TemporaryDirectory() as tmp:
        app = Path(tmp)
        (app / "workspace.blood").write_text('Workspace { toolchain: "0.0.25" members: ["my_app"] }\n')
        (app / "bk.json").write_text('{"app": "my_app", "name": "My App", "bundle_id": "com.example.myapp"}\n')
        os.symlink(RECIPES, app / "recipes")
        proc = run([sys.executable, str(BK_RECIPE), "show", "starter"], cwd=app, check=True)
        assert "namespace my_app\n" in proc.stdout and "namespace recipe_starter" not in proc.stdout


def used_members(recipes_root, index, skip=()):
    owners = {k: set(v) for k, v in index.items()}
    used = set()
    for folder in sorted(p for p in recipes_root.iterdir() if p.is_dir() and p.name not in skip):
        for rel in ("src/state.blood", "src/draw.blood"):
            try:
                text = (folder / rel).read_text()
            except OSError:
                continue
            text = re.sub(r"//[^\n]*", "", text)
            text = re.sub(r'"(?:\\.|[^"\\])*"', '""', text)
            for owner, member in re.findall(r"\b(app|[a-z]{1,2})\.([A-Za-z_]\w*)", text):
                if owner not in ALIASES:
                    continue
                if owner == "m":
                    for alt in ("Menu", "MenuBarScope"):
                        if member in owners.get(alt, set()):
                            used.add(f"{alt}.{member}")
                    if member in PRIMITIVES or ("Menu", member) in FIELDS:
                        pass
                    continue
                target = ALIASES[owner]
                if member in owners.get(target, set()):
                    used.add(f"{target}.{member}")
                elif member in PRIMITIVES or (target, member) in FIELDS:
                    pass
                # Single-letter loop/closure variables can share receiver names; skip those.
            for member in re.findall(r"\bwin\.path\.([A-Za-z_]\w*)", text):
                if member in owners.get("NavPath", set()):
                    used.add("NavPath." + member)
                elif ("NavPath", member) in FIELDS or member in PRIMITIVES:
                    pass
                else:
                    raise AssertionError(f"unknown NavPath member {member}")
            for member in re.findall(r"\bwin\.selected\.([A-Za-z_]\w*)", text):
                if member in owners.get("SelectionSet", set()):
                    used.add("SelectionSet." + member)
                elif ("SelectionSet", member) in FIELDS or member in PRIMITIVES:
                    pass
                else:
                    raise AssertionError(f"unknown SelectionSet member {member}")
            for fn in re.findall(r"\bbloodkit\.([A-Za-z_]\w*)", text):
                if fn in owners.get("Functions", set()):
                    used.add("Functions." + fn)
    return used


def audit_coverage(entries):
    index = bk_api.signatures(str(ROOT / "bloodkit"))
    used = used_members(RECIPES, index)
    universe = {f"{owner}.{name}" for owner, methods in index.items() for name in methods}
    uncovered_path = RECIPES / "uncovered.txt"
    if UPDATE_UNCOVERED:
        missing = sorted(universe - used)
        lines = []
        for name in missing:
            owner = name.split(".")[0]
            if owner == "Functions":
                reason = "helper function outside recipe scope"
            elif owner in ("UiTestHarness", "UiSim", "UiMockEnv", "UiAuditReport", "UiAuditFinding",
                           "UiAuditProfile", "UiSimTimer", "UiScene", "UiChaosSession"):
                reason = "test/audit harness API verified by BloodKit's own test suites"
            elif owner in ("Effects", "NowPlaying", "Accessory", "Cover"):
                reason = "selective media/effect surface; covered by examples/player"
            else:
                reason = "specialised member outside the recipe idioms"
            lines.append(f"{name} — {reason}\n")
        uncovered_path.write_text("".join(lines))
    entries_txt = uncovered_path.read_text().splitlines()
    listed = {}
    for line in entries_txt:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        assert " — " in line, f"uncovered.txt line needs 'Type.member — reason': {line}"
        name, reason = line.split(" — ", 1)
        assert name not in listed, f"duplicate uncovered entry {name}"
        assert reason.strip(), f"missing reason for {name}"
        listed[name] = reason
    missing = universe - used
    stale = set(listed) - missing - (used - used_members(RECIPES, index, skip=NEWER))
    assert not stale, "uncovered.txt mentions covered or unknown members: " + ", ".join(sorted(stale)[:8])
    waiting = UNTRIAGED - {name.split(".")[0] for name in listed}
    absent = {name for name in missing - set(listed) if name.split(".")[0] not in waiting}
    assert not absent, "uncovered BloodKit members not triaged: " + ", ".join(sorted(absent)[:8])
    for name in used:
        assert name in universe, f"used member {name} is not in the public API index"
    return len(used), len(universe), len(missing)


def make_shadow(include_notes=False):
    tmp = Path(tempfile.mkdtemp(prefix="bk_recipes_"))
    shutil.copytree(ROOT / "bloodkit", tmp / "bloodkit", ignore=shutil.ignore_patterns(".blood", ".DS_Store"))
    shutil.copytree(RECIPES, tmp / "recipes", ignore=shutil.ignore_patterns("build"))
    ids = sorted(p.name for p in RECIPES.iterdir() if p.is_dir())
    members = ['"bloodkit"'] + [f'"recipes/{rid}"' for rid in ids]
    if include_notes and (ROOT / "examples" / "notes" / "package.blood").is_file():
        shutil.copytree(ROOT / "examples" / "notes", tmp / "examples" / "notes")
        members.append('"examples/notes"')
    (tmp / "workspace.blood").write_text('Workspace {\n    toolchain: "0.0.25"\n    members: [' + ", ".join(members) + ']\n}\n')
    return tmp


def verify_packages(entries, shadow, check_notes=True):
    env = dict(os.environ)
    env["BLOOD_CACHE_DIR"] = os.environ.get("BLOOD_CACHE_DIR", str(Path(tempfile.gettempdir()) / "bk-recipes-cache"))
    started = time.monotonic()
    passed_check = passed_test = passed_lint = 0
    for r in entries:
        rid = r["id"]
        rel = f"recipes/{rid}"
        c = run(["blood", "check", "--all-errors", rel], cwd=shadow, env=env)
        assert c.returncode == 0 and "ok: check" in c.stdout, f"{rid} check failed:\n{c.stdout}\n{c.stderr}"
        passed_check += 1
        t = run(["blood", "test", rel, "--engine", "vm"], cwd=shadow, env=env)
        assert t.returncode == 0 and "failed=0" in t.stdout and "passed=0" not in t.stdout, \
            f"{rid} test failed:\n{t.stdout}\n{t.stderr}"
        passed_test += 1
        l = run([sys.executable, str(BK_LINT), "--strict", rel], cwd=shadow, env=env,
                )
        assert l.returncode == 0, f"{rid} lint --strict failed:\n{l.stdout}\n{l.stderr}"
        passed_lint += 1
    recipes_elapsed = time.monotonic() - started
    notes = ""
    if check_notes and (shadow / "examples" / "notes" / "package.blood").is_file():
        n = run(["blood", "check", "--all-errors", "examples/notes"], cwd=shadow, env=env)
        assert n.returncode == 0 and "ok: check" in n.stdout, f"examples/notes check failed:\n{n.stdout}\n{n.stderr}"
        t = run(["blood", "test", "examples/notes"], cwd=shadow, env=env)
        assert t.returncode == 0 and "failed=0" in t.stdout and "passed=62" in t.stdout and "refused=0" in t.stdout, \
            f"examples/notes test failed:\n{t.stdout}\n{t.stderr}"
        notes = "notes " + next((line for line in t.stdout.splitlines() if "failed=" in line), "ok")
    return passed_check, passed_test, passed_lint, recipes_elapsed, notes


UPDATE_UNCOVERED = False


QUERIES += dx_queries()


def main():
    global UPDATE_UNCOVERED
    parser = argparse.ArgumentParser(prog="test-recipes.py")
    parser.add_argument("--update-uncovered", action="store_true")
    parser.add_argument("--no-check", action="store_true")
    parser.add_argument("--notes", action="store_true", help="also compile and natively run examples/notes (62 tests)")
    args = parser.parse_args()
    UPDATE_UNCOVERED = args.update_uncovered
    entries = audit_manifest()
    size = audit_cli(entries)
    wins, total = audit_retrieval()
    audit_namespace_rewrite()
    used, universe, uncovered = audit_coverage(entries)
    count = len(entries)
    print(f"recipes: {count}/{count} manifest ok; list {size} bytes; retrieval {wins}/{total} top-1; "
          f"api {used} used / {universe} total / {uncovered} uncovered")
    if not args.no_check:
        shadow = make_shadow(include_notes=args.notes)
        try:
            p, t, l, elapsed, notes = verify_packages(entries, shadow, check_notes=args.notes)
        finally:
            shutil.rmtree(shadow, ignore_errors=True)
        print(f"recipes: {p}/{count} check, {t}/{count} test, {l}/{count} lint --strict passed in {elapsed:.1f}s" +
              (f"; {notes}" if notes else ""))
    print("recipes: all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
