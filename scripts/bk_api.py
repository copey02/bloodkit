"""Small public receiver index, derived from the pinned compiler's signatures."""
import argparse
import difflib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ALIASES = dict(app="App", p="Page", d="Destination", c="Collection", r="Row",
               f="Form", s="Section", sh="Sheet", fx="Effects", m="Menu", st="UiStackScope",
               cv="CanvasScope", g="GridItem", i="AdaptiveItem", a="Accessory", n="NowPlaying", b="ButtonRow", h="PageHeader", w="Worker")
OWNERS = list(ALIASES.values()) + """
Cover NowMenu MenuBarScope
NavPath SelectionSet
Chat ChatComposer ChatPrompt ChatStep ChatStepOptions ChatMessageOptions ChatPictures ChatChoices ChatCompletion ChatQueued
RichFind UiRichSelection MarkdownOptions CodeOptions DiffOptions
TableColumn SwipeAction NotifyAction CanvasDragOptions DataLoadResult UiClock
UiTestHarness UiSim UiMockEnv UiAuditReport UiAuditFinding UiAuditProfile UiSimTimer
UiScene NetRule UiNetDeadline UiFrameOutcome UiAdvanceOutcome UiChaosWindow UiChaosSession
Db DbArg DbDurability DbExecResult DbQueryResult DbState DbStmt DbTxResult DbValue
DiffDoc DiffHunk DiffLine
MdBlock MdBlockLayout MdCell MdDoc MdLink MdRow MdSpan
MotionResolve PlanChange PlanDiff PlanMove PlanNode PlanPropChange PlanSnapshot
ScrollAxisState Spring1D
TextAreaOptions UiFindHit UiInspectorLimits UiLayoutCache UiLayoutCacheEntry UiLayoutKey
UiMdStreamState UiMenuAnchor UiStyleRun UiTextBlock UiTextBox UiTextBuilder UiTextCopy
UiTextLayout UiTextLine UiTextLink UiTextPos UiTextSizing UiTextSpan UiUndoEntry
UiUndoOutcome UiUndoStore
Derived FieldError HlDoc HlFind HlLang HlLexer HlLine HlTok ThumbHashImage
UiEmptyKind UiSel UiTextQuad UiTextViewport
DirFrame UiAxNote UiFuzzyHit UiLasso UiTableRuntime UiTableView
UiStackNode UiStackStyle Identifiable Id Selection Draft UiAuditOptions
DbUndoResult DbUndoStatus UiUndoHistoryItem
""".split()
FUNCTIONS = set("""
fnv1a_u32 ui_audit_app ui_audit_frame ui_audit_inputs ui_audit_plan
ui_audit_profiles ui_contrast_ratio ui_host_measure_style ui_host_symbol_size
ui_chaos_audit ui_chaos_bounded ui_chaos_clean ui_chaos_content ui_chaos_fuzz ui_chaos_inject
ui_chaos_no_regression ui_chaos_recovered ui_chaos_scene ui_chaos_stable ui_chaos_storage
ui_chaos_text ui_chaos_virtual
ctx_add_native_pulse_grid ctx_add_text_centered_style ctx_add_text_truncated_style
ctx_add_wrapped_text_style ctx_add_wrapped_text_style_clamped ctx_wrap_lines_style
diff_layout diff_parse diff_plain_text host_show_pictures
ios_project_velocity ios_project_velocity_normal ios_region_fit ios_rubber_band_inverse
ios_safe_center_x md_block_key md_layout md_layout_with_prev md_links md_parse md_plain_text
md_stream_update motion_resolve plan_diff plan_diff_json plan_snapshot plan_snapshot_json
spring_at ui_build_menu_builder ui_builder_add_box ui_builder_add_link ui_builder_add_run
ui_builder_begin_block ui_builder_end_block ui_builder_finish ui_builder_finish_line
ui_builder_new ui_builder_newline ui_detail_reveal_should_open ui_fnv1a64 ui_fnv1a64_add
ui_mac_inspector_limits ui_menu_action_id ui_native_text_event_flags ui_open_menu_anchor
ui_parse_dropped_paths ui_picture_paths_pack ui_platform_symbol ui_text_find
ui_text_layout_plain ui_text_line_at ui_text_line_range ui_text_measure_approx
ui_text_plain_range ui_text_pos_at ui_text_quads ui_text_query_fold ui_text_visible_span_count
all_valid ctx_value_font email error_for first_error hl_lang_table hl_layout_line hl_scan_line
min_length required submit_or_show thumbhash_aspect thumbhash_average thumbhash_decode
ui_audit_contrast_profiles ui_audit_craft_app ui_audit_craft_form ui_audit_craft_plan
ui_audit_craft_rules ui_audit_craft_split ui_fold_match ui_grapheme_ceil ui_grapheme_floor
ui_line_for_plain ui_sel_line_range ui_sel_word_range ui_text_sel_rects
ctx_dir_rect ctx_dir_x ctx_is_rtl ctx_pop_dir_pane ctx_pop_force_ltr ctx_push_dir_pane
ctx_push_force_ltr ios_edit_menu symbol_mirrors_rtl
mac_row_selection_bar mac_table_header_arranged table_apply_layout table_edge_at
table_layout_text table_shown_columns ui_command_match ui_command_rank ui_fuzzy_match
ui_lasso_rect ui_menu_destination ui_table_event ui_table_menu_action ui_table_sync
ui_accent ui_accent_backdrop ui_accent_ink ui_audit_app_vm_ex ui_audit_profiles_with ui_ax_reflow
ui_icon_for_dir ui_lead_x ui_legible ui_mirror_x ui_pseudo_double ui_pseudo_rtl_text
ui_stack_fill ui_stack_ink ui_stack_layout ui_stack_pill_parts ui_text_x ui_trail_x
""".split())
# Public names docs/llms.txt does not list yet: {owner: {member, ...}}, or None for a whole type. `show` prints them and
# the index leaves them out until llms.txt is regenerated.
PENDING = {}
# Files of work in progress. What they add to a type above is pending as well, so a new member needs no change here.
PENDING_FILES = """
ui_mac_settings ui_mac_inspector ui_disclosure ui_outline ui_scope_chips ui_banners_progress ui_page_bars ui_motion_live
ui_runtime_photos
""".split()
# Members in those files that llms.txt does list.
LISTED = {"App.settings_window"}
# Things apps ask for that no declarative control draws.
UNSUPPORTED = {
    "webview": "No built-in web view. fx.open_url opens a page in the browser.",
    "pdf": "No built-in PDF view.",
    "map": "No built-in map view. fx.open_url can open one in Maps.",
    "camera": "No built-in camera view. fx.pick_photo picks an existing photo.",
    "video": "No declarative video control. Low-level playback is in docs/LOW_LEVEL_API.md.",
}
DECL = re.compile(r"(?:@\w+(?:\([^)]*\))?\s+)*pub\s+(fn|struct|enum|trait)\s+([A-Za-z_]\w*(?:\.\w+)?)")
DOC_LINES = 12

