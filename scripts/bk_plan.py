#!/usr/bin/python3
"""`bk plan check`: validate ui_spec.json, the plan an agent writes before it writes Blood.

The plan names structure (destinations, sheets, entities, state, effects), never geometry.
No compiler is needed. Exit 0 when clean or when there is no plan, 1 on findings, 2 on misuse.
"""
import json
from json.decoder import scanstring
import os
import re
import sys

USAGE = "usage: bk plan check [ui_spec.json] [--json] [--strict] [--code] [--app DIR]"
HERE = os.path.dirname(os.path.realpath(__file__))
S, B = str, bool
ID = re.compile(r"^[a-z][a-z0-9_]*$")
LIFECYCLE = {"on_startup", "time_changed", "foreground", "background"}
GEOMETRY = {"x", "y", "width", "height", "font", "color", "frame", "coordinate", "coordinates", "pixel", "pixels",
            "padding", "margin", "position"}


def one(*values):
    return ("enum", values)


def diagnostic(code, message, file, line, column, fix, severity, group):
    """The shape of diagnostics.py; importing it costs more than the whole check."""
    return dict(stage="plan", code=code, message=message, file=file, line=line, column=column, fix=fix,
                severity=severity, group=group)


def arr(item):
    return ("list", item)


def obj(required, /, **fields):
    return ("object", set(required.split()), fields)


EMPTY = obj("symbol title body", symbol=S, title=S, body=S, action=S)
ACTION = obj("id label symbol placement msg", id=S, label=S, symbol=S, msg=S, destructive=B,
             placement=one("toolbar", "toolbar_menu", "row_tap", "row_swipe_trailing", "row_swipe_leading",
                           "row_inline", "context_menu", "menu_bar", "shortcut", "sheet_confirm", "sheet_cancel",
                           "empty_action", "cover", "accessory"),
             enabled_when=one("always", "row_selected", "non_empty"))
CONTENT = obj("kind", kind=one("collection", "list", "grid", "adaptive", "form", "canvas", "detail"), entity=S,
              selection=one("none", "single", "multi"), search=B, filter=B, reorder=B, columns=arr(S), sort=B, canvas=S)
DESTINATION = obj("id title symbol content", id=S, title=S, symbol=S,
                  platform=one("all", "mac", "ios", "sidebar_only", "ios_only"), content=CONTENT, empty=EMPTY,
                  empty_filtered=EMPTY, detail=obj("id entity view adapt", id=S, entity=S,
                                                   view=one("form", "detail", "adaptive"),
                                                   adapt=one("pushed_page", "pages")),
                  settings=("any",), actions=arr(ACTION))
FIELD = obj("name kind", name=S, required=B, options=arr(S),
            kind=one("text_field", "text_area", "switch", "picker", "slider", "segmented", "stepper", "date_picker"))
SHEET = obj("id title trigger_action entity mode fields dirty_guard cancel_msg confirm_msg", id=S, title=S,
            trigger_action=S, entity=S, mode=one("create", "edit"), fields=arr(FIELD),
            dirty_guard=one("ask_discard", "prevent", "none"), cancel_msg=S, confirm_msg=S,
            confirm_enabled_when=one("required_filled", "always"), code_keys=("any",))
MUTATION = obj("name kind", name=S, kind=one("create", "update", "delete", "reorder", "toggle"), undo=("any",),
               confirm=one("destructive"), destructive=B, msg=S, undo_label=S)
ENTITY = obj("name storage fields", name=S, id_field=S, row_id_template=S,
             storage=one("none", "keyed_json", "defaults"), fields=arr(obj("name type", name=S, type=S)),
             mutations=arr(MUTATION))
STATE = obj("name type scope role", name=S, type=S, scope=one("data", "win"), for_sheet=S,
            role=one("tab", "path", "selection", "search", "filter", "draft", "sort", "other"))
EFFECT = obj("kind trigger", trigger=S, key=S, file=S, result_msg=S, replay_msg=S, label=S, text=S,
             kind=one("load_data", "save_data", "load_json", "save_json", "defaults_get", "defaults_set", "undo",
                      "notice", "alert", "confirm", "confirm_destructive", "net_get", "net_post_json", "work",
                      "after", "every", "save_win_state", "notice_cancel", "media_commands", "now_playing",
                      "notify", "haptic"))
