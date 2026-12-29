"""Blood AST findings plus conservative lexical checks on declarative calls."""
import argparse
import difflib
import json
from functools import lru_cache
from pathlib import Path
import plistlib
import re
import subprocess
import sys

from diagnostics import blood, diagnostic, report

CATALOG = Path("/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\w+|=>|==|\S', re.S)
SYMBOL = {name: pos for pos, names in enumerate([
    "badge empty_state empty_state_plain confirm primary_button secondary_button back_button forward_button",
    "context_action inline_button swipe_leading swipe_trailing option_ex artwork",
    "destination toolbar_button toolbar_button_disabled toolbar_menu prominent_button prominent_button_tinted button_ex",
    "link_row photo_row", "", "image_button hero_image_fit"
]) for name in names.split()}
CONTAINERS = set("page sheet cover destination detail pushed_page inspector settings_window".split())
IDS = CONTAINERS | set("""
collection adaptive_collection virtual_list grid grid_with_selection toolbar_button toolbar_button_disabled
toolbar_menu button button_ex canvas color_picker date_picker destructive_button image_button link_row photo_row
picker prominent_button prominent_button_tinted segmented slider stepper switch text_area text_field
text_field_secure text_field_submit time_picker
""".split())


@lru_cache(maxsize=1)
def catalog():
    return plistlib.loads(CATALOG.read_bytes())["symbols"] if CATALOG.exists() else {}


@lru_cache(maxsize=256)
def nearest(name):
    # Prune candidates by ratio upper bounds, falling back for distant names.
    for threshold in (.7, .4, 0):
        matches = difflib.get_close_matches(name, catalog(), n=1, cutoff=threshold)
        if matches:
            return matches[0]


def tokenize(source):
    tokens, offsets, stack, pairs = [], [], [], {}
    for m in TOKEN.finditer(source):
        t = m[0]
        if t.startswith(("//", "/*")):
            continue
        i = len(tokens)
        if t in ("(", "{", "["):
            stack.append(i)
        elif t in (")", "}", "]") and stack:
            pairs[stack.pop()] = i
        tokens.append(t)
        offsets.append(m.start())
    return tokens, offsets, pairs


def arguments(tokens, pairs, start):
    stop = pairs[start]
    i = first = start + 1
    while i < stop:
        if tokens[i] == ",":
            yield "".join(tokens[first:i])
            first = i + 1
        i = pairs.get(i, i) + 1
    if first < stop:
        yield "".join(tokens[first:stop])


def scan(path, source, parsed, uses, symbols):
    t, offsets, pairs = parsed
    scopes, seen, draw = [], set(), -1

    def warn(rule, message, fix):
        offset = offsets[i]
        return diagnostic("bloodkit", "bk/" + rule, message, str(path),
                          source.count("\n", 0, offset) + 1,
                          offset - source.rfind("\n", 0, offset), fix, "warning")

    for i, method in enumerate(t):
        while scopes and i >= scopes[-1][0]:
            scopes.pop()
        if method == "fn":
            seen.clear()
        if t[i:i+2] == ["fn", "draw"]:
            body = pairs.get(i + 2, i) + 1
            draw = pairs.get(body, -1)
        if t[i:i+2] == ["enum", "Msg"] and i+2 in pairs:
            for variant in arguments(t, pairs, i+2):
                name = variant.partition("(")[0]
                if name and name not in uses:
                    yield warn("unused-msg", f"Msg.{name} is never constructed", "Send it or remove the variant")
        if i < draw and method in ("data", "win") and t[i+1:i+2] == ["."] and t[i+3:i+4] == ["="]:
            if t[i+4:i+6] != [".", "Some"]:
                yield warn("draw-state-write", "State assignment during draw", "Move the mutation into on")
        if i < 2 or t[i-1] != "." or t[i+1:i+2] != ["("] or i+1 not in pairs:
            continue
        receiver = t[i-2]
        args = list(arguments(t, pairs, i+1))
        end = pairs[i+1] + 1
        first = args[0] if args else ""
        if method in IDS and first.startswith('"'):
            key = (scopes[-1][0] if scopes else None, first)
            if "${" in first:
                if method not in ("detail", "pushed_page") and (method in CONTAINERS or method.endswith(("list", "collection"))):
                    yield warn("unstable-id", f"Interpolated {method} ID {first}", "Use a stable container ID")
            elif key in seen:
                yield warn("duplicate-id", f"Duplicate ID {first}", "Choose a unique ID in this container")
            else:
                seen.add(key)
        if method in CONTAINERS and end in pairs and t[end] == "{":
            scopes.append((pairs[end], method))
            if method == "sheet" and not any(t[j:j+3] == [t[end+1], ".", "cancel"] for j in range(end+2, pairs[end])):
                yield warn("sheet-missing-cancel", "Sheet lacks a cancel action", "Bind cancel to a dismissal message")
        if method == "emit" and receiver == "app" and i < draw and (t[i-3] != "{" or pairs.get(i-3) == draw):
            yield warn("non-idempotent-emit", "Repeated draw can emit twice", "Guard the event or use app.emit_once")
        if method in ("tint", "set_tint_color") and receiver in ("app", "fx"):
            color = re.search(r"0x([0-9a-fA-F]{6})", first)
            if color and "is_light_mode" not in first and "is_light_mode" not in t[max(0,i-12):i]:
                rgb = [int(color[1][k:k+2], 16)/255 for k in (0, 2, 4)]
                if sum(w*v**2.2 for w, v in zip((.2126, .7152, .0722), rgb)) < .35:
                    yield warn("dark-tint", "Dark tint in both appearances", "Choose a lighter tint when !app.is_light_mode()")
        pos = SYMBOL.get(method)
        label = None
        if method == "confirm" and len(args) != 3:
            pos = None  # Effects.confirm takes a title, Sheet.confirm takes a symbol.
        if method == "canvas":
            label = 2
        elif method == "icon":
            pos, label = (0, None) if len(args) == 2 else (2, 1)
        elif method == "button" and len(args) >= 5:
            pos, label = (1, 2) if receiver == "n" else (2, 1)
        elif method == "inline_button":
            label = 0
        elif method in ("toolbar_button", "toolbar_button_disabled", "button_ex", "image_button"):
            label = 1
        elif method in ("primary_button", "secondary_button", "back_button", "forward_button"):
            label = 1
        elif method in ("image_fit", "image_ex", "hero_image_fit") and len(args) == 7:
            pos, label = 5, 6
        elif method in ("image", "image_tex", "image_ex", "image_fit", "image_tinted"):
            pos = 1 if len(args) in (2, 3) else 3
        if label is not None and label < len(args) and re.fullmatch(r'"\s*"', args[label]):
            yield warn("missing-ax-label", f"Empty {method} label", "Supply a descriptive VoiceOver label")
        if symbols and pos is not None and pos < len(args) and re.fullmatch(r'"[\w.\- ]+"', args[pos]):
            name = args[pos][1:-1]
            if name not in symbols:
                closest = nearest(name)
                yield warn("unknown-symbol", f"Unknown SF Symbol {name}", f"Use {closest}")


def main():
    parser = argparse.ArgumentParser(prog="bk lint")
    parser.add_argument("directory", nargs="?")
    parser.add_argument("--app")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--strict", action="store_true")
    args = parser.parse_args()
    target = args.app or args.directory
    roots = [Path(target)] if target else sorted(Path("examples").glob("*/package.blood"))
    if not target:
        roots = [p.parent for p in roots] or [p.parent for p in Path(".").glob("*/package.blood") if p.parent.name != "bloodkit"]
    findings, stages = [], []
    symbols = catalog()
    if not symbols:
        findings.append(diagnostic("bloodkit", "catalog", "CoreGlyphs unavailable, skipping SF Symbols", severity="note"))
    for root in roots:
        proc = subprocess.run(["blood", "lint", "--json", str(root)], capture_output=True, text=True)
        start = len(findings)
        try:
            items = list(blood(json.loads(proc.stdout), "blood.lint"))
        except ValueError:
            items = [diagnostic("blood.lint", "invalid-output", proc.stderr or proc.stdout or "No compiler output")]
        if proc.returncode and not items:
            items.append(diagnostic("blood.lint", "failed", proc.stderr or proc.stdout or "Compiler failed"))
        findings.extend(items)
        files = {p: p.read_text() for p in sorted((root / "src").rglob("*.blood"))}
        parsed = {p: tokenize(s) for p, s in files.items()}
        uses = set()
        for t, _, pairs in parsed.values():
            for j, v in enumerate(t):
                if j and t[j-1] == ".":
                    # A match arm handles a message without constructing it.
                    after = pairs.get(j+1, j) + 1 if t[j+1:j+2] == ["("] else j+1
                    if t[after:after+1] != ["=>"]:
                        uses.add(v)
        for path, source in files.items():
            findings.extend(scan(path, source, parsed[path], uses, symbols))
        blocking = {"error", "warning"} if args.strict else {"error"}
        stages.append(dict(name="lint " + str(root),
                           ok=not any(d["severity"] in blocking for d in findings[start:])))
    if not roots:
        findings.append(diagnostic("lint", "no-package", "Specify an app directory with --app"))
    status = int(not roots or any(not stage["ok"] for stage in stages))
    if args.json:
        report("lint", stages, findings, status)
    for d in findings:
        loc = "{file}:{line}:{column}".format(**d) if d["file"] else d["stage"]
        print(f"{loc}: {d['severity']} [{d['code']}] {d['message']}", d["fix"] or "")
    sys.exit(status)


if __name__ == "__main__":
    main()