MEMORY = {}  # (root, kit) -> (stamp, signatures), for bkd
DETAILS = {}  # (root, kit) -> (signatures, details), for bkd: every_signature returns the same ones until a source changes


def signatures(kit, root=".", env=None):
    """{owner: {member: signature}, "Functions": {name: signature}}, as the index lists them."""
    new = pending_members(Path(root, kit or "bloodkit"))
    return {owner: {name: sig for name, sig in members.items()
                    if name not in (PENDING.get(owner) or ()) and f"{owner}.{name}" not in new}
            for owner, members in every_signature(kit, root, env).items()
            if PENDING.get(owner, ()) is not None}


def pending_members(folder):
    """The "Type.member" names that PENDING_FILES declare, but for LISTED."""
    found = set()
    for name in PENDING_FILES:
        path = Path(folder, "src", name + ".blood")
        if path.exists():
            found.update(m[2] for m in map(DECL.match, path.read_text().splitlines()) if m and m[1] == "fn" and "." in m[2])
    return found - LISTED


def source_docs(folder):
    """name -> {"doc": [lines], "type": declaration} for the kit's public items; `type` only for types."""
    found = {}
    for path in sorted(Path(folder, "src").rglob("*.blood")):
        lines = path.read_text().splitlines()
        doc = []
        for at, line in enumerate(lines):
            if line.startswith("///"):
                doc.append(line[3:].removeprefix(" "))
                continue
            match = DECL.match(line)
            if match:
                kind, name = match.groups()
                item = found[name] = {"doc": doc}
                if kind != "fn":
                    end = at
                    if "{" in line and "}" not in line:
                        end = next((i for i in range(at + 1, len(lines)) if lines[i] == "}"), at)
                    item["type"] = "\n".join(lines[at:end + 1])
            if not line.startswith("@"):
                doc = []
    return found


