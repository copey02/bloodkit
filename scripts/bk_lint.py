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
    "symbol empty_state empty_state_plain confirm primary_button secondary_button back_button forward_button",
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


# Calls that show a text of the app
WORDS = IDS | set("""
title subtitle text value note foot badge label section confirm cancel context_action inline_button swipe_leading
swipe_trailing option option_ex primary_button secondary_button empty_state empty_state_plain no_results loading alert toast
button_tinted search tabs sidebar_section large_title text_right text_center
""".split())
# Heuristics about cost and looks: reported as warnings, but they fail neither `--strict` nor `bk verify`. `bk audit --craft`
# looks at the finished pages and does fail for what these two guess.
ADVISORY = {"bk/raw-directional-symbol", "bk/draw-loop", "bk/draw-sort", "bk/draw-scan",
            "bk/grouped-buttons", "bk/prominent-contrast"}
SHORTHAND = re.compile(r"(?<![$\\])\$([A-Za-z_]\w*)(?=\.[A-Za-z_]|\[|\()")
BRACED = re.compile(r"\$\{(?:[^{}]|\{[^{}]*\})*\}")


def _header_end(tokens, pairs, i):
    """The `{` that opens a loop or conditional body."""
    while i < len(tokens) and tokens[i] != "{":
        i = pairs.get(i, i) + 1
    return i


def _data_loop(tokens, pairs, i):
    head = tokens[i + 1:_header_end(tokens, pairs, i + 1)]
    return any(t == "." and head[k + 1:k + 2] in (["len"], ["items"]) for k, t in enumerate(head))


def ensure_end(tokens, pairs, i):
    """Derived.ensure(key, { => ... }) only computes on a cache miss."""
    if tokens[i-1:i+2] != [".", "ensure", "("] or i + 1 not in pairs:
        return -1
    end = pairs[i + 1]
    # Blood also accepts `.ensure(key) { k => compute(k) }`.
    if (tokens[end+1:end+2] == ["{"] and end + 1 in pairs
            and "=>" in tokens[end+2:end+4]):
        return pairs[end + 1]
    return end


def pale(code):
    """The first `0xRRGGBB` of the code on which white has less than 4.5:1, and that contrast."""
    for color in re.findall(r"0x([0-9a-fA-F]{6})", code):
        rgb = [int(color[k:k+2], 16) / 255 for k in (0, 2, 4)]
        rgb = [v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4 for v in rgb]
        ratio = 1.05 / (sum(w * v for w, v in zip((.2126, .7152, .0722), rgb)) + .05)
        if ratio < 4.5:
            return color.upper(), ratio


def boxed(tokens, pairs, open_, at):
    """Whether another row is always in the same section as the call `at`: `open_` is the `{` of `{ s => ... }`."""
    name, end = tokens[open_ + 1], pairs[open_]
    around = [k for k in range(open_ + 1, at) if tokens[k] == "{" and pairs.get(k, -1) > at]
    for j in range(open_ + 3, end):
        if j == at or tokens[j-2:j] != [name, "."] or tokens[j+1:j+2] not in (["("], ["{"]):
            continue
        # A row in a branch or loop of its own may not be there
        if all(k in around for k in range(open_ + 1, j) if tokens[k] == "{" and pairs.get(k, -1) > j):
            return True
    return False


def functions(parsed):
    """Cross-file table: what each app function loops over, sorts and calls."""
    table = {}
    for tokens, _, pairs in parsed.values():
        for i, t in enumerate(tokens):
            if t != "fn" or i + 2 >= len(tokens):
                continue
            method = tokens[i + 2] == "."
            at = i + 3 if method else i + 1
            if at >= len(tokens):
                continue
            name, k = tokens[at], at + 1
            while k < len(tokens) and tokens[k] != "(":
                k += 1
            if k not in pairs:
                continue
            body = pairs[k] + 1
            while body < len(tokens) and tokens[body] != "{":
                body = pairs.get(body, body) + 1
            if body not in pairs or name == "draw":
                continue
            info = {"method": method, "loop": False, "sort": False, "calls": set()}
            memoized = -1
            for j in range(body + 1, pairs[body]):
                if tokens[j] == "ensure":
                    memoized = max(memoized, ensure_end(tokens, pairs, j))
                if j <= memoized:
                    continue
                if tokens[j] in ("for", "while") and _data_loop(tokens, pairs, j):
                    info["loop"] = True
                elif tokens[j + 1:j + 2] == ["("]:
                    if tokens[j] in ("sort", "sort_by") and tokens[j - 1] == ".":
                        info["sort"] = True
                    else:
                        info["calls"].add((tokens[j], tokens[j - 1] == "."))
            table[name] = info
    return table