ROOT = obj("schema app destinations sheets data_entities win_state effects recipes_used", schema=("any",),
           app=obj("title targets", title=S, targets=arr(one("mac", "ios")), nav_path=B,
                   accessory=one("player_bar"), settings=obj("", mac_window=B)),
           destinations=arr(DESTINATION), sheets=arr(SHEET), data_entities=arr(ENTITY), win_state=arr(STATE),
           effects=arr(EFFECT), recipes_used=arr(S))


def positions(text):
    """JSON pointer -> (line, column) for every value of an already valid document."""
    found = {}
    space = re.compile(r"[ \t\r\n]*")

    def skip(i):
        return space.match(text, i).end()

    def walk(i, pointer):
        i = skip(i)
        line_start = text.rfind("\n", 0, i) + 1
        found[pointer] = (text.count("\n", 0, i) + 1, i - line_start + 1)
        if text[i] in "{[":
            closing, index = "}" if text[i] == "{" else "]", 0
            i = skip(i + 1)
            while text[i] != closing:
                key = str(index)
                if closing == "}":
                    key, i = scanstring(text, i + 1)
                    i = skip(i) + 1
                i = skip(walk(i, f"{pointer}/{key}"))
                index += 1
                if text[i] == ",":
                    i = skip(i + 1)
            return i + 1
        if text[i] == '"':
            return scanstring(text, i + 1)[1]
        return re.compile(r"[^,\]}\s]+").match(text, i).end()

    walk(0, "")
    return found


class Check:
    def __init__(self, where, file):
        self.where, self.file, self.items = where, file, []

    def add(self, code, pointer, message, fix, severity="error", stage="rules"):
        at = pointer
        while at and at not in self.where:
            at = at.rpartition("/")[0]
        line, column = self.where.get(at, (None, None))
        self.items.append(diagnostic("plan/" + code, f"{message} ({pointer or '/'})", self.file, line, column, fix,
                                     severity, stage))

    def shape(self, value, rule, pointer):
        """The value with only known, well-typed members, so later rules can trust it."""
        kind = rule[0] if isinstance(rule, tuple) else rule
        if kind == "any":
            return value
        if kind == "enum":
            if value not in rule[1]:
                return self.add("type", pointer, f"{json.dumps(value)} is not allowed",
                                "Use one of: " + ", ".join(rule[1]), stage="schema")
            return value
        wanted = {str: str, bool: bool, "list": list, "object": dict}[kind]
        if not isinstance(value, wanted):
            name = {str: "a string", bool: "true or false", list: "an array", dict: "an object"}[wanted]
            return self.add("type", pointer, f"expected {name}", f"Write {name}", stage="schema")
        if kind == "list":
            return [v for v in (self.shape(item, rule[1], f"{pointer}/{i}") for i, item in enumerate(value))
                    if v is not None]
        if kind != "object":
            if kind is str and re.search(r"\b\d+\s*px\b|\b[xy]\s*=\s*\d|\bframe\s*\(", value):
                self.add("prose-or-coords", pointer, "the plan holds layout geometry",
                         "Describe the block and its role; BloodKit lays it out", stage="schema")
            return value
        required, fields = rule[1], rule[2]
        out = {}
        for key, item in value.items():
            if key not in fields:
                hint = "Layout geometry is not part of a plan; remove it" if key in GEOMETRY else \
                    "Remove it; allowed keys: " + ", ".join(fields)
                self.add("unknown-key", f"{pointer}/{key}", f"unknown key {key!r}", hint, stage="schema")
                continue
            shaped = self.shape(item, fields[key], f"{pointer}/{key}")
            if shaped is not None:
                out[key] = shaped
        for key in sorted(required - set(value)):
            self.add("required", pointer, f"missing {key!r}", f'Add "{key}"', stage="schema")
        return out