def signature_details(kit, root=".", env=None):
    """name -> {"sig", "doc"} for every member, function and public type, with its `///` block (12 lines at most).
    A type's "sig" is its declaration, fields included."""
    every = every_signature(kit, root, env)
    held = DETAILS.get((str(root), kit))
    if kit and held and held[0] is every:
        return held[1]
    source = source_docs(Path(root, kit or "bloodkit"))
    details = {name: {"sig": item["type"], "doc": item["doc"][:DOC_LINES]}
               for name, item in source.items() if "type" in item}
    for owner, members in every.items():
        for member, sig in members.items():
            name = member if owner == "Functions" else owner + "." + member
            details[name] = {"sig": sig, "doc": source.get(name, {}).get("doc", [])[:DOC_LINES]}
    DETAILS[str(root), kit] = every, details
    return details


def every_signature(kit, root, env):
    cache = Path(root, "build/bk-api.json")
    sources = [Path(__file__), Path(root, "workspace.blood"), Path(root, "package.lock")]
    if kit:
        sources.extend(Path(root, kit, "src").rglob("*.blood"))
    stamp = {str(p): p.stat().st_mtime_ns for p in sources if p.exists()}
    held = MEMORY.get((str(root), kit))
    if held and held[0] == stamp:
        return held[1]
    if cache.exists():
        old, data = json.loads(cache.read_text())
        if old == stamp:
            MEMORY[str(root), kit] = stamp, data
            return data
    result = subprocess.check_output(["blood", "map", "bloodkit", "--docs", "--json"], cwd=root, env=env)
    data = {name: {} for name in OWNERS + [n for n in PENDING if n not in OWNERS and n != "Functions"]}
    data["Functions"] = {}
    functions = FUNCTIONS | PENDING.get("Functions", set())
    for item in json.loads(result)["sigs"]:
        parts = item["name"].split(".")
        if len(parts) == 3 and parts[1] in data and item["visibility"] == "pub":
            data[parts[1]][parts[2]] = item["sig"]
        elif len(parts) == 2 and parts[0] == "bloodkit" and parts[1] in functions and item["visibility"] == "pub":
            data["Functions"][parts[1]] = item["sig"]
    if not any(data.values()):
        sys.exit("No BloodKit members found in blood map")
    cache.parent.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=cache.parent, delete=False) as out:
        json.dump([stamp, data], out)
    os.replace(out.name, cache)
    MEMORY[str(root), kit] = stamp, data
    return data


def record(name, hit, root):
    try:
        import trace_dx
        trace_dx.lookup("api", "show", name, hit, name if hit else None, root)
    except ImportError:
        pass


def main(argv=None, root=".", kit=None, env=None):
    parser = argparse.ArgumentParser(prog="bk api")
    parser.add_argument("action", choices=["show", "index"], default="index", nargs="?")
    parser.add_argument("names", nargs="*")
    args = parser.parse_args(argv)
    if bool(args.names) != (args.action == "show"):
        parser.error("use bk api index or bk api show p.virtual_list [Type.member ...]")
    kit = kit or os.environ.get("BK_KIT")
    if args.action == "index":
        print("bk api show p.virtual_list | docs/API.md")
        aliases = {v: k for k, v in ALIASES.items()}
        for owner, methods in signatures(kit, root, env).items():
            label = owner + ("=" + aliases[owner] if owner in aliases else "")
            print(label, *sorted(methods))
        return 0
    data = every_signature(kit, root, env)
    details = signature_details(kit, root, env)
    status = 0
    for name in args.names:
        receiver, _, member = name.partition(".")
        owner = ALIASES.get(receiver, receiver)
        methods = data.get(owner, {})
        key = f"{owner}.{member}" if member else name if name in data["Functions"] else owner
        item = details.get(key)
        record(name, item is not None, root)
        if item:
            for line in item["doc"]:
                print(("/// " + line).rstrip())
            if not member and methods and key not in data["Functions"]:
                print(item["sig"].splitlines()[0].rstrip(" {"))
                print("Members:", *sorted(methods))
            else:
                print(item["sig"])
            continue
        status = 1
        hint = UNSUPPORTED.get((member or receiver).lower().replace("_", ""))
        if hint:
            print(f"{name}: {hint} See docs/API.md#capability-matrix.", file=sys.stderr)
            continue
        options = sorted(methods or [k for k in data if k])
        near = difflib.get_close_matches(member if methods else receiver, options, n=1)
        hint = " Did you mean " + near[0] + "?" if near else ""
        print(f"Unknown {name}.{hint} Available:", *options, file=sys.stderr)
    return status


if __name__ == "__main__":
    sys.exit(main())
