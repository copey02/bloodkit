"""Enrich Blood compiler diagnostics with receiver types, signatures, suggestions and edits.

Works with the pinned Blood 0.0.25 compiler, which reports one diagnostic per definition
and strips closure receiver types from `dot_call`. The index is cached from
`blood map bloodkit --docs --json` at `.build/bk_api_index.json`.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from diagnostics import blood, diagnostic

ALIASES = dict(app="App", p="Page", d="Destination", c="Collection", r="Row",
               f="Form", s="Section", sh="Sheet", fx="Effects", m="Menu", n="NowPlaying",
               g="GridItem", a="Accessory", cv="CanvasScope", i="AdaptiveItem", b="ButtonRow",
               w="Worker")
OWNER_PRIORITY = {name: i for i, name in enumerate(
    "App Page Destination Collection Row Section Form Sheet Cover Effects Menu MenuBarScope "
    "GridItem AdaptiveItem Accessory NowPlaying CanvasScope ButtonRow NowMenu NavPath SelectionSet Worker".split())}
CLOSURE_BY_METHOD = {}
SYNONYMS = {
    "heading": ["title"], "header": ["title"], "primary": ["title"], "label": ["title", "text_field"],
    "subtext": ["subtitle"], "detail": ["subtitle"], "description": ["subtitle"],
    "tap": ["on_tap"], "click": ["on_tap"], "on_click": ["on_tap"], "on_press": ["on_tap"],
    "on_select": ["on_tap"], "action": ["on_tap"], "double_click": ["on_double_tap"],
    "on_double_click": ["on_double_tap"], "text_fild": ["text_field"], "textfield": ["text_field"],
    "text_input": ["text_field"], "field": ["text_field"], "input": ["text_field"],
    "toggle": ["switch"], "dropdown": ["picker"], "select": ["picker"], "segmented_control": ["segmented"],
    "slider_field": ["slider"], "number_picker": ["stepper"], "text_view": ["text_area"],
    "multiline": ["text_area"], "datepicker": ["date_picker"], "timepicker": ["time_picker"],
    "colorpicker": ["color_picker"], "toast": ["notice"], "snackbar": ["notice"], "banner": ["notice"],
    "haptic_feedback": ["haptic"], "vibrate": ["haptic"], "delay": ["after"], "timer": ["after"],
    "timeout": ["after"], "schedule": ["after"], "interval": ["every", "every_s"], "repeat": ["every", "every_s"],
    "fetch": ["net_get"], "http_get": ["net_get"], "request": ["net_get"], "get_json": ["net_get"],
    "post_json": ["net_post_json"], "dialog": ["alert", "confirm"], "modal": ["alert", "confirm"],
    "popup": ["alert", "confirm"], "items": ["virtual_list", "collection"], "list": ["virtual_list", "collection"],
    "table": ["virtual_list", "collection"], "delete": ["swipe_trailing"], "swipe_delete": ["swipe_trailing"],
    "navigate": ["active_destination", "destination"], "go": ["active_destination", "destination"],
    "route": ["destination"], "push": ["pushed_page", "nav_path"], "tab": ["destination"],
    "add": ["toolbar_button"], "icon_name": ["icon"], "chevron_show": ["chevron"],
    "save": ["save_data", "save_json", "save_file"], "load": ["load_data", "load_json"],
    "notification": ["notify"], "send_notification": ["notify"], "cancel_notification": ["notify_cancel"],
}
TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\w+|=>|==|\S', re.S)


def workspace_root(start=None):
    at = Path(start or os.getcwd()).resolve()
    for candidate in [at, *at.parents]:
        if (candidate / "workspace.blood").exists():
            return candidate
    return at


# --- API index -------------------------------------------------------------

def _index_path(root):
    return Path(root) / ".build" / "bk_api_index.json"


def load_index(root=None, refresh=False):
    root = Path(root or workspace_root())
    path = _index_path(root)
    if path.exists() and not refresh:
        try:
            data = json.loads(path.read_text())
            if data.get("owners") and data.get("closures") is not None:
                _remember_closures(data)
                return data
        except (ValueError, OSError):
            pass
    raw = subprocess.check_output(["blood", "map", "bloodkit", "--docs", "--json"], cwd=root)
    mapped = json.loads(raw)
    owners, closures = {}, {}
    for item in mapped.get("sigs", []):
        name = item.get("name", "")
        if item.get("visibility") != "pub" or item.get("kind") != "fn":
            continue
        parts = name.split(".")
        if len(parts) == 3 and parts[0] == "bloodkit" and parts[1][:1].isupper():
            owner, member = parts[1], parts[2]
            owners.setdefault(owner, {})[member] = {"sig": item["sig"], "doc": item.get("doc")}
            match = re.search(r"body:\s*\(mut\s+(\w+)", item["sig"])
            if match:
                closures[owner + "." + member] = match.group(1)
    data = {"schema": 1, "owners": owners, "closures": closures, "aliases": ALIASES}
    try:
        path.parent.mkdir(exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, separators=(",", ":")))
        os.replace(tmp, path)
    except OSError:
        pass
    _remember_closures(data)
    return data


def _remember_closures(index):
    global CLOSURE_BY_METHOD
    CLOSURE_BY_METHOD = {}
    for key, owner in index.get("closures", {}).items():
        method = key.split(".")[-1]
        CLOSURE_BY_METHOD.setdefault(method, set()).add(owner)


# --- Source tokens and receiver inference ---------------------------------

def tokenize(source):
    tokens, offsets, stack, pairs, revpairs = [], [], [], {}, {}
    for match in TOKEN.finditer(source):
        text = match.group(0)
        if text.startswith(("//", "/*")):
            continue
        i = len(tokens)
        if text in ("(", "{", "["):
            stack.append(i)
        elif text in (")", "}", "]") and stack:
            opener = stack.pop()
            pairs[opener] = i
            revpairs[i] = opener
        tokens.append(text)
        offsets.append(match.start())
    return tokens, offsets, pairs, revpairs


def closure_params(tokens, open_idx):
    """([names], [first token of each parameter]) for `{ move a, b: T => ...`."""
    names, starts, expect = [], [], True
    for i in range(open_idx + 1, min(open_idx + 40, len(tokens))):
        t = tokens[i]
        if t == "=>":
            return names, starts
        if t == ",":
            expect = True
        elif expect:
            if t in ("move", "mut", "view"):
                starts.append(i)
                expect = "named"
            elif re.fullmatch(r"[A-Za-z_]\w*", t):
                if expect is True:
                    starts.append(i)
                names.append(t)
                expect = False
            else:
                break
            if expect == "named":
                if i + 1 >= len(tokens) or not re.fullmatch(r"[A-Za-z_]\w*", tokens[i + 1]):
                    break
        elif t not in (":", ".", "<", ">") and not re.fullmatch(r"[A-Za-z_]\w*", t):
            break
    return [], []


class Source:
    def __init__(self, path, text):
        self.path = path
        self.text = text
        self.bytes = text.encode("utf-8")
        self.tokens, self.offsets, self.pairs, self.revpairs = tokenize(text)
        self.line_starts = [0] + [m.end() for m in re.finditer("\n", text)]
        self.bindings = []
        for i, tok in enumerate(self.tokens):
            if tok != "{":
                continue
            for name in closure_params(self.tokens, i)[0]:
                self.bindings.append((i, self.pairs.get(i, len(self.tokens)), name))

    def offset_at(self, line, column):
        if line is None:
            return 0
        line = max(1, int(line))
        base = self.line_starts[min(line - 1, len(self.line_starts) - 1)]
        # The compiler counts columns in UTF-8 bytes.
        rest = self.text[base:base + max(0, int(column or 1) - 1)].encode("utf-8")
        return base + len(rest[:max(0, int(column or 1) - 1)].decode("utf-8", "ignore"))

    def token_index_at(self, offset):
        lo, hi = 0, len(self.offsets)
        while lo < hi:
            mid = (lo + hi) // 2
            if self.offsets[mid] <= offset:
                lo = mid + 1
            else:
                hi = mid
        return max(0, lo - 1)

    def line_text(self, offset):
        start = self.text.rfind("\n", 0, offset) + 1
        end = self.text.find("\n", offset)
        if end < 0:
            end = len(self.text)
        return start, end, self.text[start:end]

    def builder_of_binding(self, open_idx):
        j = open_idx - 1
        if j < 0:
            return None, None, j
        if self.tokens[j] == ")":
            open_paren = self.revpairs.get(j)
            if open_paren is None:
                return None, None, j
            j = open_paren - 1
        if j < 0 or not re.fullmatch(r"[A-Za-z_]\w*", self.tokens[j]):
            return None, None, j
        method_idx = j
        if j - 2 >= 0 and self.tokens[j - 1] == ".":
            return self.tokens[j - 2], self.tokens[method_idx], method_idx
        return None, self.tokens[method_idx], method_idx


def _owner_from_type(text):
    text = text.strip()
    text = text.replace("bloodkit.", "")
    match = re.match(r"([A-Z][A-Za-z0-9_]*)", text)
    return match.group(1) if match else None


def infer_var_owner(source, var, token_idx, index, depth=0):
    owners = index.get("owners", {})
    # 1. Enclosing builder closure parameter.
    matches = [b for b in source.bindings if b[2] == var and b[0] < token_idx < b[1]]
    if matches and depth < 8:
        open_idx, _, _ = max(matches, key=lambda b: b[0])
        receiver, method, method_idx = source.builder_of_binding(open_idx)
        if method:
            recv_owner = None
            if receiver:
                recv_owner = infer_var_owner(source, receiver, method_idx, index, depth + 1)[0]
            closure = index.get("closures", {}).get((recv_owner + "." if recv_owner else "") + method)
            if closure is None and recv_owner is None:
                guesses = CLOSURE_BY_METHOD.get(method, set())
                if len(guesses) == 1:
                    closure = next(iter(guesses))
            if closure and closure in owners:
                label = (recv_owner + "." if recv_owner else "") + method
                return closure, f"{label} closure param `{var}`"
    # 2. Typed parameter or local binding (`var: Owner` / `let var: Owner`).
    offset = source.offsets[min(token_idx, len(source.offsets) - 1)] if source.offsets else 0
    pattern = re.compile(r"\b" + re.escape(var) + r"\s*:\s*(?:bloodkit\.)?([A-Z][A-Za-z0-9_]*)")
    last = None
    for match in pattern.finditer(source.text):
        if match.start() <= offset:
            last = match
    if last and last.group(1) in owners:
        kind = "typed parameter" if "fn " in source.text[max(0, last.start() - 200):last.start()] else "typed binding"
        return last.group(1), f"{kind} `{var}: {last.group(1)}`"
    # 3. Receiver chain such as `win.path` / `win.selected`.
    if token_idx >= 2 and source.tokens[token_idx - 1] == ".":
        chain = source.tokens[token_idx - 2] + "." + var
        special = {"win.path": "NavPath", "win.selected": "SelectionSet", "win.tab": None}
        if chain in special and special[chain] in owners:
            return special[chain], f"`{chain}`"
    # 4. Conventional receiver aliases.
    if var in ALIASES and ALIASES[var] in owners:
        return ALIASES[var], f"convention alias `{var}`"
    return None, None


# --- Edit distance and suggestions ----------------------------------------

def damerau_levenshtein(a, b):
    a, b = a.lower(), b.lower()
    n, m = len(a), len(b)
    if not n:
        return float(m)
    if not m:
        return float(n)
    prev2 = None
    prev = list(range(m + 1))
    for i in range(1, n + 1):
        cur = [float(i)] + [0.0] * m
        for j in range(1, m + 1):
            cost = 0.0 if a[i - 1] == b[j - 1] else 1.0
            cur[j] = min(prev[j] + 1.0, cur[j - 1] + 1.0, prev[j - 1] + cost)
            if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:
                cur[j] = min(cur[j], prev2[j - 2] + 1.0)
        prev2, prev = prev, cur
    return prev[m]


def _common_prefix(a, b):
    n = 0
    for x, y in zip(a, b):
        if x != y:
            break
        n += 1
    return n


def suggest_members(owner, member, index):
    owners = index.get("owners", {})
    methods = owners.get(owner, {})
    if not methods:
        return [], []
    candidates = {}
    synonym_targets = [c for c in SYNONYMS.get(member, []) if c in methods]
    for target in synonym_targets:
        candidates[target] = {"distance": 0.25, "via": "synonym"}
    max_dist = max(1, int(len(member) * 0.4) + 1)
    for name in methods:
        if name == member:
            continue
        if abs(len(name) - len(member)) > max(2, int(len(member) * 0.34)):
            continue
        dist = damerau_levenshtein(member, name)
        if dist <= max_dist and (name not in candidates or dist < candidates[name]["distance"]):
            candidates[name] = {"distance": dist, "via": "typo"}
    ranked = sorted(candidates.items(), key=lambda kv: (kv[1]["distance"], -_common_prefix(kv[0], member), kv[0]))
    suggestions = []
    for name, info in ranked[:3]:
        meta = methods[name]
        machine = info["distance"] <= 1.0 or (info["via"] == "synonym" and len(synonym_targets) == 1)
        suggestions.append({
            "member": name,
            "owner": owner,
            "signature": meta["sig"],
            "doc": meta.get("doc"),
            "distance": info["distance"],
            "via": info["via"],
            "applicability": "machine" if machine else "maybe",
        })
    cross = []
    for other, other_methods in sorted(owners.items(), key=lambda kv: OWNER_PRIORITY.get(kv[0], 99)):
        if other != owner and member in other_methods:
            meta = other_methods[member]
            cross.append({
                "member": other + "." + member,
                "owner": other,
                "name": member,
                "signature": meta["sig"],
                "doc": meta.get("doc"),
                "applicability": "maybe",
                "cross_owner": True,
                "hint": f"{member} belongs on {other}, not {owner}",
            })
    return cross, suggestions


# --- Per-diagnostic enrichment --------------------------------------------

def _file_source(root, rel, cache):
    if not rel:
        return None
    if rel in cache:
        return cache[rel]
    path = Path(rel)
    if not path.is_absolute():
        path = Path(root) / rel
    try:
        text = path.read_bytes().decode("utf-8", "replace")
        src = Source(str(path), text)
    except OSError:
        src = None
    cache[rel] = src
    return src


def _ident_edit(rel, src, start, end, replacement):
    return {"file": rel, "start_byte": len(src.text[:start].encode("utf-8")),
            "end_byte": len(src.text[:end].encode("utf-8")), "replacement": replacement}


def _with_location(edit, src, start):
    edit = dict(edit)
    line = src.text.count("\n", 0, start) + 1
    edit["line"] = line
    edit["col_start"] = start - src.text.rfind("\n", 0, start)
    edit["col_end"] = edit["col_start"] + (len(src.text) and 0)
    return edit


def _attach_owner_members(finding, owner, index):
    methods = index.get("owners", {}).get(owner, {})
    if methods:
        finding["valid_members"] = sorted(methods)


def _enrich_dot_call(d, src, rel, index, anchor):
    message = d.get("message", "")
    typed = re.search(r"on `([\w.]*?)\.?([A-Z][A-Za-z0-9_]*)(?:<[^>]*>)?`", message)
    if "on `" in message:
        m = re.search(r"on `(?:[\w.]+\.)?([A-Z][A-Za-z0-9_]*)(?:<[^>]*>)?`", message)
        typed = m
    m = (re.search(r"no method `\.?(\w+)`", message)
         or re.search(r"dot_call:\s*(\w+)\s*\(", message)
         or re.match(r"\s*(\w+)\s*\(", message))
    if not m:
        return None
    member = m.group(1)
    # Locate `.member` at or near the anchor (the compiler points at the receiver).
    line_start, line_end, line = src.line_text(anchor)
    rel_in_line = max(0, anchor - line_start)
    search = line[rel_in_line:]
    call = re.search(r"\.\s*(" + re.escape(member) + r")\b", search)
    if call:
        dot_abs = line_start + rel_in_line + call.start()
    else:
        call = re.search(r"\.\s*(" + re.escape(member) + r")\b", src.text)
        if not call:
            return None
        dot_abs = call.start()
    ident_start = src.text.find(member, dot_abs)
    ident_end = ident_start + len(member)
    before = src.text[:dot_abs]
    recv_match = re.search(r"([A-Za-z_]\w*)\s*$", before)
    receiver_name = recv_match.group(1) if recv_match else None
    owner, inferred_from = None, None
    if typed:
        owner = typed.group(1)
        if owner in index.get("owners", {}):
            inferred_from = "compiler receiver type"
    if owner is None and receiver_name:
        tok_idx = src.token_index_at(src.text.find(receiver_name, recv_match.start()) if recv_match else dot_abs)
        owner, inferred_from = infer_var_owner(src, receiver_name, tok_idx, index)
    if owner is None:
        return None
    d["receiver"] = {"owner": owner, "inferred_from": inferred_from or "receiver inference",
                     "variable": receiver_name}
    _attach_owner_members(d, owner, index)
    cross, suggestions = suggest_members(owner, member, index)
    all_suggestions = cross + suggestions
    edits = []
    for s in all_suggestions:
        if s.get("cross_owner"):
            continue
        edit = _ident_edit(rel, src, ident_start, ident_end, s["member"])
        entry = {"file": edit["file"], "start_byte": edit["start_byte"], "end_byte": edit["end_byte"],
                 "replacement": edit["replacement"], "line": d.get("line"),
                 "col_start": (d.get("column") or 1) + (ident_start - anchor),
                 "col_end": (d.get("column") or 1) + (ident_end - anchor)}
        s["edit"] = entry
        if s["applicability"] == "machine":
            edits.append(edit)
    if all_suggestions:
        d["suggestions"] = all_suggestions
        top = all_suggestions[0]
        if top.get("cross_owner"):
            d["fix"] = top["hint"] + " — " + top["signature"]
            d["cross_owner_hint"] = top["hint"]
        else:
            d["fix"] = (f"did you mean {owner}.{top['member']}? — {top['signature']}")
            if top.get("doc"):
                d["fix"] += " — " + top["doc"]
    if edits:
        d["edits"] = edits
    return d


def _enrich_arity(d, src, rel, index, anchor):
    message = d.get("message", "")
    tok_idx = src.token_index_at(anchor)
    receiver_name = method = None
    recv_tok = tok_idx
    for delta in range(0, 6):
        i = tok_idx + delta
        if i + 3 < len(src.tokens) and re.fullmatch(r"[A-Za-z_]\w*", src.tokens[i]) \
                and src.tokens[i + 1] == "." and re.fullmatch(r"[A-Za-z_]\w*", src.tokens[i + 2]) \
                and src.tokens[i + 3] == "(":
            receiver_name, method, recv_tok = src.tokens[i], src.tokens[i + 2], i
            break
    if receiver_name is None:
        line_start, line_end, line = src.line_text(anchor)
        rel_col = max(0, anchor - line_start)
        calls = list(re.finditer(r"([A-Za-z_]\w*)\s*\.\s*([A-Za-z_]\w*)\s*\(", line))
        if not calls:
            return None
        call = min(calls, key=lambda m: abs(m.start() - rel_col))
        receiver_name, method = call.group(1), call.group(2)
        recv_tok = src.token_index_at(line_start + call.start(1))
    owner, inferred_from = infer_var_owner(src, receiver_name, recv_tok, index)
    if owner is None:
        return None
    meta = index.get("owners", {}).get(owner, {}).get(method)
    if not meta:
        return None
    d["receiver"] = {"owner": owner, "inferred_from": inferred_from or "receiver inference",
                     "variable": receiver_name}
    d["signature"] = meta["sig"]
    _attach_owner_members(d, owner, index)
    expected = re.search(r"expected (\d+) arguments?, got (\d+)", message)
    if expected:
        sig_call = meta["sig"].split("(", 1)[-1].rsplit(")", 1)[0]
        d["fix"] = f"{owner}.{method} expects {expected.group(1)} args, got {expected.group(2)} — {meta['sig']}"
        params = [p.strip() for p in sig_call.split(",") if p.strip()]
        if len(params) > int(expected.group(2)):
            missing = ", ".join(params[int(expected.group(2)):])
            d["missing_arguments"] = missing
    else:
        d["fix"] = meta["sig"]
    return d


def _enrich_unknown_field(d, src, rel, index, anchor):
    message = d.get("message", "")
    line_start, line_end, line = src.line_text(anchor)
    rel_col = max(0, anchor - line_start)
    field_name = None
    target = None
    variant = False
    if "no variant `" in message:
        variant = True
        m = re.search(r"no variant `(\w+)`", message)
        field_name = m.group(1) if m else None
        has = re.search(r"it has (.+)$", message)
        if has:
            names = re.findall(r"`(\w+)`", has.group(1))
            if names:
                dm = re.search(r"did you mean `(\w+)`", message)
                target = dm.group(1) if dm else min(names, key=lambda n: damerau_levenshtein(field_name or "", n))
    elif "no `" in message and "field on" in message:
        m = re.search(r"no `(\w+)` field", message)
        field_name = m.group(1) if m else None
        dm = re.search(r"did you mean `(\w+)`", message)
        if dm:
            target = dm.group(1)
        elif field_name in ("len", "is_empty"):
            target = field_name + "()"
    if not field_name:
        return None
    search = line[rel_col:]
    call = re.search(r"\.\s*(" + re.escape(field_name) + r")\b", search) or \
        re.search(r"\.\s*(" + re.escape(field_name) + r")\b", src.text)
    if not call:
        return None
    if search and call.start() >= 0 and src.text.find(call.group(0), anchor) >= 0:
        abs_dot = src.text.find(call.group(0), anchor)
        ident_start = abs_dot + call.group(0).find(field_name)
    else:
        abs_dot = call.start()
        ident_start = abs_dot + call.group(0).find(field_name)
    ident_end = ident_start + len(field_name)
    if variant:
        if target:
            edit = _ident_edit(rel, src, ident_start, ident_end, target)
            d["fix"] = f"did you mean `.{target}`?"
            d["suggestions"] = [{"member": target, "applicability": "machine", "edit": dict(edit, line=d.get("line"), col_start=0, col_end=0)}]
            if damerau_levenshtein(field_name, target) <= 1.0:
                d["edits"] = [edit]
        return d
    if target and target.endswith("()") and not line[ident_end - line_start:].lstrip().startswith("("):
        edit = _ident_edit(rel, src, ident_start, ident_end, target)
        d["fix"] = f"`{field_name}` is a method: write `.{field_name}()`"
        d["edits"] = [edit]
        return d
    if target:
        edit = _ident_edit(rel, src, ident_start, ident_end, target)
        d["fix"] = f"did you mean `.{target}`?"
        d["suggestions"] = [{"member": target, "applicability": "machine", "edit": dict(edit)}]
        d["edits"] = [edit]
    return d


def _enrich_cannot_mutate(d, src, rel, index, anchor):
    message = d.get("message", "")
    if "read borrow" not in message and "cannot be passed `mut`" not in message:
        return None
    def_name = (d.get("def") or "").split(".")[-1]
    if not def_name:
        dm = re.search(r"\(([\w.]+)\)", message)
        if dm:
            def_name = dm.group(1).split(".")[-1]
    fn_match = re.search(r"\bfn\s+" + re.escape(def_name) + r"\s*\(", src.text) if def_name else None
    if not fn_match:
        return None
    open_paren = src.text.find("(", fn_match.start())
    depth, i = 0, open_paren
    while i < len(src.text):
        if src.text[i] == "(":
            depth += 1
        elif src.text[i] == ")":
            depth -= 1
            if depth == 0:
                break
        i += 1
    if i >= len(src.text):
        return None
    close_paren = i
    current = src.text[open_paren + 1:close_paren]
    canonical = None
    if def_name == "draw":
        canonical = "mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>"
    elif def_name == "on":
        canonical = "mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>"
    if canonical and current.replace("\n", " ").strip() != canonical:
        edit = {"file": rel,
                "start_byte": len(src.text[:open_paren + 1].encode("utf-8")),
                "end_byte": len(src.text[:close_paren].encode("utf-8")),
                "replacement": canonical}
        d["edits"] = [edit]
        d["fix"] = f"signature: pub fn {def_name}({canonical})"
        return d
    # Generic function: find the receiver variable used at the error and add `mut` before its parameter.
    receiver = re.search(r"([A-Za-z_]\w*)\s*\.", src.text[anchor:])
    var = receiver.group(1) if receiver else None
    if var:
        pm = re.search(r"(?<!mut )\b" + re.escape(var) + r"\s*:", current)
        if pm:
            start = open_paren + 1 + pm.start()
            edit = {"file": rel, "start_byte": len(src.text[:start].encode("utf-8")),
                    "end_byte": len(src.text[:start].encode("utf-8")), "replacement": "mut "}
            d["edits"] = [edit]
            d["fix"] = f"declare `mut {var}: ...` in fn {def_name}"
            return d
    return None


def _enrich_dialect(d, src, rel, anchor):
    message = d.get("message", "")
    line_start, line_end, line = src.line_text(anchor)
    base = line_start
    rel_col = max(0, anchor - line_start)
    code = d.get("code", "")

    def near(regex, group=0):
        matches = list(re.finditer(regex, line))
        if not matches:
            return None
        return min(matches, key=lambda m: abs(m.start() - rel_col))

    if code == "old_syntax" or "`let mut`" in message:
        m = near(r"\blet\s+(mut\s+)")
        if m:
            start = base + m.start(1)
            end = base + m.end(1)
            d["edits"] = [_ident_edit(rel, src, start, end, "")]
            d["fix"] = "remove `mut`: locals are mutable by default"
            return d
    if "no `as` cast" in message or "as` cast" in message or re.search(r"\bas\s+(f32|f64|i8|i16|i32|i64|u8|u16|u32|u64|usize|isize)\b", line):
        m = near(r"([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*(?:\([^()\n]*\))?)\s+as\s+([A-Za-z_]\w*)")
        if m:
            target = m.group(2)
            mapping = {"f64": "to_f64", "f32": "to_f32", "i64": "to_i64", "i32": "to_i32",
                       "u64": "to_u64", "u32": "to_u32", "i16": "to_i16", "u16": "to_u16",
                       "i8": "to_i8", "u8": "to_u8", "usize": "to_u64", "isize": "to_i64"}
            start = base + m.start()
            end = base + m.end()
            if target in mapping:
                expr = m.group(1)
                d["edits"] = [_ident_edit(rel, src, start, end, f"{expr}.{mapping[target]}()")]
                d["fix"] = f"Blood has no `as`: write `{expr}.{mapping[target]}()`"
            else:
                d["fix"] = f"Blood has no `as` cast to {target}; use a conversion method"
            return d
    if "path uses dots" in message or "::" in line:
        m = near(r"::")
        if m:
            start = base + m.start()
            end = base + m.end()
            d["edits"] = [_ident_edit(rel, src, start, end, ".")]
            d["fix"] = "Blood paths use dots: replace `::` with `.`"
            return d
    if "`if let`" in message or re.search(r"\bif\s+let\s+", line):
        m = near(r"if\s+let\s+(.+?)\s*=\s*(.+?)(?=\s*\{)")
        if m:
            pat, expr = m.group(1).strip(), m.group(2).strip()
            if pat[:1].isupper() and pat[:1].isalpha():
                pat = "." + pat
            start = base + m.start()
            end = base + m.end()
            d["edits"] = [_ident_edit(rel, src, start, end, f"if {expr} is {pat}")]
            d["fix"] = f"write `if {expr} is {pat}`"
            return d
    return None


# --- Deterministic fixers for the remaining common codes -------------------

IDENT = re.compile(r"[A-Za-z_]\w*")


class Fix:
    """One diagnostic with its source; `edit` records a machine-applicable change."""

    def __init__(self, d, src, rel, index, anchor, root, cache):
        self.d, self.src, self.rel, self.index = d, src, rel, index
        self.anchor, self.root, self.cache = anchor, root, cache
        self.message = d.get("message", "")

    @property
    def token(self):
        i = self.src.token_index_at(self.anchor)
        return i

    def change(self, start, end, replacement, src=None, rel=None):
        return _ident_edit(rel or self.rel, src or self.src, start, end, replacement)

    def edit(self, text, *changes):
        self.d["fix"] = text
        self.d["edits"] = list(changes)
        return True

    def suggest(self, text, *changes):
        """Advice that changes behaviour: shown, never applied by --sweep."""
        self.d["fix"] = text
        self.d["suggestions"] = [{"member": text, "applicability": "maybe", "edits": list(changes)}]
        return True

    def related(self, word):
        for item in self.d.get("related", []):
            if word in item.get("message", ""):
                src = _file_source(self.root, item["file"], self.cache)
                if src is not None:
                    return src, item["file"], src.offset_at(item["line"], item["column"])
        return None


def end_of(src, i):
    return src.offsets[i] + len(src.tokens[i])


def expression(src, offset):
    """(start, end) of the path, call or literal beginning at `offset`."""
    i = src.token_index_at(offset)
    t = src.tokens
    if i >= len(t):
        return None
    if t[i] == "for":  # loop diagnostics point at `for`; the value follows `in`
        while i < len(t) - 1 and t[i] != "in":
            i += 1
        i += 2 if t[i + 1] in ("mut", "move") else 1
    elif t[i] == "." and i + 1 < len(t):
        i += 1
    if t[i] in ("(", "["):
        last = src.pairs.get(i, i)
    elif IDENT.match(t[i]) or t[i].startswith('"'):
        last = i
    else:
        return None
    while last + 1 < len(t):
        nxt = last + 1
        adjacent = src.offsets[nxt] == end_of(src, last)
        if t[nxt] == "." and nxt + 1 < len(t) and IDENT.match(t[nxt + 1]):
            last = nxt + 1
        elif t[nxt] in ("(", "[", "<") and adjacent and t[nxt] in ("(", "["):
            last = src.pairs.get(nxt, nxt)
        elif t[nxt] == "?" and adjacent:
            last = nxt
        else:
            break
    return src.offsets[i], end_of(src, last)


def enclosing_call(src, token_idx):
    """Innermost call parentheses around a token, then outward ones."""
    for i in range(token_idx - 1, -1, -1):
        if src.tokens[i] == "(" and src.pairs.get(i, -1) >= token_idx and i and IDENT.match(src.tokens[i - 1]):
            yield i


def call_arguments(src, open_idx):
    """[(first_token, last_token)] of each explicit argument."""
    close, out, i = src.pairs[open_idx], [], open_idx + 1
    first = i
    while i < close:
        if src.tokens[i] == ",":
            out.append((first, i - 1))
            first = i + 1
        i = src.pairs.get(i, i) + 1
    if first < close:
        out.append((first, close - 1))
    return out


def enclosing_fn(src, offset):
    at = src.token_index_at(offset)
    t = src.tokens
    for i in range(at, -1, -1):
        if t[i] != "fn" or i + 2 >= len(t):
            continue
        j = i + 1
        while j < len(t) and t[j] != "(":
            j += 1
        if j not in src.pairs:
            return None
        info = {"name": "".join(t[i + 1:j]).split("<")[0], "open": j, "close": src.pairs[j],
                "returns": False, "needs": None, "fails": None, "body": None}
        k = info["close"] + 1
        while k < len(t):
            if t[k] in ("needs", "fails") and t[k + 1:k + 2] == ["{"] and k + 1 in src.pairs:
                info[t[k]] = (k, src.pairs[k + 1])
                k = src.pairs[k + 1] + 1
                continue
            if t[k] == "{":
                info["body"] = k
                break
            if t[k] == "-" and t[k + 1:k + 2] == [">"]:
                info["returns"] = True
            k += 1
        if info["body"] is None:
            return None
        return info
    return None


def _sources(ctx):
    """The failing file first, then its siblings in the same package."""
    yield ctx.src, ctx.rel
    here = Path(ctx.rel).parent
    for path in sorted((Path(ctx.root) / here).glob("*.blood")):
        rel = str(here / path.name)
        if rel != ctx.rel:
            src = _file_source(ctx.root, rel, ctx.cache)
            if src is not None:
                yield src, rel


def find_struct(ctx, name):
    for src, rel in _sources(ctx):
        t = src.tokens
        for i in range(len(t) - 2):
            if t[i] == "struct" and t[i + 1] == name and t[i + 2] == "{" and i + 2 in src.pairs:
                fields = {}
                for first, last in call_arguments(src, i + 2):
                    for k in range(first, last):
                        if t[k + 1] == ":" and IDENT.fullmatch(t[k]):
                            kind = src.text[src.offsets[k + 2]:end_of(src, last)].split("\n")[0]
                            fields[t[k]] = kind.strip().rstrip(",")
                # Newline-separated fields have no commas.
                body = src.text[end_of(src, i + 2):src.offsets[src.pairs[i + 2]]]
                for field, kind in re.findall(r"(?m)^\s*(?:pub\s+)?(\w+)\s*:\s*([^,\n]+)", body):
                    fields.setdefault(field, kind.strip())
                return src, rel, i, fields
    return None


def default_value(kind):
    kind = kind.strip()
    if re.fullmatch(r"[ui](8|16|32|64)", kind):
        return "0" + kind
    if kind in ("f32", "f64"):
        return "0.0" if kind == "f64" else "0.0f32"
    if kind == "bool":
        return "false"
    if kind in ("str", "std.str"):
        return '""'
    if kind.startswith(("Vec<", "std.Vec<")):
        return "[]"
    if kind.startswith(("Option<", "std.Option<")):
        return ".None"
    return None


def _derive(ctx, type_name, traits, drop=()):
    """Add or remove names in `@derive(...)` above `struct`/`enum` type_name."""
    for src, rel in _sources(ctx):
        t = src.tokens
        for i in range(len(t) - 1):
            if t[i] not in ("struct", "enum") or t[i + 1] != type_name:
                continue
            start = i - 1 if i and t[i - 1] == "pub" else i
            at = None
            if start and t[start - 1] == ")":
                opened = src.revpairs.get(start - 1)
                if opened and t[opened - 1] == "derive" and t[opened - 2] == "@":
                    at = opened
            if at is None:
                if not traits:
                    return None
                pos = src.offsets[start]
                return ctx.change(pos, pos, "@derive(" + ", ".join(traits) + ")\n", src, rel)
            closed = src.pairs[at]
            have = [p.strip() for p in src.text[end_of(src, at):src.offsets[closed]].split(",") if p.strip()]
            want = [p for p in have if p not in drop] + [p for p in traits if p not in have]
            if not want:
                return ctx.change(src.offsets[at - 2], src.offsets[start], "", src, rel)
            return ctx.change(end_of(src, at), src.offsets[closed], ", ".join(want), src, rel)
    return None


def _fix_trait_impl(ctx):
    match = re.search(r"no impl of `std\.(\w+)` for `([^`]+)`", ctx.message)
    if not match:
        return
    trait, full = match.groups()
    src = ctx.src
    token = src.tokens[ctx.token] if src.tokens else ""
    # `"$data.count"` reads as "show `data`"; the fix is braces, never a derive.
    if trait == "Show" and token.startswith('"'):
        start = src.offsets[ctx.token]
        hits = list(re.finditer(r"(?<!\$)\$([A-Za-z_]\w*(?:\.[A-Za-z_]\w*(?:\(\))?)+)", token))
        if hits:
            hit = min(hits, key=lambda m: abs(start + m.start() - ctx.anchor))
            return ctx.edit(f"field access in a string needs braces: `${{{hit[1]}}}`",
                            ctx.change(start + hit.start(), start + hit.end(), "${" + hit[1] + "}"))
    if trait == "Iter":
        span = expression(src, ctx.anchor)
        if not span:
            return
        expr = src.text[span[0]:span[1]]
        if "Set<" in full:
            return ctx.edit(f"iterate `{expr}.items_view()`", ctx.change(span[1], span[1], ".items_view()"))
        if "Map<" in full:
            binder = re.search(r"for\s+([A-Za-z_]\w*)\s+in\s+$", src.text[:span[0]])
            changes = [ctx.change(span[1], span[1], ".entries()")]
            if binder:
                changes.append(ctx.change(binder.start(1), binder.end(1), f"({binder[1]}, _value)"))
            return ctx.edit(f"walk a map with `for (k, v) in {expr}.entries()`", *changes)
        return
    name = full.split("<")[0].split(".")[-1]
    if trait not in ("Show", "Eq", "Hash", "Ord", "Json"):
        return
    add = ["std." + trait]
    if trait in ("Eq", "Hash"):
        line = src.text[max(0, ctx.anchor - 400):ctx.anchor + 80]
        if re.search(r"\b(Map|Set)\b", line):
            add = ["std.Eq", "std.Hash"]
    change = _derive(ctx, name, add)
    if change:
        ctx.edit(f"add `@derive({', '.join(add)})` to `{name}`", change)


def _fix_derive_attr(ctx):
    inner = re.search(r"`(\w+)` has no `(\w+)` impl", ctx.message)
    if inner:
        change = _derive(ctx, inner[1], ["std." + inner[2]])
        if change:
            ctx.edit(f"add `@derive(std.{inner[2]})` to `{inner[1]}`", change)
        return
    name = re.search(r"remove (\w+)", ctx.message)
    if name:
        src = ctx.src
        for m in re.finditer(r"@derive\(([^)]*)\)", src.text):
            if m.start() <= ctx.anchor <= m.end():
                keep = [p.strip() for p in m[1].split(",") if p.strip() not in ("", name[1])]
                if keep:
                    change = ctx.change(m.start(1), m.end(1), ", ".join(keep))
                else:
                    change = ctx.change(m.start(), m.end(), "")
                return ctx.edit(f"remove `{name[1]}` from `@derive`", change)


def _fix_invalid_copy(ctx):
    name = re.search(r"\((\w+)\)", ctx.message)
    if name:
        change = _derive(ctx, name[1], [], drop=("Copy", "std.Copy"))
        if change:
            ctx.edit(f"drop `Copy` from `{name[1]}`'s `@derive`", change)


def _append_clone(ctx, src, rel, offset, why, method="clone"):
    span = expression(src, offset)
    if not span:
        return False
    expr = src.text[span[0]:span[1]]
    if expr.endswith(".clone()"):
        return False
    return ctx.edit(f"write `{expr}.{method}()` {why}",
                    ctx.change(span[1], span[1], f".{method}()", src, rel))


def _fix_moved_read_param(ctx):
    _append_clone(ctx, ctx.src, ctx.rel, ctx.anchor, "to keep the parameter readable")


def _fix_borrow(ctx):
    found = ctx.related("borrows")
    src, rel, offset = found if found else (ctx.src, ctx.rel, ctx.anchor)
    line = src.line_text(offset)[2]
    method = "to_owned" if "view str" in line.split("->")[0] and ctx.d.get("code") == "view_escapes" else "clone"
    _append_clone(ctx, src, rel, offset, "where the view is kept", method)


def _fix_use_after_move(ctx):
    found = ctx.related("moved here")
    if found:
        _append_clone(ctx, *found, "so the original stays usable")


def _fix_convention(ctx):
    src, message = ctx.src, ctx.message
    closure = re.search(r"closure parameter (\d+) expects `(\w+)`, but is `(\w+)`", message)
    if closure:
        ordinal, want = int(closure[1]), closure[2]
        i = ctx.token
        while i < len(src.tokens) and src.tokens[i] != "{":
            i += 1
        if i >= len(src.tokens):
            return
        starts = closure_params(src.tokens, i)[1]
        if ordinal > len(starts):
            return
        k = starts[ordinal - 1]
        pos = src.offsets[k]
        has = src.tokens[k] in ("move", "mut", "view")
        end = src.offsets[k + 1] if has else pos
        prefix = "" if want == "view" else want + " "
        return ctx.edit(f"closure parameter {ordinal} is `{want}`: "
                        + (f"write `{prefix}name`" if prefix else "drop its `move`/`mut`"),
                        ctx.change(pos, end, prefix))
    match = re.search(r"takes argument (\d+) by `(mut|move|view)`, but this argument is `(mut|move|view)`", message)
    if not match:
        return
    ordinal, want, have = int(match[1]), match[2], match[3]
    for open_idx in enclosing_call(src, ctx.token + 1):
        method = open_idx >= 2 and src.tokens[open_idx - 2] == "."
        named = re.search(r"`([\w.]+)` takes", message)
        name = src.tokens[open_idx - 1]
        if named and named[1].split(".")[-1] != name:
            continue
        # A method's receiver is the compiler's argument 1.
        explicit = ordinal - 1 if method else ordinal
        args = call_arguments(src, open_idx)
        if not 1 <= explicit <= len(args):
            continue
        first, last = args[explicit - 1]
        if not first <= ctx.token <= last and not named:
            continue
        pos, end = src.offsets[first], end_of(src, last)
        written = src.tokens[first] if src.tokens[first] in ("mut", "move") else None
        text = src.text[pos:end]
        if want == "view" and written:
            change = ctx.change(pos, src.offsets[first + 1], "")
            fix = f"drop `{written}`: `{name}` only reads argument {explicit}"
        elif want == "mut" and not written:
            change = ctx.change(pos, pos, "mut ")
            fix = f"write `mut` at argument {explicit} of {name}(...): `mut {text}`"
        elif want == "move" and not written:
            change = ctx.change(end, end, ".clone()")
            fix = f"write `{text}.clone()`: `{name}` keeps argument {explicit}"
        else:
            return
        ctx.edit(fix, change)
        if method:
            owner = None
            if IDENT.fullmatch(src.tokens[open_idx - 3]):
                owner = infer_var_owner(src, src.tokens[open_idx - 3], open_idx - 3, ctx.index)[0]
            meta = ctx.index.get("owners", {}).get(owner, {}).get(name)
            if meta:
                ctx.d["receiver"] = {"owner": owner, "variable": src.tokens[open_idx - 3]}
                ctx.d["callee_signature"] = meta["sig"]
        else:
            found = re.search(r"\bfn\s+" + re.escape(name) + r"\s*\(([^)]*)\)", src.text)
            if found:
                ctx.d["callee_signature"] = f"fn {name}({found[1]})"
        return


TYPE_ALIASES = {"usize": "u64", "isize": "i64", "Int": "i64", "UInt": "u64", "Bool": "bool",
                "Double": "f64", "Float": "f32", "String": "str"}
TRAIT_ALIASES = {"PartialEq": "std.Eq", "Eq": "std.Eq", "Debug": "std.Show", "Display": "std.Show",
                 "Hashable": "std.Hash", "Codable": "std.Json", "Serialize": "std.Json", "Deserialize": "std.Json"}


def _fix_unbound_name(ctx):
    match = re.match(r"([\w.]+)", ctx.message)
    if not match:
        return
    name = match[1]
    span = expression(ctx.src, ctx.anchor)
    start = ctx.src.text.find(name, ctx.anchor)
    if start < 0 or (span and start >= span[1]):
        start = ctx.src.line_text(ctx.anchor)[0] + ctx.src.line_text(ctx.anchor)[2].find(name)
    end = start + len(name)
    if ctx.src.text[start:end] != name:
        return
    did = re.search(r"did you mean ([\w.]+?)\?", ctx.message)
    line = ctx.src.line_text(start)[2]
    if name in ("Some", "None", "Ok", "Err"):
        return ctx.edit(f"write `.{name}`", ctx.change(start, start, "."))
    if name in ("nil", "null"):
        return ctx.edit("a missing value is `.None`", ctx.change(start, end, ".None"))
    if "@derive" in line and name in TRAIT_ALIASES:
        return ctx.edit(f"`{name}` is `{TRAIT_ALIASES[name]}`", ctx.change(start, end, TRAIT_ALIASES[name]))
    if name in TYPE_ALIASES:
        return ctx.edit(f"`{name}` is `{TYPE_ALIASES[name]}`", ctx.change(start, end, TYPE_ALIASES[name]))
    if did:
        return ctx.edit(f"did you mean `{did[1]}`?", ctx.change(start, end, did[1]))


def _fix_std_call(ctx):
    on = re.search(r"no method `\.?(\w+)` on `([^`]+)`", ctx.message)
    if not on:
        return False
    member, kind = on.groups()
    if not re.match(r"(std\.|str\b|view\b|[uif]\d+\b|bool\b|char\b|\[)", kind):
        return False
    src = ctx.src
    hits = list(re.finditer(r"\.\s*(" + re.escape(member) + r")\b", src.line_text(ctx.anchor)[2]))
    if not hits:
        return False
    base = src.line_text(ctx.anchor)[0]
    hit = min(hits, key=lambda m: abs(base + m.start() - ctx.anchor))
    dot, ident, end = base + hit.start(), base + hit.start(1), base + hit.end(1)
    receiver = re.search(r"([A-Za-z_][\w.]*)$", src.text[:dot])
    if not receiver:
        return False
    recv, rstart = receiver[1], receiver.start(1)
    opened = src.token_index_at(end)
    closed = None
    while opened < len(src.tokens) and src.offsets[opened] < end:
        opened += 1
    if opened < len(src.tokens) and src.tokens[opened] == "(":
        closed = src.pairs.get(opened)
    call_end = end_of(src, closed) if closed is not None else end
    empty = closed == opened + 1

    def rename(new, why=None):
        ctx.d["receiver"] = {"owner": kind, "variable": recv}
        return ctx.edit(why or f"`{kind}` calls it `.{new}()`", ctx.change(ident, end, new))

    if kind == "std.Json" and member in ("encode", "decode"):
        start = dot - len(recv)
        return ctx.edit(f"the functions live in lowercase `std.json.{member}`",
                        ctx.change(start, dot, "std.json"))
    if kind.startswith("std.Map") and member in ("contains_key", "has", "has_key"):
        return rename("contains_str" if kind.startswith("std.Map<str,") else "contains")
    if member in ("to_uppercase", "uppercased", "toUpperCase"):
        return rename("upper")
    if member in ("to_lowercase", "lowercased", "toLowerCase"):
        return rename("lower")
    if member in ("to_owned", "to_string") and kind == "str":
        return rename("clone", "`str` is already owned: `.clone()` duplicates it")
    if member == "to_string" and empty:
        return ctx.edit(f"write `std.text.show({recv})`",
                        ctx.change(rstart, call_end, f"std.text.show({recv})"))
    if member == "push_str":
        return rename("push")
    if member in ("len", "count", "length", "size"):
        return rename("len")
    if member in ("iter", "into_iter") and empty:
        if kind.startswith("std.Map"):
            return rename("entries", "walk a map with `for (k, v) in m.entries()`")
        if kind.startswith("std.Set"):
            return rename("items_view")
        if re.search(r"\bfor\s+[\w(), ]+\s+in\s+(mut\s+|move\s+)?$", src.text[:rstart]):
            return ctx.edit(f"`for x in {recv}` walks it directly", ctx.change(dot, call_end, ""))
        return ctx.suggest("loop with `for x in v`; there is no `.iter()`")
    if member in ("unwrap", "expect") and kind.startswith("std.Option<"):
        inner = kind[len("std.Option<"):-1]
        fallback = default_value(inner) or "fallback"
        changes = [ctx.change(rstart, call_end, f"({recv} ?? {fallback})")]
        return ctx.suggest(f"no `.unwrap()`: write `{recv} ?? {fallback}` (or `{recv}.get()?` in a `fails` function)",
                           *changes)
    return False


def _add_fails(ctx, error):
    fn = enclosing_fn(ctx.src, ctx.anchor)
    if not fn or fn["name"] in ("draw", "on"):
        return ctx.suggest(f"handle `{error}` here: `expr ?? fallback` or `try {{ .. }} catch {{ .. }}`")
    src = ctx.src
    if fn["fails"]:
        close = src.offsets[fn["fails"][1]]
        head = src.text[:close].rstrip()
        return ctx.edit(f"add `{error}` to `fails`", ctx.change(len(head), len(head), ", " + error))
    body = src.offsets[fn["body"]]
    return ctx.edit(f"add `fails {{ {error} }}` to `{fn['name']}`",
                    ctx.change(body, body, f"fails {{ {error} }} "))


def _fix_unhandled_failure(ctx):
    error = re.search(r"`([\w.]+)` is not handled", ctx.message)
    if error:
        _add_fails(ctx, error[1])


def _fix_service(ctx):
    need = re.search(r"needs `([\w.]+)`", ctx.message)
    fn = enclosing_fn(ctx.src, ctx.anchor)
    if not need or not fn or fn["name"] in ("draw", "on", "main"):
        return
    src = ctx.src
    if fn["needs"]:
        close = src.offsets[fn["needs"][1]]
        head = src.text[:close].rstrip()
        return ctx.edit(f"add `{need[1]}` to `needs`", ctx.change(len(head), len(head), ", " + need[1]))
    pos = src.offsets[fn["fails"][0]] if fn["fails"] else src.offsets[fn["body"]]
    ctx.edit(f"add `needs {{ {need[1]} }}` to `{fn['name']}`", ctx.change(pos, pos, f"needs {{ {need[1]} }} "))


def _fix_type_mismatch(ctx):
    src, message = ctx.src, ctx.message
    convert = re.search(r"convert it with `\.(\w+)\(\)`", message)
    if convert:
        return _append_clone(ctx, src, ctx.rel, ctx.anchor, "to convert", convert[1])
    pair = re.search(r"expected `(.+?)`, found `(.+?)`", message)
    if not pair:
        return
    want, got = pair.groups()
    base, end, line = src.line_text(ctx.anchor)
    if "Option<view " in got and "Option<view " not in want:
        hit = re.search(r"\.(get_view|get)\b", line)
        if hit:
            return ctx.edit("copy the value out with `get_cloned`",
                            ctx.change(base + hit.start(1), base + hit.end(1), "get_cloned"))
    if got in ("view " + want,):
        return _append_clone(ctx, src, ctx.rel, ctx.anchor, "to own the text", "to_owned")
    if got == "bool":
        less = re.search(r"\{\s*(\w+)\s*,\s*(\w+)\s*=>\s*(\1\s*<\s*\2)\s*\}", line)
        if less and ".sort_by" in line:
            return ctx.edit(f"`sort_by` wants an ordering: `{less[1]}.cmp({less[2]})`",
                            ctx.change(base + less.start(3), base + less.end(3), f"{less[1]}.cmp({less[2]})"))
    i = ctx.token
    if got == "()" and src.tokens[i] == "if":
        k = i + 1
        while k < len(src.tokens) and src.tokens[k] != "{":
            k = src.pairs.get(k, k) + 1
        fallback = default_value(want)
        if k in src.pairs and fallback and src.tokens[src.pairs[k] + 1:src.pairs[k] + 2] != ["else"]:
            pos = end_of(src, src.pairs[k])
            return ctx.suggest(f"an `if` used as a value needs `else {{ {fallback} }}`",
                               ctx.change(pos, pos, f" else {{ {fallback} }}"))


def _fix_loop_break(ctx):
    base, end, line = ctx.src.line_text(ctx.anchor)
    hit = re.search(r"\bwhile\s+true\b", line)
    if hit:
        ctx.edit("`while true` yields `()`: a `loop` yields its `break` value",
                 ctx.change(base + hit.start(), base + hit.end(), "loop"))


def _fix_index(ctx):
    _append_clone(ctx, ctx.src, ctx.rel, ctx.anchor, "to index", "to_u64")


def _fix_operator(ctx):
    if "has no `+`" not in ctx.message:
        return
    base, end, line = ctx.src.line_text(ctx.anchor)
    atom = r'(?:"(?:\\.|[^"\\])*"|[A-Za-z_][\w.]*(?:\([^()"]*\))?)'
    for hit in re.finditer(atom + r"(?:\s*\+\s*" + atom + r")+", line):
        if base + hit.start() <= ctx.anchor <= base + hit.end():
            parts = re.findall(atom, hit[0])
            joined = "".join(p[1:-1] if p.startswith('"') else "${" + p + "}" for p in parts)
            return ctx.edit(f'interpolate instead: `"{joined}"`',
                            ctx.change(base + hit.start(), base + hit.end(), f'"{joined}"'))


def _struct_literal(ctx):
    """Name and brace token of the struct literal around the anchor."""
    src = ctx.src
    i = ctx.token
    for k in range(i + 1, -1, -1):
        if k < len(src.tokens) and src.tokens[k] == "{" and src.pairs.get(k, -1) >= i and k \
                and src.tokens[k - 1][:1].isupper():
            return src.tokens[k - 1], k
    return None


def _fix_missing_field(ctx):
    missing = re.match(r"(\w+)", ctx.message)
    literal = _struct_literal(ctx)
    if not missing or not literal:
        return
    found = find_struct(ctx, literal[0])
    kind = found[3].get(missing[1], "") if found else ""
    value = default_value(kind) or "value"
    close = ctx.src.offsets[ctx.src.pairs[literal[1]]]
    head = ctx.src.text[:close].rstrip()
    lead = " " if head.endswith(("{", ",")) else ", "
    ctx.suggest(f"`{literal[0]}` also needs `{missing[1]}: {value}`" + (f" ({kind})" if kind else ""),
                ctx.change(len(head), len(head), f"{lead}{missing[1]}: {value}"))


def _fix_extra_field(ctx):
    extra = re.match(r"(\w+)", ctx.message)
    literal = _struct_literal(ctx)
    if not extra or not literal:
        return
    found = find_struct(ctx, literal[0])
    if not found:
        return
    src = ctx.src
    written = {src.tokens[first] for first, _ in call_arguments(src, literal[1])}
    free = [name for name in found[3] if name not in written]
    start = src.text.find(extra[1], src.offsets[literal[1]])
    if free:
        best = min(free, key=lambda n: damerau_levenshtein(extra[1], n))
        if damerau_levenshtein(extra[1], best) <= max(2, len(extra[1]) // 2):
            return ctx.edit(f"`{literal[0]}` calls it `{best}`",
                            ctx.change(start, start + len(extra[1]), best))
    for first, last in call_arguments(src, literal[1]):
        if src.tokens[first] == extra[1]:
            pos, stop = src.offsets[first], end_of(src, last)
            tail = re.match(r"\s*,\s*", src.text[stop:])
            stop += tail.end() if tail else 0
            return ctx.edit(f"`{literal[0]}` has no field `{extra[1]}` (fields: {', '.join(found[3])})",
                            ctx.change(pos, stop, ""))


def _fix_match(ctx):
    arm = re.search(r"no arm matches `([\w.]+)`", ctx.message)
    src = ctx.src
    i = ctx.token
    while i >= 0 and src.tokens[i] != "match":
        i -= 1
    if i < 0 or not arm:
        return
    k = i + 1
    while k < len(src.tokens) and src.tokens[k] != "{":
        k = src.pairs.get(k, k) + 1
    fn = enclosing_fn(src, ctx.anchor)
    if k not in src.pairs or (fn and fn["returns"]) or src.tokens[i - 1] in ("=", "("):
        return ctx.suggest(f"add a `.{arm[1]} => ...` arm")
    close = src.offsets[src.pairs[k]]
    head = src.text[:close].rstrip()
    lead = " " if head.endswith((",", "{")) else ", "
    ctx.edit(f"add a `.{arm[1]} => ()` arm", ctx.change(len(head), len(head), f"{lead}.{arm[1]} => (),"))


def _fix_refutable_let(ctx):
    fn = enclosing_fn(ctx.src, ctx.anchor)
    base, end, line = ctx.src.line_text(ctx.anchor)
    hit = re.search(r"\blet\s+\.\w+\([^)]*\)\s*=\s*[^;{}]+?(?=\s*(?:;|$))", line)
    if fn and not fn["returns"] and hit:
        pos = base + hit.end()
        ctx.edit("a pattern that can miss needs `else { return }`", ctx.change(pos, pos, " else { return }"))


def _fix_move_from_index(ctx):
    src = ctx.src
    base, end, line = src.line_text(ctx.anchor)
    hits = list(re.finditer(r"\bmove\s+(?=[A-Za-z_][\w.]*\[)", line))
    if not hits:
        return _append_clone(ctx, src, ctx.rel, ctx.anchor, "to copy the element")
    hit = min(hits, key=lambda m: abs(base + m.start() - ctx.anchor))
    start = base + hit.end()
    span = expression(src, start)
    if span:
        ctx.edit(f"copy the element: `{src.text[span[0]:span[1]]}.clone()`",
                 ctx.change(base + hit.start(), start, ""), ctx.change(span[1], span[1], ".clone()"))


def _fix_aliased_loop(ctx):
    found = ctx.related("borrows")
    if found:
        _append_clone(ctx, *found, "so the loop walks a copy")


def _fix_loop_binder(ctx):
    name = re.search(r"cannot mutate local `(\w+)`", ctx.message)
    if not name:
        return False
    src = ctx.src
    fn = enclosing_fn(src, ctx.anchor)
    loops = [m for m in re.finditer(r"\bfor\s+" + re.escape(name[1]) + r"\s+in\s+(?!mut\b)([A-Za-z_]\w*)", src.text)
             if m.start() < ctx.anchor]
    if not fn or not loops:
        return False
    loop = loops[-1]
    params = src.text[end_of(src, fn["open"]):src.offsets[fn["close"]]]
    changes = [ctx.change(loop.start(1), loop.start(1), "mut ")]
    param = re.search(r"(?<![\w.])" + re.escape(loop[1]) + r"\s*:", params)
    if param and not params[:param.start()].rstrip().endswith("mut"):
        pos = end_of(src, fn["open"]) + param.start()
        changes.append(ctx.change(pos, pos, "mut "))
    return ctx.edit(f"write through the element with `for {name[1]} in mut {loop[1]}`", *changes)


def _fix_dialect(ctx):
    src, message = ctx.src, ctx.message
    base, end, line = src.line_text(ctx.anchor)

    def swap(hit, text, why):
        return ctx.edit(why, ctx.change(base + hit.start(), base + hit.end(), text))

    if "`while let`" in message:
        hit = re.search(r"while\s+let\s+(.+?)\s*=\s*(.+?)(?=\s*\{)", line)
        if hit:
            pat = hit[1] if hit[1].startswith(".") else "." + hit[1]
            return swap(hit, f"while {hit[2]} is {pat}", f"write `while {hit[2]} is {pat}`")
    if "`#[...]`" in message:
        hit = re.search(r"#\[\s*derive\s*\(([^)]*)\)\s*\]", line)
        if hit:
            names = []
            for part in hit[1].split(","):
                part = part.strip()
                if part and part not in ("Clone", "Copy"):
                    names.append(TRAIT_ALIASES.get(part, part))
            text = "@derive(" + ", ".join(dict.fromkeys(names)) + ")" if names else ""
            return swap(hit, text, f"write `{text}`; Clone is automatic")
    if "must follow `needs" in message:
        hit = re.search(r"(fails\s*\{[^}]*\})\s*(needs\s*\{[^}]*\})", line)
        if hit:
            return swap(hit, f"{hit[2]} {hit[1]}", "`needs` comes before `fails`")
    if "block comments" in message:
        hit = re.compile(r"/\*(.*?)\*/", re.S).search(src.text, base)
        if hit and not src.text[hit.end():src.text.find("\n", hit.end())].strip():
            text = "\n".join("// " + part.strip(" *") for part in hit[1].strip().split("\n"))
            return ctx.edit("use `//` line comments", ctx.change(hit.start(), hit.end(), text))
    for wrong, right in (("func", "fn"), ("var", "let")):
        if f"`{wrong}` is `{right}`" in message:
            hit = re.search(r"\b" + wrong + r"\b", line)
            if hit:
                return swap(hit, right, f"write `{right}`")
    if "`String` is `str`" in message:
        hit = re.search(r"\bString\b", line)
        if hit:
            return swap(hit, "str", "the string type is `str`")
    if "`String.new`" in message:
        hit = re.search(r"\bString::new\(\)", line)
        if hit:
            return swap(hit, '""', 'an empty string is `""`')
    if "no macros" in message:
        hit = re.search(r"\bvec!(?=\[)", line)
        if hit:
            return swap(hit, "", "a list is written `[1, 2, 3]`")
    hit = re.search(r"\{\s*(?:move\s+|mut\s+)?\w+(?:\s*,\s*\w+)*\s*(->)", line)
    if hit:
        return ctx.edit("closures use `=>`", ctx.change(base + hit.start(1), base + hit.end(1), "=>"))
    return False


def _fix_unsupported_closure(ctx):
    ctx.suggest("call the closure where it is written (a parameter typed `f: T -> R`), "
                "or make it capture nothing and type it `fn(T) -> R`")


FIXERS = {
    "convention_mismatch": _fix_convention,
    "moved_read_param": _fix_moved_read_param,
    "view_escapes": _fix_borrow,
    "live_view": _fix_borrow,
    "use_after_move": _fix_use_after_move,
    "trait_impl": _fix_trait_impl,
    "derive_attr": _fix_derive_attr,
    "invalid_copy": _fix_invalid_copy,
    "unbound_name": _fix_unbound_name,
    "unhandled_failure": _fix_unhandled_failure,
    "service_wiring": _fix_service,
    "type_mismatch": _fix_type_mismatch,
    "loop_break_type_mismatch": _fix_loop_break,
    "invalid_index_type": _fix_index,
    "invalid_operator": _fix_operator,
    "missing_struct_field": _fix_missing_field,
    "extra_struct_field": _fix_extra_field,
    "non_exhaustive_match": _fix_match,
    "refutable_let": _fix_refutable_let,
    "move_from_index": _fix_move_from_index,
    "aliased_loop_source": _fix_aliased_loop,
    "unsupported:closure": _fix_unsupported_closure,
}


def enrich_finding(d, root, index, source_cache, index_root=None):
    if d.get("stage") not in ("blood.check", "blood.test", "blood.lint"):
        return d
    rel = d.get("file")
    src = _file_source(root, rel, source_cache)
    if src is None:
        return d
    anchor = src.offset_at(d.get("line"), d.get("column"))
    ctx = Fix(d, src, rel, index, anchor, root, source_cache)
    code = d.get("code", "")
    if code == "dot_call":
        if not _fix_std_call(ctx):
            _enrich_dot_call(d, src, rel, index, anchor)
    elif code == "argument_arity_mismatch":
        _enrich_arity(d, src, rel, index, anchor)
    elif code == "unknown_field":
        _enrich_unknown_field(d, src, rel, index, anchor)
    elif code == "cannot_mutate_immutable_borrow":
        if not _fix_loop_binder(ctx):
            _enrich_cannot_mutate(d, src, rel, index, anchor)
    elif code in ("syntax_error", "old_syntax"):
        if not _fix_dialect(ctx):
            _enrich_dialect(d, src, rel, anchor)
    elif code in FIXERS:
        FIXERS[code](ctx)
    return d


def enrich_all(findings, root=None, index_root=None):
    root = Path(root or workspace_root())
    index_root = Path(index_root or root)
    try:
        index = load_index(index_root)
    except Exception:
        return findings
    cache = {}
    for finding in findings:
        try:
            enrich_finding(finding, root, index, cache, index_root)
        except Exception:
            pass
    return findings


# --- Bounded multi-pass sweep ---------------------------------------------

def _parse_check_json(raw):
    items = []
    try:
        obj = json.loads(raw)
    except ValueError:
        return items
    return list(blood(obj, "blood.check"))


def _fingerprint(d):
    return (d.get("code"), d.get("file"), d.get("line"), d.get("message"))


def _apply_edits(shadow, edits):
    changed = False
    by_file = {}
    for edit in edits:
        by_file.setdefault(edit["file"], []).append(edit)
    for rel, items in by_file.items():
        path = Path(shadow) / rel
        if not path.exists():
            continue
        data = path.read_bytes()
        for edit in sorted(items, key=lambda e: e["start_byte"], reverse=True):
            start, end = edit["start_byte"], edit["end_byte"]
            if 0 <= start <= end <= len(data):
                data = data[:start] + edit["replacement"].encode("utf-8") + data[end:]
                changed = True
        path.write_bytes(data)
    return changed


def _stub_statement(shadow, rel, line_no):
    path = Path(shadow) / rel
    if not path.exists() or not line_no:
        return False
    lines = path.read_text().splitlines(keepends=True)
    idx = line_no - 1
    if idx >= len(lines):
        return False
    depth = 0
    end = idx
    in_str = False
    while end < len(lines):
        for ch in lines[end]:
            if in_str:
                if ch == '"':
                    in_str = False
                continue
            if ch == '"':
                in_str = True
            elif ch in "([{":
                depth += 1
            elif ch in ")]}":
                depth = max(0, depth - 1)
        if depth == 0:
            break
        end += 1
    for i in range(idx, min(end + 1, len(lines))):
        original = lines[i]
        if not original.endswith("\n"):
            lines[i] = "// " + original
        else:
            lines[i] = "// " + original[:-1] + "\n"
    path.write_text("".join(lines))
    return True


def sweep(cli, args):
    json_mode = "--json" in args
    rest = [a for a in args if a not in ("--sweep", "--json")]
    original = workspace_root()
    tmp = Path(tempfile.mkdtemp(prefix="bk_sweep_"))
    try:
        ignore = shutil.ignore_patterns("build", ".build", ".git", ".blood", ".dev", "node_modules")
        for child in original.iterdir():
            if child.name in ("build", ".build", ".git", ".blood", ".dev", "node_modules"):
                continue
            dest = tmp / child.name
            if child.is_dir():
                shutil.copytree(child, dest, symlinks=True, ignore=ignore)
            else:
                shutil.copy2(child, dest)
        all_findings, seen = [], set()
        passes = 0
        actions = []
        for pass_no in range(1, 6):
            passes = pass_no
            proc = subprocess.run(["blood", "check", "--all-errors", "--json"] + rest,
                                  cwd=tmp, capture_output=True, text=True)
            items = _parse_check_json(proc.stdout)
            enrich_all(items, root=tmp, index_root=original)
            fresh = []
            for item in items:
                fp = _fingerprint(item)
                if fp in seen:
                    continue
                seen.add(fp)
                item["pass"] = pass_no
                all_findings.append(item)
                fresh.append(item)
            if not items or pass_no == 5:
                break
            target = items[0]
            edits = target.get("edits") or []
            acted = False
            if edits and all(e.get("file") for e in edits):
                if _apply_edits(tmp, edits):
                    actions.append({"pass": pass_no, "action": "fixed", "file": target.get("file"),
                                    "line": target.get("line"), "code": target.get("code")})
                    acted = True
            if not acted:
                if _stub_statement(tmp, target.get("file"), target.get("line")):
                    actions.append({"pass": pass_no, "action": "stubbed", "file": target.get("file"),
                                    "line": target.get("line"), "code": target.get("code")})
                else:
                    break
        ok = not all_findings
        report = {
            "schema_version": 1, "command": "check", "ok": ok,
            "exit_code": 0 if ok else 1,
            "stages": [{"name": "blood check --all-errors", "ok": ok}],
            "sweep": {"passes": passes, "hidden": max(0, len(all_findings) - 1), "actions": actions},
            "diagnostics": all_findings,
        }
        if json_mode:
            print(json.dumps(report, separators=(",", ":")))
        else:
            for d in all_findings:
                loc = f"{d.get('file')}:{d.get('line')}:{d.get('column')}" if d.get("file") else str(d.get("stage"))
                extra = (" — " + d["fix"]) if d.get("fix") else ""
                print(f"[pass {d.get('pass', 1)}] {loc}: {d.get('severity', 'error')} [{d.get('code')}] {d.get('message')}{extra}")
            print(f"sweep: {len(all_findings)} diagnostics across {passes} pass(es)")
        return 0 if ok else 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    if len(sys.argv) < 2 or sys.argv[1] != "sweep":
        sys.exit("usage: bk_diag.py sweep [--json] [check args]")
    sys.exit(sweep("bk", sys.argv[2:]))


if __name__ == "__main__":
    main()
