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


class Source:
    def __init__(self, path, text):
        self.path = path
        self.text = text
        self.bytes = text.encode("utf-8")
        self.tokens, self.offsets, self.pairs, self.revpairs = tokenize(text)
        self.line_starts = [0] + [m.end() for m in re.finditer("\n", text)]
        self.bindings = []
        for i, tok in enumerate(self.tokens):
            if tok == "{" and self.tokens[i + 1:i + 3] and self.tokens[i + 1][:1].isalpha() \
                    and self.tokens[i + 2] == "=>":
                self.bindings.append((i, self.pairs.get(i, len(self.tokens)), self.tokens[i + 1]))

    def offset_at(self, line, column):
        if line is None:
            return 0
        line = max(1, int(line))
        base = self.line_starts[min(line - 1, len(self.line_starts) - 1)]
        return base + max(0, int(column or 1) - 1)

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


def _enrich_convention(d, src, rel, index, anchor):
    message = d.get("message", "")
    m = re.search(r"takes argument (\d+) by `mut`", message) or re.search(r"argument (\d+).*`mut`", message)
    if not m:
        return None
    ordinal = int(m.group(1))
    callee = re.search(r"`([\w.]+)` takes", message)
    name = callee.group(1).split(".")[-1] if callee else None
    line_start, line_end, line = src.line_text(anchor)
    if not name:
        call = re.search(r"([A-Za-z_]\w*)\s*\(", line[:max(0, anchor - line_start)])
        name = call.group(1) if call else None
    if not name:
        return None
    calls = list(re.finditer(r"\b" + re.escape(name) + r"\s*\(", src.text))
    if not calls:
        return None
    call = min(calls, key=lambda m: abs(m.start() - anchor))
    open_paren = src.text.find("(", call.start())
    depth, args, start, i = 0, [], None, open_paren
    in_str = False
    while i < len(src.text):
        ch = src.text[i]
        if in_str:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_str = False
        elif ch == '"':
            in_str = True
        elif ch in "([{":
            if depth == 0 and ch == "(" and start is None:
                start = i + 1
            elif depth > 0 and ch == "(" or ch in "[{" and depth >= 0:
                pass
            depth += 1
        elif ch in ")]}":
            depth -= 1
            if depth == 0:
                if start is not None and start < i:
                    args.append((start, i))
                break
        elif ch == "," and depth == 1:
            if start is not None:
                args.append((start, i))
            start = i + 1
        i += 1
    if ordinal < 1 or ordinal > len(args):
        return None
    start, end = args[ordinal - 1]
    while start < end and src.text[start] in " \t\n":
        start += 1
    if src.text[start:start + 4] == "mut ":
        return None
    edit = {"file": rel, "start_byte": len(src.text[:start].encode("utf-8")),
            "end_byte": len(src.text[:start].encode("utf-8")), "replacement": "mut "}
    d["edits"] = [edit]
    sig = None
    try:
        defs = subprocess.run(["grep", "-n", "-m1", "fn " + name, src.path], capture_output=True, text=True).stdout
        if defs:
            dm = re.search(r"fn\s+" + re.escape(name) + r"\(([^)]*)\)", defs)
            if dm:
                sig = "fn " + name + "(" + dm.group(1) + ")"
    except OSError:
        pass
    if sig:
        d["callee_signature"] = sig
    d["fix"] = f"write `mut` at argument {ordinal} of {name}(...): " + (sig or "<arg>")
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


def enrich_finding(d, root, index, source_cache, index_root=None):
    if d.get("stage") not in ("blood.check", "blood.test", "blood.lint"):
        return d
    rel = d.get("file")
    src = _file_source(root, rel, source_cache)
    if src is None:
        return d
    anchor = src.offset_at(d.get("line"), d.get("column"))
    code = d.get("code", "")
    if code == "dot_call":
        _enrich_dot_call(d, src, rel, index, anchor)
    elif code == "argument_arity_mismatch":
        _enrich_arity(d, src, rel, index, anchor)
    elif code == "unknown_field":
        _enrich_unknown_field(d, src, rel, index, anchor)
    elif code == "convention_mismatch":
        _enrich_convention(d, src, rel, index, anchor)
    elif code == "cannot_mutate_immutable_borrow":
        _enrich_cannot_mutate(d, src, rel, index, anchor)
    elif code in ("syntax_error", "old_syntax") or d.get("stage") == "blood.check":
        if code in ("syntax_error", "old_syntax"):
            _enrich_dialect(d, src, rel, anchor)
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