def rules(plan, check, recipes):
    add = check.add
    app = plan.get("app", {})
    destinations = plan.get("destinations", [])
    sheets = plan.get("sheets", [])
    entities = plan.get("data_entities", [])
    state = plan.get("win_state", [])
    effects = plan.get("effects", [])
    if "destinations" in plan and not destinations:
        add("required", "/destinations", "there are no destinations", "Add at least one", stage="schema")

    def unique(items, key, pointer, what):
        seen = set()
        for i, item in enumerate(items):
            name = item.get(key)
            if name is None:
                continue
            if name in seen:
                add("id-duplicate", f"{pointer}/{i}/{key}", f"{what} {name!r} is declared twice",
                    "Rename or merge them", stage="refs")
            seen.add(name)

    def identifier(value, pointer):
        if value is not None and not ID.match(value):
            add("id-format", pointer, f"{value!r} is not a stable lowercase ID", "Use ^[a-z][a-z0-9_]*$",
                stage="refs")

    unique(destinations, "id", "/destinations", "destination")
    unique(sheets, "id", "/sheets", "sheet")
    unique(entities, "name", "/data_entities", "entity")
    unique(state, "name", "/win_state", "state")
    by_entity = {e["name"]: e for e in entities if "name" in e}
    roles = {}
    for item in state:
        roles.setdefault(item.get("role"), []).append(item)

    actions, action_ids, sent = [], set(), {}
    for i, d in enumerate(destinations):
        at = f"/destinations/{i}"
        identifier(d.get("id"), at + "/id")
        unique(d.get("actions", []), "id", at + "/actions", "action")
        for j, a in enumerate(d.get("actions", [])):
            identifier(a.get("id"), f"{at}/actions/{j}/id")
            actions.append((f"{at}/actions/{j}", a))
            action_ids.add(a.get("id"))
            if "msg" in a:
                sent[a["msg"]] = a.get("id")

    mutations = []
    for i, e in enumerate(entities):
        at = f"/data_entities/{i}"
        unique(e.get("fields", []), "name", at + "/fields", "field")
        fields = {f.get("name") for f in e.get("fields", [])}
        id_field = e.get("id_field")
        if id_field is not None and id_field not in fields:
            add("ref-entity", at + "/id_field", f"id_field {id_field!r} is not a field", "Add the field",
                stage="refs")
        template = e.get("row_id_template")
        if template is not None and (not id_field or "${" + id_field + "}" not in template):
            add("id-row-template", at + "/row_id_template", "the row ID does not contain the entity's id field",
                'Use "item_${id}" with id_field "id"', stage="refs")
        if e.get("storage") in ("keyed_json", "defaults") and e.get("storage") == "keyed_json" and not id_field:
            add("required", at, "a stored entity needs id_field", 'Add "id_field"', stage="refs")
        for j, m in enumerate(e.get("mutations", [])):
            mutations.append((f"{at}/mutations/{j}", e, m))

    triggers = action_ids | set(LIFECYCLE)
    for _, _, m in mutations:
        triggers |= {m.get("name"), m.get("msg")}
    for s in sheets:
        triggers |= {s.get("cancel_msg"), s.get("confirm_msg")}
    triggers |= set(sent)
    triggers |= {f.get(k) for f in effects for k in ("result_msg", "replay_msg")}

    unique(sheets, "id", "/sheets_ids", "sheet")
    drafts = roles.get("draft", [])
    sheet_ids = {s.get("id") for s in sheets}
    for i, s in enumerate(sheets):
        at = f"/sheets/{i}"
        identifier(s.get("id"), at + "/id")
        unique(s.get("fields", []), "name", at + "/fields", "sheet field")
        trigger = s.get("trigger_action")
        if trigger is not None and trigger not in action_ids:
            add("ref-action", at + "/trigger_action", f"no action has the ID {trigger!r}",
                "Declare the action on a destination", stage="refs")
        entity = by_entity.get(s.get("entity"))
        if "entity" in s and entity is None:
            add("ref-entity", at + "/entity", f"no entity {s['entity']!r}", "Declare it in data_entities",
                stage="refs")
        elif entity is not None:
            known = {f.get("name") for f in entity.get("fields", [])}
            for j, f in enumerate(s.get("fields", [])):
                if s.get("mode") == "edit" and f.get("name") not in known:
                    add("ref-entity", f"{at}/fields/{j}/name", f"{entity['name']} has no field {f.get('name')!r}",
                        "Add the field or fix the name", stage="refs")
        if drafts and not any(d.get("for_sheet") == s.get("id") for d in drafts):
            add("ref-draft", at, "the sheet has no draft state",
                'Add a win_state with role "draft" and for_sheet', stage="refs")
        elif not drafts and s.get("fields"):
            add("ref-draft", at, "the sheet has fields but no draft state",
                'Add a win_state with role "draft" and for_sheet', stage="refs")
        if "cancel_msg" in s and not s["cancel_msg"]:
            add("sheet-cancel", at + "/cancel_msg", "the sheet has no Cancel message", "Add sh.cancel(.Msg)")
        elif "cancel_msg" not in s:
            add("sheet-cancel", at, "the sheet has no Cancel message", "Add sh.cancel(.Msg)")
        if s.get("mode") == "edit" and s.get("dirty_guard") == "none":
            add("sheet-dirty", at + "/dirty_guard", "an edit sheet would drop changes on swipe down",
                "Use sh.dirty(has_changes, .AskDiscard)")
        if any(f.get("required") for f in s.get("fields", [])) and s.get("confirm_enabled_when") != "required_filled":
            add("sheet-confirm", at, "confirm stays enabled while required fields are empty",
                'Set confirm_enabled_when to "required_filled"')
    for i, item in enumerate(state):
        if item.get("role") == "draft" and item.get("for_sheet") not in sheet_ids:
            add("ref-draft", f"/win_state/{i}", "the draft names no declared sheet", "Set for_sheet", stage="refs")

    ios = "ios" in app.get("targets", [])
    visible = [d for d in destinations if d.get("platform", "all") in ("all", "ios", "ios_only")]
    for i, d in enumerate(destinations):
        at, content = f"/destinations/{i}", d.get("content", {})
        entity = content.get("entity")
        if entity is not None and entity not in by_entity:
            add("ref-entity", at + "/content/entity", f"no entity {entity!r}", "Declare it in data_entities",
                stage="refs")
        empty = d.get("empty", {})
        if empty.get("action") and empty["action"] not in action_ids:
            add("ref-action", at + "/empty/action", f"no action has the ID {empty['action']!r}",
                "Declare the action", stage="refs")
        if content.get("kind") in ("collection", "list", "grid", "adaptive") and "empty" not in d:
            add("empty-missing", at, "a data view without an empty state",
                "Add empty {symbol,title,body}; use p.empty_state")
        if (content.get("search") or content.get("filter")) and \
                (d.get("empty_filtered") is None or d.get("empty_filtered") == d.get("empty")):
            add("empty-filtered-missing", at, "search needs its own 'no matches' state",
                "Add empty_filtered, different from empty")
        if content.get("selection", "none") != "none":
            record = by_entity.get(entity, {})
            if not roles.get("selection") or not record.get("id_field"):
                add("selection-state", at + "/content/selection", "selection needs a SelectionSet and stable row IDs",
                    'Add a win_state with role "selection" and an entity id_field')
        detail = d.get("detail")
        if detail:
            identifier(detail.get("id"), at + "/detail/id")
            record = by_entity.get(detail.get("entity"))
            if record is None:
                add("ref-entity", at + "/detail/entity", f"no entity {detail.get('entity')!r}",
                    "Declare it in data_entities", stage="refs")
            elif entity and detail.get("entity") != entity:
                add("ref-entity", at + "/detail/entity", "the detail shows another entity than the list",
                    "Use the list's entity", stage="refs")
            elif not record.get("id_field") or not record.get("row_id_template"):
                add("ios-detail-entity", at + "/detail", "the detail entity has no stable row ID",
                    'Add id_field and row_id_template "item_${id}"')
            if ios and (not roles.get("path") or not app.get("nav_path")):
                add("ios-nav-missing", at + "/detail", "a detail page needs a NavPath on iPhone",
                    "Set app.nav_path, add a path state, and use d.pushed_page or d.pages(win.path)")
    if ios and destinations and not visible:
        add("ios-unreachable", "/destinations", "no destination is visible on iOS", "Make one platform all or ios")
    if app.get("accessory") == "player_bar" and ios and len(visible) < 2:
        add("accessory-destinations", "/app/accessory", "the tab accessory needs two iOS destinations",
            "Add a second destination")
    if len(roles.get("path", [])) > 1:
        add("id-duplicate", "/win_state", "more than one navigation path", "Keep one path state", stage="refs")

    kinds = {}
    for i, f in enumerate(effects):
        kinds.setdefault(f.get("kind"), []).append((f"/effects/{i}", f))
    for i, f in enumerate(effects):
        at, trigger = f"/effects/{i}", f.get("trigger")
        if trigger is not None and trigger not in triggers:
            # A PascalCase name can be a Msg that a control sends without a declared action.
            message = bool(re.match(r"[A-Z]", trigger))
            add("ref-action", at + "/trigger", f"nothing declares the trigger {trigger!r}",
                "Declare the action or mutation, or use on_startup/foreground/background/time_changed",
                "warning" if message else "error", "refs")
        if f.get("kind") in ("net_get", "net_post_json", "work") and not f.get("result_msg"):
            add("async-states", at, "no result message, so no loading or error state",
                "Add result_msg and show loading and failure with a retry", "warning")
    seen_files, seen_keys = {}, set()
    for i, f in enumerate(effects):
        at = f"/effects/{i}"
        kind, key, file = f.get("kind"), f.get("key"), f.get("file")
        if key and (kind, key) in seen_keys:
            add("effect-keyed", at + "/key", f"two {kind} effects share the key {key!r}",
                "Keyed results keep only the latest; use distinct keys")
        seen_keys.add((kind, key))
        if file and kind in ("load_data", "save_data") and seen_files.setdefault(file, key) != key:
            add("effect-keyed", at + "/key", f"load and save of {file} use different keys", "Use one key per file")

    def effect_for(kind, mutation):
        names = {mutation.get("name"), mutation.get("msg")}
        names |= {sent_id for msg, sent_id in sent.items() if msg in names}
        names |= {s.get("confirm_msg") for s in sheets if s.get("trigger_action") in names}
        return [(at, f) for at, f in kinds.get(kind, []) if f.get("trigger") in names]

    for at, entity, m in mutations:
        removes = m.get("kind") == "delete" or m.get("kind") == "update" and m.get("destructive")
        undo = m.get("undo")
        if removes and undo not in (True, "notice") and m.get("confirm") != "destructive":
            add("undo-missing", at, f"{m.get('name')} destroys data with no way back",
                'Set undo (fx.undo and fx.notice) or confirm "destructive"')
        if undo in (True, "notice"):
            found = effect_for("undo", m)
            if not found:
                add("undo-effect-missing", at, f"{m.get('name')} has undo but no undo effect",
                    "Add an undo effect with the same trigger", "error" if removes or undo == "notice" else "warning")
            if undo == "notice" and not effect_for("notice", m):
                add("undo-effect-missing", at, f"{m.get('name')} has no notice that offers Undo",
                    "Add a notice effect with the same trigger")
    for at, f in kinds.get("undo", []):
        if not f.get("replay_msg"):
            add("undo-replay-missing", at, "undo without a replay message", "Add replay_msg")

    persisted = {kind for kind in kinds}
    for i, e in enumerate(entities):
        at = f"/data_entities/{i}/storage"
        if e.get("storage") == "keyed_json":
            loads = kinds.get("load_data", [])
            if not loads or "save_data" not in persisted:
                add("storage-effects", at, "keyed storage needs load_data and save_data",
                    "Add both, and guard against a corrupt file")
            elif not any(f.get("result_msg") for _, f in loads):
                add("storage-effects", at, "the load has no result message", "Add result_msg to load_data")
        if e.get("storage") == "defaults" and not {"defaults_get", "defaults_set"} <= persisted \
                and "tabbed-settings" not in plan.get("recipes_used", []):
            add("storage-effects", at, "defaults storage needs defaults_get and defaults_set", "Add both effects")
    for at, entity, m in mutations:
        if m.get("kind") == "reorder" and not any(d.get("content", {}).get("reorder") for d in destinations):
            add("reorder-effect", at, "no destination allows reordering", "Set content.reorder", "warning")

    consumed = {f.get("trigger") for f in effects} | {m.get(k) for _, _, m in mutations for k in ("name", "msg")}
    consumed |= {s.get(k) for s in sheets for k in ("cancel_msg", "confirm_msg")}
    opened = {s.get("trigger_action") for s in sheets}
    for at, a in actions:
        if a.get("msg") and a["msg"] not in consumed and a.get("id") not in consumed | opened:
            add("msg-unreachable", at + "/msg", f"nothing handles {a['msg']}",
                "Wire it to a mutation, effect or sheet, or remove it", "warning")
    for i, s in enumerate(sheets):
        if s.get("trigger_action") not in action_ids:
            add("destination-unreachable", f"/sheets/{i}", "nothing opens this sheet", "Add the trigger action",
                "warning")

    used = plan.get("recipes_used", [])
    unique([{"id": r} for r in used], "id", "/recipes_used", "recipe")
    contents = [d.get("content", {}) for d in destinations]
    placements = {a.get("placement", "") for _, a in actions}
    details = [d["detail"] for d in destinations if d.get("detail")]
    has_kind = lambda *names: any(name in kinds for name in names)  # noqa: E731
    # recipe -> (the plan calls for it, any of these also covers it)
    matrix = {
        "keyed-store": (any(e.get("storage") == "keyed_json" for e in entities), ()),
        "search-filter": (any(c.get("search") or c.get("filter") for c in contents), ()),
        "sheet-form": (bool(sheets), ()),
        "master-detail": (bool(details) and not any(c.get("kind") == "adaptive" for c in contents), ("adaptive-grid",)),
        "undo-redo": (has_kind("undo"), ()),
        "adaptive-grid": (bool(details) and any(c.get("kind") == "adaptive" for c in contents), ()),
        "tabbed-settings": (bool(app.get("settings")) or any(d.get("settings") for d in destinations), ()),
        "media-player": (app.get("accessory") == "player_bar", ()),
        "async-fetch": (has_kind("net_get", "net_post_json"), ()),
        "drag-reorder": (any(c.get("reorder") for c in contents), ()),
        "worker": (has_kind("work"), ()),
        "multi-window": (has_kind("save_win_state"), ()),
        "context-menu": (bool(placements & {"context_menu", "row_swipe_leading"}), ()),
        "custom-canvas": (any(c.get("kind") == "canvas" for c in contents), ()),
    }
    for i, name in enumerate(used):
        if recipes and name not in recipes:
            add("recipe-unknown", f"/recipes_used/{i}", f"there is no recipe {name!r}",
                "Run ./bin/bk recipe list", stage="refs")
        elif name in matrix and not matrix[name][0] and name not in ("context-menu", "master-detail"):
            add("recipe-unused", f"/recipes_used/{i}", f"nothing in the plan needs {name}", "Remove it", "warning")
    for name, (wanted, others) in matrix.items():
        if wanted and name not in used and not set(others) & set(used):
            add("recipe-missing", "/recipes_used", f"the plan calls for the {name} recipe",
                f"Run ./bin/bk recipe show {name} and follow it", "warning")


