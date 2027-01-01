"""Adapt existing glass, keyboard, hinge and accessibility hooks in the generated host."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-split-inspector/native"
PANELS = runpy.run_path(str(HERE.parent / "glass-controls/apple/stage.py"))
replace = PANELS["replace"]


def input_hooks(kit):
    source = kit / "src"
    path = source / "panel_input.blood"
    replace(path, "pub struct PanelEnvironment {", "pub struct PanelEnvironment {\n    pub phone: bool")
    replace(path, "PanelEnvironment { touch: app.is_ios()",
            "PanelEnvironment { phone: app.inputs.platform == PLATFORM_IOS, touch: app.is_ios()")
    for src in (path, source / "ui_inputs.blood"):
        replace(src, "glasscontrols.Event", "loomkit.Event", expected=src.read_text().count("glasscontrols.Event"))
    marker = '        116u32 => "pageup"'
    replace(path, marker, '''        1u32 => "sidebar", 34u32 => "inspector", 3u32 => "favorite",
        9u32 => "focus", 5u32 => "style", 97u32 => "pane",
        33u32 => if shift { "less" } else { "narrower" },
        30u32 => if shift { "more" } else { "wider" },
''' + marker)
    replace(path, '|| key == "down" {',
            '|| key == "down" ||\n            key == "less" || key == "more" || key == "narrower" || key == "wider" {')
    replace(path, "    hit.role = role", "    hit.role = role\n    if role == AX_ROLE_SLIDER { hit.cursor = CURSOR_RESIZE_EW }")


def keyboard(kit):
    PANELS["SHEET"]["hardware"](kit)
    private = kit / "ios/private"
    # Keep UIKit's one-point status bar tap sentinel out of the rotor.
    root = private / "22_root_controller_and_scene.inc"
    marker = "    _scrollToTopSentinel.isAccessibilityElement = NO;"
    replace(root, marker, marker + "\n    _scrollToTopSentinel.accessibilityElementsHidden = YES;")
    keys = private / "20_control_sync_and_events.inc"
    cases = [("S", 1), ("I", 34), ("F", 3), ("V", 9), ("G", 5), ("F6", 97),
             ("PageUp", 116), ("PageDown", 121), ("OpenBracket", 33), ("CloseBracket", 30)]
    replace(keys, "                case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: code = 51; break;",
            "\n".join(f"                case UIKeyboardHIDUsageKeyboard{k}: code = {n}; break;" for k, n in cases))
    replace(keys, "|| keyCode == UIKeyboardHIDUsageKeyboardTab) &&",
            "|| keyCode == UIKeyboardHIDUsageKeyboardTab ||\n"
            "             keyCode == UIKeyboardHIDUsageKeyboardOpenBracket || keyCode == UIKeyboardHIDUsageKeyboardCloseBracket) &&")


def surfaces(kit):
    ink = kit / "src/panel_surface.blood"
    # Keep long document and row titles inside their slots as the user drags.
    replace(ink, '        let m = ctx_measure_text(mut ctx, mark.text,',
            '        ctx_push_clip(mut ctx, Rect.new(r.x, r.y - 5.0, r.w, r.h + 10.0))\n'
            '        let m = ctx_measure_text(mut ctx, mark.text,')
    replace(ink, '            r.w, mark.size, mark.weight, false, ink, VIBRANCY_NONE)',
            '            r.w, mark.size, mark.weight, false, ink, VIBRANCY_NONE)\n        ctx_pop_clip(mut ctx)')


def stage(packages, target, panel_optics, art):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Loom", "dev.bloodkit.loom", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "loom"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "sidebar", "panel", "contextmenu", "segments", "clearsegs", "slider", '
            '"glint", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = ", ".join('Dep { name: "' + n + '" }' for n in ("loomkit", "atelier", "sidebar", "contextmenu", "glasscontrols"))
    replace(app / "package.blood", "deps: [", 'deps: [' + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    media.mkdir(exist_ok=True)
    for image in art:
        shutil.copy2(image, media)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    PANELS["geometry"](kit)
    PANELS["controls"](kit)
    input_hooks(kit)
    keyboard(kit)
    PANELS["metal"](kit, panel_optics)
    surfaces(kit)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
