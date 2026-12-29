#!/usr/bin/python3
"""Read-only index and printer for BloodKit's compiler-verified recipe packages."""
import argparse
import difflib
import json
import os
from pathlib import Path
import sys


ENVIRON, CWD = None, None  # bkd sets those of the client that asked


def environ():
    return os.environ if ENVIRON is None else ENVIRON


def here():
    return Path(CWD or os.getcwd()).resolve()


def record(action, query, hit, found=None):
    try:
        import trace_dx
        trace_dx.lookup("recipe", action, query, hit, found, str(here()))
    except ImportError:
        pass


def find_root():
    if environ().get("BK_RECIPES_DIR"):
        return (here() / environ()["BK_RECIPES_DIR"]).resolve()
    env = environ().get("BK_VERIFY_WORKSPACE")
    starts = [Path(env).resolve()] if env else []
    starts.append(here())
    for start in starts:
        for at in [start, *start.parents]:
            if (at / "workspace.blood").exists():
                candidate = at / "recipes"
                if (candidate / "manifest.json").exists():
                    return candidate
    home = Path(__file__).resolve().parent.parent
    return home / "recipes"


def load_recipes():
    root = find_root()
    manifest = json.loads((root / "manifest.json").read_text())
    recipes = manifest.get("recipes", [])
    return root, manifest, recipes


def code_lines(root, recipe):
    total = 0
    for rel in recipe.get("files", ["src/state.blood", "src/draw.blood"]):
        try:
            text = (root / recipe["id"] / rel).read_text()
        except OSError:
            continue
        for line in text.splitlines():
            stripped = line.strip()
            if stripped and not stripped.startswith("//"):
                total += 1
    return total


def format_line(root, recipe):
    return f"{recipe['id']} — {recipe['use_when']} ({code_lines(root, recipe)})"


def score(recipe, terms, text=None):
    total = 0
    rid = recipe["id"].lower()
    title = recipe.get("title", "").lower()
    use_when = recipe.get("use_when", "").lower()
    keywords = [k.lower() for k in recipe.get("keywords", [])]
    for term in terms:
        if term == rid:
            total += 100
        elif rid.startswith(term):
            total += 40
        elif term in rid:
            total += 30
        if term in keywords:
            total += 20
        elif any(term in kw or kw in term for kw in keywords):
            total += 14
        if term in use_when:
            total += 8
        if term in title:
            total += 6
        if text and term in text:
            total += 3
    return total


def cmd_list(args):
    root, manifest, recipes = load_recipes()
    if args.query:
        terms = [t.lower() for t in " ".join(args.query).split() if t]
        scored = []
        for i, recipe in enumerate(recipes):
            body = ""
            for rel in recipe.get("files", []):
                try:
                    body += (root / recipe["id"] / rel).read_text()
                except OSError:
                    pass
            s = score(recipe, terms, body.lower())
            if s > 0:
                scored.append((s, i, recipe))
        scored.sort(key=lambda item: (-item[0], item[1]))
        chosen = [recipe for _, _, recipe in scored[:3]]
        record("list", " ".join(args.query), chosen, chosen[0]["id"] if chosen else None)
        if not chosen:
            ids = [r["id"] for r in recipes]
            near = difflib.get_close_matches(" ".join(args.query), ids, n=2)
            if not near:
                near = [r["id"] for r in recipes[:2]]
            print(f"no recipe for '{' '.join(args.query)}'; try: {', '.join(near)}", file=sys.stderr)
            return 1
    else:
        chosen = recipes
    if args.json:
        print(json.dumps([{"id": r["id"], "title": r["title"], "use_when": r["use_when"],
                           "lines": code_lines(root, r)} for r in chosen], separators=(",", ":")))
        return 0
    for recipe in chosen:
        print(format_line(root, recipe))
    return 0


def app_namespace():
    at = here()
    for candidate in [at, *at.parents]:
        if (candidate / "bk.json").exists() and (candidate / "workspace.blood").exists():
            try:
                name = json.loads((candidate / "bk.json").read_text()).get("app")
                if name:
                    return name
            except (ValueError, OSError):
                pass
    return None


def cmd_show(args):
    root, manifest, recipes = load_recipes()
    ids = [r["id"] for r in recipes]
    target = args.id
    matches = [r for r in recipes if r["id"] == target] or [r for r in recipes if r["id"].startswith(target)]
    record("show", target, len(matches) == 1, matches[0]["id"] if len(matches) == 1 else None)
    if not matches:
        near = difflib.get_close_matches(target, ids, n=1) or \
            [max(ids, key=lambda i: difflib.SequenceMatcher(None, target, i).ratio())]
        print(f"unknown recipe '{target}'; did you mean {near[0]}?", file=sys.stderr)
        return 1
    if len(matches) > 1:
        print(f"'{target}' is ambiguous: {', '.join(r['id'] for r in matches)}", file=sys.stderr)
        return 1
    recipe = matches[0]
    rid = recipe["id"]
    folder = root / rid
    if args.path:
        print(folder)
        return 0
    ns = args.namespace or app_namespace()
    old_ns = "recipe_" + rid.replace("-", "_")
    files = []
    for rel in recipe.get("files", ["src/state.blood", "src/draw.blood"]):
        source = (folder / rel).read_text().replace("\r\n", "\n")
        if ns:
            source = source.replace(f"namespace {old_ns}", f"namespace {ns}", 1)
        files.append({"path": rel, "source": source})
    if args.json:
        print(json.dumps({"id": rid, "title": recipe["title"], "use_when": recipe["use_when"],
                          "namespace": ns or old_ns, "lines": code_lines(root, recipe),
                          "files": files}, separators=(",", ":")))
        return 0
    out = []
    for item in files:
        out.append(f"// recipes/{rid}/{item['path']}\n")
        out.append(item["source"])
        if not item["source"].endswith("\n"):
            out.append("\n")
    sys.stdout.write("".join(out))
    return 0


def main(argv=None, cwd=None, env=None):
    global CWD, ENVIRON
    CWD, ENVIRON = cwd, env
    parser = argparse.ArgumentParser(prog="bk recipe")
    sub = parser.add_subparsers(dest="action")
    p_list = sub.add_parser("list")
    p_list.add_argument("query", nargs="*")
    p_list.add_argument("--json", action="store_true")
    p_show = sub.add_parser("show")
    p_show.add_argument("id")
    p_show.add_argument("--path", action="store_true")
    p_show.add_argument("--namespace")
    p_show.add_argument("--json", action="store_true")
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return int(exc.code or 2)
    if args.action == "list":
        return cmd_list(args)
    if args.action == "show":
        return cmd_show(args)
    parser.print_usage(sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