def drift(plan, app_dir, check):
    """Lexical comparison of the plan with the code written from it."""
    sources = {}
    for name in ("state.blood", "draw.blood"):
        try:
            sources[name] = re.sub(r"//[^\n]*", "", read(os.path.join(app_dir, "src", name)))
        except OSError:
            return check.add("drift-source", "", f"there is no src/{name}", "Give --app DIR")
    draw, both = sources["draw.blood"], "\n".join(sources.values())

    def need(found, code, pointer, message, fix):
        if not found:
            check.add("drift-" + code, pointer, message, fix)

    for i, d in enumerate(plan.get("destinations", [])):
        at, ident = f"/destinations/{i}", re.escape(d.get("id", ""))
        need(re.search(r'\b(destination|page)\(\s*"' + ident + '"', draw), "destination", at,
             f"draw.blood has no destination {d.get('id')!r}", "Add it with app.destination or app.page")
        if d.get("empty"):
            need("empty_state" in draw, "empty", at + "/empty", "no empty_state", "Add p.empty_state")
        if d.get("detail"):
            need(re.search(r"\b(detail|pushed_page|pages|nav_path)\s*\(", draw), "detail", at + "/detail",
                 "no detail navigation", "Use d.detail/d.pushed_page or d.pages")
        if d.get("settings"):
            need("settings_window" in draw or re.search(r'\b(destination|page)\(\s*"settings"', draw), "settings",
                 at, "no settings", "Use app.settings_window")
    for i, s in enumerate(plan.get("sheets", [])):
        at = f"/sheets/{i}"
        need(re.search(r'\bsheet\(\s*"' + re.escape(s.get("id", "")) + '"', draw), "sheet", at,
             f"no sheet {s.get('id')!r}", "Add app.sheet with this ID")
        need(".cancel(" in draw, "sheet", at, "no sheet Cancel", "Add sh.cancel")
        if s.get("dirty_guard") not in (None, "none"):
            need(".dirty(" in draw, "sheet", at, "no dirty guard", "Add sh.dirty")
    kinds = {f.get("kind") for f in plan.get("effects", [])}
    for kind, call, code in (("undo", "undo", "undo"), ("notice", "notice", "undo"),
                             ("load_data", "load_data", "storage"), ("save_data", "save_data", "storage")):
        if kind in kinds:
            need(re.search(r"\bfx\.(app\.)?" + call + r"\w*\s*\(", both), code, "/effects",
                 f"the code never calls fx.{call}", f"Call fx.{call}")


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def manifest_ids(folder):
    bases = [folder]
    while os.path.dirname(bases[-1]) != bases[-1]:
        bases.append(os.path.dirname(bases[-1]))
    for base in bases + [os.path.dirname(HERE)]:
        for name in ("recipes/manifest.json", "vendor/bloodkit/recipes/manifest.json"):
            try:
                data = json.loads(read(os.path.join(base, name)))
                items = data.get("recipes", data) if isinstance(data, dict) else data
                return {item["id"] for item in items}
            except (OSError, ValueError, KeyError, TypeError):
                continue
    return set()


