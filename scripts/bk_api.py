"""Small public receiver index, derived from the pinned compiler's signatures."""
import argparse
import difflib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ALIASES = dict(app="App", p="Page", d="Destination", c="Collection", r="Row",
               f="Form", s="Section", sh="Sheet", fx="Effects", m="Menu")
OWNERS = list(ALIASES.values()) + """
ButtonRow Accessory Cover GridItem CanvasScope NowPlaying NowMenu MenuBarScope
NavPath SelectionSet Worker
UiTestHarness UiSim UiMockEnv UiAuditReport UiAuditFinding UiAuditProfile UiSimTimer
Db DbArg DbDurability DbExecResult DbQueryResult DbState DbStmt DbTxResult DbValue
DiffDoc DiffHunk DiffLine
MdBlock MdBlockLayout MdCell MdDoc MdLink MdRow MdSpan
MotionResolve PlanChange PlanDiff PlanMove PlanNode PlanPropChange PlanSnapshot
ScrollAxisState Spring1D
TextAreaOptions UiFindHit UiInspectorLimits UiLayoutCache UiLayoutCacheEntry UiLayoutKey
UiMdStreamState UiMenuAnchor UiStyleRun UiTextBlock UiTextBox UiTextBuilder UiTextCopy
UiTextLayout UiTextLine UiTextLink UiTextPos UiTextSizing UiTextSpan UiUndoEntry
UiUndoOutcome UiUndoStore
""".split()
FUNCTIONS = set("""
fnv1a_u32 ui_audit_app ui_audit_frame ui_audit_inputs ui_audit_plan
ui_audit_profiles ui_contrast_ratio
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
""".split())


def signatures(kit):
    cache = Path("build/bk-api.json")
    sources = [Path(__file__), Path("workspace.blood"), Path("package.lock")]
    if kit:
        sources.extend(Path(kit, "src").rglob("*.blood"))
    stamp = {str(p): p.stat().st_mtime_ns for p in sources if p.exists()}
    if cache.exists():
        old, data = json.loads(cache.read_text())
        if old == stamp:
            return data
    result = subprocess.check_output(["blood", "map", "bloodkit", "--docs", "--json"])
    data = {name: {} for name in OWNERS}
    data["Functions"] = {}
    for item in json.loads(result)["sigs"]:
        parts = item["name"].split(".")
        if len(parts) == 3 and parts[1] in data and item["visibility"] == "pub":
            data[parts[1]][parts[2]] = item["sig"]
        elif len(parts) == 2 and parts[0] == "bloodkit" and parts[1] in FUNCTIONS and item["visibility"] == "pub":
            data["Functions"][parts[1]] = item["sig"]
    if not any(data.values()):
        sys.exit("No BloodKit members found in blood map")
    cache.parent.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=cache.parent, delete=False) as out:
        json.dump([stamp, data], out)
    os.replace(out.name, cache)
    return data


def main():
    parser = argparse.ArgumentParser(prog="bk api")
    parser.add_argument("action", choices=["show", "index"], default="index", nargs="?")
    parser.add_argument("names", nargs="*")
    args = parser.parse_args()
    if bool(args.names) != (args.action == "show"):
        parser.error("use bk api index or bk api show p.virtual_list [Type.member ...]")
    data = signatures(os.environ.get("BK_KIT"))
    if args.action == "index":
        print("bk api show p.virtual_list | docs/API.md")
        aliases = {v: k for k, v in ALIASES.items()}
        for owner, methods in data.items():
            label = owner + ("=" + aliases[owner] if owner in aliases else "")
            print(label, *sorted(methods))
        return
    status = 0
    for name in args.names:
        receiver, _, member = name.partition(".")
        if "." not in name and name in data["Functions"]:
            print(data["Functions"][name])
            continue
        owner = ALIASES.get(receiver, receiver)
        methods = data.get(owner, {})
        if member in methods:
            print(methods[member])
        else:
            options = sorted(methods or [k for k in data if k])
            near = difflib.get_close_matches(member if methods else receiver, options, n=1)
            hint = " Did you mean " + near[0] + "?" if near else ""
            print(f"Unknown {name}.{hint} Available:", *options, file=sys.stderr)
            status = 1
    sys.exit(status)


if __name__ == "__main__":
    main()