def reaches(table, name, method, depth=3, seen=()):
    """"sort", "scan" or None for work reachable through local calls."""
    info = table.get(name)
    if not info or info["method"] != method or name in seen:
        return None
    if info["sort"]:
        return "sort"
    found = "scan" if info["loop"] else None
    if depth > 1:
        for callee, dotted in info["calls"]:
            below = reaches(table, callee, dotted, depth - 1, (*seen, name))
            if below == "sort":
                return "sort"
            found = found or below
    return found


def scan(path, source, parsed, uses, symbols, funcs=None):
    t, offsets, pairs = parsed
    scopes, seen, draw = [], set(), -1
    before_else, after_else = {}, {}
    funcs = functions({path: parsed}) if funcs is None else funcs
    start_draw, memoized, reported = -1, -1, set()
    lines = source.split("\n")
    sections = []
    # Buttons that BloodKit fills with the tint
    filled = "prominent_button" in uses or "empty_state" in uses or {"button_row", "Primary"} <= uses

    def allowed(rule):
        line = source.count("\n", 0, offsets[i])
        return any(f"bk-lint: allow {rule}" in text for text in lines[max(0, line - 1):line + 1])

    def warn(rule, message, fix):
        offset = offsets[i]
        return diagnostic("bloodkit", "bk/" + rule, message, str(path),
                          source.count("\n", 0, offset) + 1,
                          offset - source.rfind("\n", 0, offset), fix, "warning")

    for i, method in enumerate(t):
        while scopes and i >= scopes[-1][0]:
            scopes.pop()
        # Both arms inherit the IDs before the if. Afterward either arm may have run.
        if method == "if":
            then = _header_end(t, pairs, i + 1)
            other = pairs.get(then, len(t)) + 1
            if t[other:other+2] == ["else", "{"] and other + 1 in pairs:
                before_else[other] = seen.copy()
        if i in before_else:
            after_else[pairs[i + 1]] = seen
            seen = before_else.pop(i)
        if i in after_else:
            seen.update(after_else.pop(i))
        if method == "fn":
            seen.clear()
        if method == "fn" and i + 1 < len(t) and (t[i+1] == "draw" or t[i+1].endswith("_draw")):
            body = pairs.get(i + 2, i) + 1
            draw = pairs.get(body, -1)
            start_draw = body
        if start_draw < i < draw:
            if t[i:i+5] == [".", "emitted", ".", "push", "("] and not allowed("draw-emitted-push"):
                yield warn("draw-emitted-push", "Repeated draw can enqueue duplicate messages", "Use app.emit_once or handle the event in on")
            if (t[i:i+4] == ["app", ".", "inputs", "."] and i+4 < len(t)
                    and t[i+4] not in {"in_background", "entered_background", "entered_foreground"}
                    and not allowed("internal-inputs-in-draw")):
                yield warn("internal-inputs-in-draw", "Undocumented frame input " + t[i+4], "Use a public binding or event handler")
        if (method in ('"chevron.left"', '"chevron.right"') and not allowed("raw-directional-symbol")
                and not any(t[j] == "ui_icon_for_dir" and pairs.get(j+1, -1) > i for j in range(i-1, -1, -1))):
            yield warn("raw-directional-symbol", "Directional symbol may point the wrong way in RTL",
                       "Use chevron.backward or chevron.forward, which the system mirrors too")
        if method.startswith('"') and not (i and t[i-1] == "r" and offsets[i-1] + 1 == offsets[i]):
            hit = SHORTHAND.search(BRACED.sub(lambda m: " " * len(m[0]), method))
            if hit:
                full = re.match(r"[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*", method[hit.start(1):])[0]
                yield warn("interp-shorthand", f'"${hit[1]}" interpolates `{hit[1]}` only; the rest is literal text',
                           f"Write ${{{full}}}")
        if method == "ensure":
            memoized = max(memoized, ensure_end(t, pairs, i))
        if start_draw < i < draw and i > memoized:
            finding = None
            if method in ("for", "while") and _data_loop(t, pairs, i):
                finding = ("draw-loop", "Data-sized loop runs on every draw",
                           "Compute it in `on`, or memoize with Derived.ensure")
            elif t[i+1:i+2] == ["("] and method in ("sort", "sort_by") and t[i-1] == ".":
                finding = ("draw-sort", "Sort runs on every draw", "Sort in `on`, or memoize with Derived.ensure")
            elif t[i+1:i+2] == ["("]:
                work = reaches(funcs, method, t[i-1] == ".")
                if work and method not in reported:
                    reported.add(method)
                    what = "sorts" if work == "sort" else "loops over your data"
                    finding = ("draw-sort" if work == "sort" else "draw-scan", f"`{method}` {what} on every draw",
                               f"Memoize `{method}` with Derived.ensure, or compute it in `on`")
            if finding and not allowed(finding[0]):
                yield warn(*finding)
        if t[i:i+2] == ["enum", "Msg"] and i+2 in pairs:
            for variant in arguments(t, pairs, i+2):
                name = variant.partition("(")[0]
                if name and name not in uses:
                    yield warn("unused-msg", f"Msg.{name} is never constructed", "Send it or remove the variant")
        if i < draw and method in ("data", "win") and t[i+1:i+2] == ["."] and t[i+3:i+4] == ["="]:
            if t[i+4:i+6] != [".", "Some"]:
                yield warn("draw-state-write", "State assignment during draw", "Move the mutation into on")
        while sections and i >= sections[-1][0]:
            sections.pop()
        if (sections and method in ("button_row", "prominent_button", "prominent_button_tinted")
                and t[i-2:i] == [t[sections[-1][1] + 1], "."] and not allowed("grouped-buttons")):
            if method == "button_row":
                yield warn("grouped-buttons", "Buttons side by side in a form's box",
                           "Put them in the page's toolbar, or make them rows with s.button")
            elif boxed(t, pairs, sections[-1][1], i):
                yield warn("grouped-buttons", "A prominent button among the rows of a form",
                           "Make it the page's .Primary toolbar button, or give it a section of its own")
        if i < 2 or t[i-1] != "." or t[i+1:i+2] != ["("] or i+1 not in pairs:
            continue
        receiver = t[i-2]
        args = list(arguments(t, pairs, i+1))
        end = pairs[i+1] + 1
        first = args[0] if args else ""
        if method in IDS and first.startswith('"'):
            key = (scopes[-1][0] if scopes else None, first)
            if re.search(r"(?<!\$)\$[\w{]", first):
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
        if method in WORDS and any(re.search(r'[^\W\d_}]\.\.\."$|\}\.\.\."$', a) for a in args) and not allowed("ascii-ellipsis"):
            yield warn("ascii-ellipsis", "Three full stops in a text people read", "Write “…”")
        if method == "section" and end in pairs and t[end] == "{" and t[end+2:end+3] == ["=>"]:
            sections.append((pairs[end], end))
        if not allowed("prominent-contrast"):
            code = ""
            if method == "prominent_button_tinted" and len(args) > 3:
                code = args[3]
            elif method == "tint" and receiver == "app" and filled:
                known = re.findall(rf"\blet\s+{first}\s*=([^\n]*)", source[:offsets[i]]) if first.isidentifier() else []
                code = known[-1] if known else first
            hit = pale(code)
            if hit:
                yield warn("prominent-contrast", "White on #%s has %.1f:1, less than 4.5:1" % hit,
                           "Choose a darker colour, or give the button one of its own with s.prominent_button_tinted")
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
    parser.add_argument("--allow-warnings", action="store_true")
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
        funcs = functions(parsed)
        for path, source in files.items():
            findings.extend(scan(path, source, parsed[path], uses, symbols, funcs))
        blocking = {"error", "warning"} if args.strict or not args.allow_warnings else {"error"}
        stages.append(dict(name="lint " + str(root),
                           ok=not any(d["severity"] in blocking and d["code"] not in ADVISORY
                                      for d in findings[start:])))
    if not roots:
        findings.append(diagnostic("lint", "no-package", "Specify an app directory with --app"))
    status = int(not roots or any(not stage["ok"] for stage in stages))
    try:
        import trace_dx
        trace_dx.command("lint", findings, status == 0)
    except ImportError:
        pass
    if args.json:
        report("lint", stages, findings, status)
    for d in findings:
        loc = "{file}:{line}:{column}".format(**d) if d["file"] and d["line"] else d.get("def", d["stage"])
        print(f"{loc}: {d['severity']} [{d['code']}] {d['message']}", d["fix"] or "")
    sys.exit(status)


if __name__ == "__main__":
    main()