def analyse(path, code_dir=None, strict=False):
    """(status, diagnostics) for one plan file."""
    path = os.path.abspath(path)
    name = os.path.relpath(path)
    if name.startswith(".."):
        name = path
    try:
        text = read(path)
        data = json.loads(text)
        if not isinstance(data, dict):
            raise ValueError("the top level is not an object")
    except (OSError, ValueError, RecursionError) as error:
        return 2, [diagnostic("plan/parse", str(error), name, getattr(error, "lineno", None),
                              getattr(error, "colno", None), "Fix the JSON syntax", "error", "schema")]
    check = Check(positions(text), name)
    if data.get("schema") != 1 or data.get("schema") is True:
        check.add("schema-version", "/schema", "unknown or missing schema version", 'Set "schema": 1', stage="schema")
    plan = check.shape(data, ROOT, "")
    rules(plan, check, manifest_ids(os.path.dirname(path)))
    if code_dir is not None:
        drift(plan, code_dir, check)
    if strict:
        for item in check.items:
            item["severity"] = "error"
    return int(any(item["severity"] == "error" for item in check.items)), check.items


def options(argv):
    if not argv or argv[0] in ("-h", "--help"):
        raise ValueError(USAGE)
    if argv[0] != "check":
        raise ValueError(f"unknown command {argv[0]!r}\n{USAGE}")
    found = {"spec": None, "app": None, "--json": False, "--strict": False, "--code": False}
    words = iter(argv[1:])
    for word in words:
        if word in ("--json", "--strict", "--code"):
            found[word] = True
        elif word == "--app" and (value := next(words, None)):
            found["app"] = value
        elif word.startswith("-") or found["spec"]:
            raise ValueError(f"unexpected {word!r}\n{USAGE}")
        else:
            found["spec"] = word
    return found


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    try:
        args = options(argv)
    except ValueError as error:
        print(f"bk: plan: {error}" if "--help" not in argv and "-h" not in argv else USAGE, file=sys.stderr)
        return 0 if "--help" in argv or "-h" in argv else 2
    base = args["app"] or "."
    path = args["spec"] or os.path.join(base, "ui_spec.json")
    if not os.path.exists(path):
        if args["spec"]:
            print(f"bk: plan: there is no {path}", file=sys.stderr)
            return 2
        return 0
    code_dir = None
    if args["--code"]:
        code_dir = base if args["app"] else os.path.dirname(os.path.abspath(path))
        if not os.path.isdir(os.path.join(code_dir, "src")):
            for child in sorted(os.listdir(code_dir)):
                if os.path.isfile(os.path.join(code_dir, child, "src", "state.blood")):
                    code_dir = os.path.join(code_dir, child)
                    break
    status, items = analyse(path, code_dir, args["--strict"])
    groups = [item.pop("group") for item in items]
    if args["--json"]:
        stages = [dict(name=name, ok=not any(g == name and i["severity"] == "error" for g, i in zip(groups, items)))
                  for name in ("schema", "refs", "rules")]
        print(json.dumps(dict(schema_version=1, command="plan", ok=status == 0, exit_code=status, stages=stages,
                              diagnostics=items), separators=(",", ":")))
    else:
        for item in items:
            where = f"{item['file']}:{item['line']}" if item["line"] else item["file"]
            print(f"{where}: {item['severity']} {item['code']}: {item['message']} — {item['fix']}")
        print("plan ok" if not items else f"plan: {len(items)} finding(s)")
    return status


if __name__ == "__main__":
    sys.exit(main())
