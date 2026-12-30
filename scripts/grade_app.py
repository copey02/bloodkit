#!/usr/bin/env python3
"""Grade a standalone app, or an example of the BloodKit repository, in a disposable workspace. No parallel builds."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BLOCKED = {"craft-sidebar-width", "craft-sidebar-chrome"}
BEAUTY = 20
# What one fault of a craft rule costs of the Beauty points, and the most that rule can cost. The rules that aren't here
# are about how an app is built up and not how it looks, and cost points in A, C and E.
COSTS = {"craft-grouped-buttons": (4, 8), "craft-button-contrast": (4, 12), "craft-measure-grid": (3, 9),
         "craft-inspector-void": (3, 9), "craft-concentric-radii": (2, 6), "craft-depth-cues": (2, 6),
         "craft-toolbar-budget": (2, 6), "craft-tabular-values": (2, 6), "craft-hit-target": (2, 6),
         "craft-ascii-ellipsis": (1, 3)}


def beauty(findings):
    """The Beauty points of an app from what `bk audit --craft` found, and what took the others away. A fault counts once
    for all window sizes, light and dark mode, and pages made by the same code (`album_1` and `album_5`)."""
    seen = {}
    for f in findings:
        if f["severity"] == "error" and f["rule"] in COSTS:
            place = f["page"] + "/" + (f["id"] or f["detail"])
            seen.setdefault(f["rule"], set()).add(re.sub(r"\d+", "#", place))
    lost = [dict(rule=rule, times=len(seen[rule]), points=min(most, one * len(seen[rule])))
            for rule, (one, most) in COSTS.items() if rule in seen]
    return dict(score=max(0, BEAUTY - sum(d["points"] for d in lost)), of=BEAUTY, deductions=lost)


def purity(binary, platform):
    libs, loads = [subprocess.check_output(["otool", flag, binary], timeout=30, text=True)
                   for flag in ("-L", "-l")]
    versions = re.findall(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform\s+(\S+)", loads, re.I)
    expected = {"mac": {"1", "MACOS"}, "ios": {"7", "IOSSIMULATOR"}}[platform]
    catalyst = any(v.upper() in ("6", "MACCATALYST") for v in versions)
    swiftui = "SwiftUI" in "\n".join(libs.splitlines()[1:])
    return dict(ok=bool(versions) and all(v.upper() in expected for v in versions) and not swiftui,
                catalyst=catalyst, swiftui_linked=swiftui, binary_bytes=binary.stat().st_size)


def tests(run, pkg, hidden=False):
    opts = ["-k", "grade."] if hidden else []
    rc, data = run("hidden" if hidden else "visible", ["blood", "test", pkg, *opts, "--engine", "vm", "--json"])
    executed = data.get("executed", 0)
    passed = data.get("passed", 0)
    failed = [c["name"].partition(".")[2] for c in data.get("choices", [])
              if c.get("refusal") or (c.get("observation") or {}).get("detail")]
    return dict(ok=rc == 0 and data.get("ok") is True and executed > 0 and executed == passed
                and data.get("refused", 0) == 0, executed=executed, passed=passed, failures=sorted(failed),
                fraction=round(passed / max(1, executed + data.get("refused", 0)), 4))


def contract(run, src, pkg, directory):
    inserted = []
    try:
        for i, file in enumerate(sorted(directory.glob("*.blood"))):
            target = src / f"zz_grade_{i}_tests.blood"
            code = re.sub(r"(?m)^namespace\s+\w+", "namespace " + pkg, file.read_text(), count=1)
            with target.open("x") as f:
                inserted.append(target)
                f.write(code)
        if not inserted:
            raise ValueError("contract needs .blood tests named grade.<ID>")
        return tests(run, pkg, True)
    finally:
        for path in inserted:
            path.unlink()


def build(run, work, platform):
    dest = work / "build" / ("grade-" + platform)
    rc, _ = run(platform, ["./bin/bk", "build", platform, "--out-dir", dest], timeout=420, parse=False)
    bundles = list(dest.rglob("*.app"))
    if rc or len(bundles) != 1:
        return {"ok": False}
    base = bundles[0] / "Contents" if platform == "mac" else bundles[0]
    try:
        executable = plistlib.loads((base / "Info.plist").read_bytes())["CFBundleExecutable"]
        return purity((base / "MacOS" if platform == "mac" else base) / executable, platform)
    except (OSError, KeyError, subprocess.SubprocessError, plistlib.InvalidFileException):
        return {"ok": False}


def look(run, work):
    lock = Path.home() / "Library/Caches/bloodkit/look-mac.grader.lock"
    lock.parent.mkdir(parents=True, exist_ok=True)
    dest = work / "build/grade-look"
    with lock.open("a+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        rc, _ = run("look", ["./bin/bk", "look", "mac", "--out-dir", dest], timeout=240, parse=False)
    base = dest / "look/mac"
    sheet = dest / "look/contact-sheet-mac.png"
    if rc or not sheet.is_file() or sheet.stat().st_size == 0:
        return dict(ok=False, nonblank=0, different=0)
    def check(flag, *names):
        status, _ = run(flag, [base / "contact-sheet", flag, *(base / "shots" / (n + ".png") for n in names)],
                        parse=False, timeout=30, expected=1)
        return status == 1
    widths = ("wide", "narrow")
    drawn = sum(check("--unlit", mode + "-" + w) for w in widths for mode in ("light", "dark"))
    different = sum(check("--same", "light-" + w, "dark-" + w) for w in widths)
    return dict(ok=drawn == 4 and different == 2, nonblank=drawn, different=different)


def ncs(layers, source):
    checks, vm, audit, shots = [layers[k] for k in ("L1", "L2", "L3", "L6")]
    rules = checks["lint"]
    craft = audit["app-actionable"]
    hidden = vm["hidden"]
    low = len(set(re.findall(r"\b(?:RenderContext|ctx_\w+|window_create|app\.plan\.)", source)))
    faults = audit["errors"]
    placeholder = len(set(re.findall(r"\b(?:TODO|FIXME|placeholder|lorem|Hello World)\b", source, re.I)))
    a = 20 - 8 * low - min(8, 2 * sum(r.startswith("craft-toolbar") and r not in COSTS for r in craft))
    a -= min(8, 2 * sum(r in {"bk/duplicate-id", "bk/unstable-id", "bk/draw-state-write",
                              "bk/sheet-missing-cancel", "bk/non-idempotent-emit", "bk/draw-emitted-push"} for r in rules))
    b = 10
    if len(re.findall(r"\.(?:toolbar_|prominent_|secondary_)?button\(", source)) >= 2 and not re.search(r"\.(menu|shortcut)\(", source):
        b -= 3
    if re.search(r"\.\w*(Delete|Remove)", source) and ".undo" not in source:
        b -= 3
    if re.search(r"\.collection\([^\n,]*,\s*(?:2[5-9]|[3-9]\d|\d{3,})", source) and ".search" not in source:
        b -= 2
    c = 15 - min(9, 2 * faults) - min(4, 2 * sum(r in ("bk/missing-ax-label", "bk/dark-tint") for r in rules))
    if re.search(r'\b[rs]\.value\(.*\$\{', source) and ".format_" not in source:
        c -= 2
    d = 15 - 3 * faults
    e = 3 + shots["nonblank"] + 1.5 * shots["different"] - min(3, rules.count("bk/unknown-symbol"))
    e -= min(2, placeholder) + 2 * (source.count("Color.hex(") > 2) + sum(r.startswith("craft-empty") for r in craft)
    f = checks["type"] + checks["check"] + (2 if checks["lint_ok"] else 0)
    f += round(3 * hidden["fraction"]) if hidden else 0
    f += int(vm["visible"]["ok"] and vm["visible"]["executed"] >= 3) + (not placeholder) + (not low and "test " in source)
    g = layers["L8"]["score"]
    if not audit["measured"]:
        c = d = e = g = 0
        a -= 4
    if not checks["type"]:
        a = b = c = d = e = g = 0
    scores = {key: max(0, value) for key, value in zip("ABCDEFG", (a, b, c, d, e, f, g))}
    return dict(NCS=sum(scores.values()), **scores)


def ignored(top):
    def ignore(folder, files):
        skip = {".build", ".git", ".blood", "bk_entry_gen.blood", "bk_audit_vm_generated_tests.blood"}
        if Path(folder) == top:
            skip.update({"build", "dist"})
        return skip
    return ignore


def copy(app, work):
    """The app in a workspace of its own. An example has none, and gets the one that `bk new` makes."""
    if (app / "bk.json").is_file():
        shutil.copytree(app, work, symlinks=True, ignore=ignored(app))
        return
    package = app / "package.blood"
    name = re.search(r'\bname:\s*"(\w+)"', package.read_text()) if package.is_file() else None
    if not name or not (ROOT / "scripts/new-app.sh").is_file():
        raise ValueError("expected a standalone bk new app")
    name = name.group(1)
    subprocess.run([ROOT / "bin/bk", "new", name.capitalize(), "dev.bloodkit." + name, work],
                   check=True, stdout=subprocess.DEVNULL)
    shutil.rmtree(work / name)
    shutil.copytree(app, work / name, symlinks=True, ignore=ignored(app))


def grade(app, hidden=None):
    logs, timings, layers = {}, {}, {}
    env = dict(os.environ, TZ="UTC", LC_ALL="en_US.UTF-8", BLOOD_NO_VERDICT_CACHE="1", BK_DEV_WARN="0",
               BK_BACKGROUND="1", DO_NOT_TRACK="1")
    env["PATH"] = str(Path.home() / ".blood/bin") + ":/opt/homebrew/bin:" + env["PATH"]

    def run(label, cmd, timeout=180, parse=True, expected=0):
        start = time.monotonic()
        try:
            p = subprocess.run(cmd, cwd=work, env=env, text=True, capture_output=True, timeout=timeout)
            if p.returncode != expected:
                logs[label] = (p.stderr or p.stdout)[-800:]
            return p.returncode, json.loads(p.stdout) if parse else {}
        except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
            logs[label] = str(exc)
            return 124 if isinstance(exc, subprocess.TimeoutExpired) else 2, {}
        finally:
            timings[label] = round(1000 * (time.monotonic() - start))

    with tempfile.TemporaryDirectory(prefix="bk_grade_") as tmp:
        work = Path(tmp).resolve() / "app"
        copy(app, work)
        for path in work.rglob("*"):
            if path.is_symlink() and work not in path.resolve().parents:
                raise ValueError("external link in app: " + str(path.relative_to(work)))
        settings = json.loads((work / "bk.json").read_text())
        pkg = settings["app"]
        src = work / pkg / "src"
        if not re.fullmatch(r"[a-zA-Z_]\w*", pkg) or not src.is_dir() or not (work / "bin/bk").is_file():
            raise ValueError("expected a standalone bk new app")
        source = "\n".join(p.read_text() for p in sorted(src.rglob("*.blood")))
        layers["L0"] = dict(ok=True, pkg=pkg)
        rc, types = run("type", ["blood", "check", "--all-errors", "--json"])
        typed = rc == 0 and types.get("ok") is True
        rc, checks = run("check", ["./bin/bk", "check", "--json"])
        checked = rc == 0 and checks.get("ok") is True and bool(checks.get("stages")) and all(
            s["ok"] for s in checks["stages"])
        rc, lint = run("lint", ["./bin/bk", "lint", "--json"])
        clean = rc == 0 and lint.get("ok") is True
        layers["L1"] = dict(ok=typed and checked and clean, type=typed, check=checked, lint_ok=clean,
                            lint=sorted(f["code"] for f in lint.get("diagnostics", [])))
        visible = tests(run, pkg)
        private = contract(run, src, pkg, hidden) if hidden else None
        layers["L2"] = dict(ok=visible["ok"] and (not private or private["ok"]), visible=visible, hidden=private)
        # Layout and taste in one, drawn by the real renderers
        rc, report = run("audit", ["./bin/bk", "audit", "--beauty", "--engine", "native", "--json"], timeout=300)
        found = report.get("findings")
        measured = report.get("frames", 0) > 0 and (report.get("controls", 0) + report.get("texts", 0)) > 0 and isinstance(found, list)
        found = found if measured else []
        # A note about a rule of COSTS is about colours or cards that Apple has too
        rules = sorted(f["rule"] for f in found if f["rule"].startswith("craft-")
                       and (f["severity"] == "error" or f["rule"] not in COSTS))
        actionable = [r for r in rules if r not in BLOCKED]
        errors = [f["rule"] for f in found if f["severity"] == "error" and not f["rule"].startswith("craft-")]
        layers["L3"] = {"ok": measured and rc in (0, 1) and not actionable and not errors,
                        "measured": measured, "errors": len(errors), "rules": sorted(errors),
                        "frames": report.get("frames"), "controls": report.get("controls"), "texts": report.get("texts"),
                        "app-actionable": actionable, "framework-blocked": [r for r in rules if r in BLOCKED]}
        rc, audit = run("store", [sys.executable, "-B", "scripts/store_audit.py", "--json"])
        summary = audit.get("summary", {})
        layers["L4"] = dict(ok=rc == 0 and summary.get("errors") == 0, summary=summary)
        builds = {p: build(run, work, p) for p in ("mac", "ios")}
        layers["L5"] = dict(ok=all(b["ok"] for b in builds.values()), **builds)
        layers["L6"] = look(run, work) if builds["mac"]["ok"] else dict(ok=False, nonblank=0, different=0)
        looks = beauty(found)
        layers["L8"] = dict(ok=measured and looks["score"] == BEAUTY, **looks)
        layers["L7"] = ncs(layers, source)
    # Executable sizes can vary with linker paths. Preserve the measurements
    # but hash only repeatable decisions, test counts, and rule identifiers.
    stable_layers = dict(layers)
    stable_layers["L5"] = {p: {k: v for k, v in b.items() if k != "binary_bytes"} for p, b in builds.items()}
    stable = json.dumps(stable_layers, sort_keys=True, separators=(",", ":")).encode()

    def flag(key):
        if any(b.get(key) for b in builds.values()):
            return True
        return False if all(key in b for b in builds.values()) else None

    return dict(schema="scorecard.v2", ok=all(layers["L" + str(i)]["ok"] for i in range(7)),
                NCS=layers["L7"]["NCS"], swiftui_linked=flag("swiftui_linked"), catalyst=flag("catalyst"),
                stable_digest=hashlib.sha256(stable).hexdigest(), layers=layers, timings_ms=timings, logs=logs)


def beauty_test():
    """Each planted fault costs what its rule costs, once for all its pages, and the audit has every rule."""
    audit = (ROOT / "bloodkit/src/ui_audit.blood").read_text()
    for rule, (one, most) in COSTS.items():
        def planted(*ids):
            return beauty([dict(rule=rule, severity="error", page=i, id=i, detail="") for i in ids])["score"]
        if [planted(), planted("a"), planted("a_1", "a_2"), planted(*"abcdefghij")] != [20, 20 - one, 20 - one, 20 - most]:
            return False
        if '"%s"' % rule not in audit or beauty([dict(rule=rule, severity="note", page="a", id="a", detail="")])["score"] != 20:
            return False
    return True


def self_test():
    with tempfile.TemporaryDirectory(prefix="bk_self_") as tmp:
        app = Path(tmp) / "starter"
        subprocess.run([ROOT / "bin/bk", "new", "Grade Probe", "com.example.gradeprobe", app],
                       check=True, stdout=subprocess.DEVNULL)
        results = [grade(app), grade(app)]
        binary = Path(tmp) / "linked"
        subprocess.run(["xcrun", "clang", "-x", "c", "-", "-framework", "SwiftUI", "-o", binary],
                       text=True, input="int main(void) {return 0;}", check=True)
        linked = purity(binary, "mac")
        result = results[0]
        result["swiftui_rejected"] = linked["swiftui_linked"] and not linked["ok"]
        result["repeat_digest"] = results[1]["stable_digest"]
        result["beauty_weights"] = beauty_test()
        result["ok"] &= results[1]["ok"] and result["stable_digest"] == result["repeat_digest"] and result["swiftui_rejected"]
        result["ok"] &= result["beauty_weights"]
        return result


def brief(card):
    result = dict(card)
    layers = result.pop("layers")
    result.pop("logs")
    result["failed"] = [name for name, stage in layers.items() if stage.get("ok") is False]
    result["bytes"] = {p: layers["L5"][p].get("binary_bytes") for p in ("mac", "ios")}
    result["scores"] = layers["L7"]
    result["beauty"] = ["-%d %s" % (d["points"], d["rule"]) for d in layers["L8"]["deductions"]]
    return result


def main():
    parser = argparse.ArgumentParser(prog="bk scorecard")
    parser.add_argument("directory", nargs="?", type=Path)
    parser.add_argument("--app", type=Path)
    parser.add_argument("--contract", type=Path)
    for flag in ("--brief", "--json", "--self-test"):
        parser.add_argument(flag, action="store_true")
    args = parser.parse_args()
    app = args.app or args.directory or Path(os.getenv("BK_COMMAND_ROOT", "."))
    try:
        result = self_test() if args.self_test else grade(app.resolve(), args.contract)
    except (ValueError, OSError, subprocess.SubprocessError, KeyError) as exc:
        print(json.dumps(dict(schema="scorecard.v2", ok=False, error=str(exc)[:200])))
        return 2
    if args.brief:
        result = brief(result)
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 1 if args.self_test and not result["ok"] else 0


if __name__ == "__main__":
    sys.exit(main())
