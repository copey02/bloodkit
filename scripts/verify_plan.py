#!/usr/bin/python3
"""Changed-path tier planner shared by `bk verify` and tests.

Tier ladder (cheapest and most likely to fail first):
  T0 lint -> T1 static/type/clang x3 -> T2 vm -> T3 audit -> T4 visual -> T5 live -> T6 heavy
"""
import argparse
import json
import os
from pathlib import Path
import sys

TIERS = [
    ("T0", "lint", "blood lint + lexical BloodKit rules"),
    ("T1", "type", "blood check --all-errors + static checks + clang x3 on native edits"),
    ("T2", "vm", "blood test --engine vm on selected packages"),
    ("T3", "audit", "bk audit --json layout/accessibility faults"),
    ("T3b", "ios-sim", "Build the iOS simulator app"),
    ("T4", "visual", "bk look mac baseline pixel comparison"),
    ("T5", "live", "bk inspect/a11y/act against a running bk dev app"),
    ("T6", "heavy", "repository heavy suites under the heavy gate lock"),
]


def find_app(root):
    root = Path(root)
    bk = root / "bk.json"
    if bk.is_file():
        try:
            app = json.loads(bk.read_text()).get("app")
            if app and (root / app / "package.blood").is_file():
                return app
        except (ValueError, OSError):
            pass
    for candidate in sorted(root.glob("*/package.blood")):
        name = candidate.parent.name
        if name in ("bloodkit", "vendor", "build", "recipes", "examples", "bin", "scripts", "docs"):
            continue
        if (candidate.parent / "src" / "state.blood").is_file():
            return name
    if (root / "examples" / "rows100k" / "package.blood").is_file():
        return "examples/rows100k"
    return "."


def find_packages(root, paths):
    root = Path(root)
    packages = set()
    for rel in paths:
        if not rel.endswith(".blood"):
            continue
        at = (root / rel).parent
        while at != root and at.parent != root.parent:
            if (at / "package.blood").is_file():
                packages.add(str(at.relative_to(root)))
                break
            at = at.parent
    return sorted(packages)


def classify(paths):
    paths = [str(p).replace(os.sep, "/") for p in paths]
    classes = {
        "blood": [p for p in paths if p.endswith(".blood")],
        "native": [p for p in paths if p.startswith("bloodkit/mac/") or p.startswith("bloodkit/ios/")
                   or p.endswith((".m", ".mm", ".h", ".inc", ".metal"))],
        "scripts": [p for p in paths if p.startswith("scripts/") or p.startswith("bin/")],
        "docs": [p for p in paths if p.endswith((".md", ".txt")) or p.startswith("docs/")],
        "config": [p for p in paths if p.rsplit("/", 1)[-1] in ("workspace.blood", "package.blood", "package.lock", "bk.json",
                                                             "ui_spec.json")],
    }
    classes["ui_blood"] = [p for p in classes["blood"] if p.endswith(("state.blood", "draw.blood"))
                           or "/src/" in p or p.startswith("examples/")]
    return classes


def plan(paths, root=".", mode="fast", stage=None, app=None, ios_sim=False):
    root = Path(root)
    paths = [str(p).replace(os.sep, "/") for p in paths]
    classes = classify(paths)
    app_dir = app or find_app(root)
    packages = find_packages(root, paths)
    tiers = []

    def add(name):
        if name not in tiers:
            tiers.append(name)

    if stage:
        if stage not in [name for _, name, _ in TIERS]:
            raise ValueError(f"unknown stage {stage}")
        add(stage)
    elif mode == "full":
        for _, name, _ in TIERS:
            add(name)
    else:
        blood = bool(classes["blood"] or classes["config"] or classes["native"])
        scripts = bool(classes["scripts"])
        if blood or scripts or not paths:
            add("lint")
            add("type")
        if classes["blood"] and (app_dir != "." or packages):
            add("vm")
        if classes["ui_blood"] and stage != "lint":
            add("audit")
        if classes["native"] or (scripts and not paths):
            add("heavy")

    if ios_sim:
        add("ios-sim")
    if not packages:
        packages = [app_dir] if app_dir and app_dir != "." else []
    selected = {
        "app": app_dir,
        "packages": packages or ([app_dir] if app_dir and app_dir != "." else []),
        "heavy_suites": ["scripts/test-bk-cli.sh"] if "heavy" in tiers else [],
    }
    tier_meta = [{"tier": code, "name": name, "what": what} for code, name, what in TIERS if name in tiers]
    return {
        "schema": 1, "mode": mode, "changed": paths,
        "classes": {k: len(v) for k, v in classes.items()},
        "tiers": [t["name"] for t in tier_meta], "tier_meta": tier_meta,
        "selected": selected,
    }


def changed_paths(root, since=None):
    import subprocess
    root = Path(root)
    def git(*args):
        proc = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True)
        return proc.stdout.splitlines() if proc.returncode == 0 else []
    paths = set()
    if not (root / ".git").exists():
        return app_sources(root)
    if since:
        paths.update(git("diff", "--name-only", "--no-renames", since, "HEAD"))
    else:
        paths.update(git("diff", "--name-only", "--no-renames", "HEAD"))
        paths.update(git("diff", "--name-only", "--no-renames", "--cached"))
    paths.update(git("ls-files", "--others", "--exclude-standard"))
    if not paths and (root / "bk.json").is_file():
        return app_sources(root)
    return sorted(p for p in paths if p)


def app_sources(root):
    files = [root / "workspace.blood", root / "bk.json"]
    for pkg in root.glob("*/package.blood"):
        if pkg.parent.name not in ("bloodkit", "vendor", "build", ".build"):
            files.append(pkg)
            files.extend((pkg.parent / "src").rglob("*.blood"))
    return sorted(str(p.relative_to(root)) for p in files if p.is_file())


def main():
    parser = argparse.ArgumentParser(prog="verify_plan.py")
    parser.add_argument("--root", default=".")
    parser.add_argument("--mode", choices=["fast", "full"], default="fast")
    parser.add_argument("--stage")
    parser.add_argument("--app")
    parser.add_argument("--since")
    parser.add_argument("--path", action="append", default=[])
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    paths = args.path or changed_paths(args.root, args.since)
    result = plan(paths, args.root, args.mode, args.stage, args.app)
    if args.json:
        print(json.dumps(result, separators=(",", ":")))
    else:
        print("mode:", result["mode"], "changed:", len(paths))
        for t in result["tier_meta"]:
            print(f"  {t['tier']} {t['name']}: {t['what']}")
        print("selected:", json.dumps(result["selected"], separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
