"""Adapt existing glass, native text and accessibility hooks in the generated host."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-command-menu/native"
OPAL = runpy.run_path(str(HERE.parent / "glass-color-picker/apple/stage.py"))
PANELS = OPAL["PANELS"]
replace = PANELS["replace"]
excerpt = PANELS["excerpt"]


def input_hooks(kit):
    # Quill for native IME and navigation, Opal for independent text undo.
    OPAL["editors"](kit)
    source = kit / "src"
    path = source / "panel_input.blood"
    old = excerpt(path.read_text(), "/// Only intercept", "pub fn App.take_panel_events")
    replace(path, old, (SRC / "input.blood").read_text() + "\n")
    replace(path, "    pub sample: colorpicker.Sample\n    pub ramps: Vec<opalkit.Ramp>", "    pub mode: str")
    replace(source / "ui_runtime.blood", "    opal_editor: u32 = 0u32",
            '    chord_mode: str = ""\n    chord_wheel: f32 = 0.0')
    # Only buttons, menu items and the hosted text field remain in this host.
    old = excerpt(path.read_text(), "            let role = match t.role", "            let j = cv.regions.len()")
    replace(path, old, """            let role = if t.role == "checkbox" { AX_ROLE_CHECKBOX } else { AX_ROLE_BUTTON }
            cv.tap_region(name, b.x, b.y, b.w, b.h, t.label, emit(.Activate(t.id.clone())))
""")
    for src in (path, source / "ui_inputs.blood"):
        replace(src, "glasscontrols.Event", "chordkit.Event", expected=src.read_text().count("glasscontrols.Event"))
    mac = kit / "mac/appkit/canvas/input_and_drag.inc"
    marker = "- (void)rightMouseUp:(NSEvent *)event"
    replace(mac, marker, "- (void)rightMouseDragged:(NSEvent *)event { [self pushMouseEvent:BK_EV_MOUSE_DRAGGED event:event]; }\n" + marker)


def keyboard(kit):
    private = kit / "ios/private"
    # The status-bar tap receiver is one point high. Its scroll indicator
    # otherwise appears to VoiceOver as an unrelated 120-page control.
    root = private / "22_root_controller_and_scene.inc"
    marker = "    _scrollToTopSentinel.isAccessibilityElement = NO;"
    replace(root, marker, marker + "\n    _scrollToTopSentinel.accessibilityElementsHidden = YES;")
    # UIKit may still have a field as first responder when the undo step
    # registers. Give the canvas keyboard control once that field closes.
    focus = private / "19_text_editing_and_focus.inc"
    marker = "            for (BKIOSCanvasView *sub in master->_subSurfaces.allValues) [sub.window endEditing:YES];"
    replace(focus, marker, marker + """
            if (master.window && ![master hasEditingResponder] && !master.bkRootViewController.presentedViewController)
                [master becomeFirstResponder];""")
    # Reuse the canvas key path outside hosted fields. Type-ahead is
    # delivered only to a visible menu by ui_panel_event.
    keys = private / "20_control_sync_and_events.inc"
    marker = "    if (!hasCmd) {"
    replace(keys, marker, marker + """
        if (!(mods & (UIKeyModifierAlternate | UIKeyModifierControl)) &&
            !self.bkRootViewController.presentedViewController &&
            ((keyCode >= UIKeyboardHIDUsageKeyboardA && keyCode <= UIKeyboardHIDUsageKeyboardZ) ||
             (keyCode == UIKeyboardHIDUsageKeyboardF10 && hasShift))) {
            // BloodKit key codes for A through Z.
            static const uint32_t letters[] = {0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6};
            BkEvent ev = {0};
            ev.kind = BK_EV_KEY_DOWN;
            ev.a = keyCode == UIKeyboardHIDUsageKeyboardF10 ? 109 : letters[keyCode - UIKeyboardHIDUsageKeyboardA];
            ev.mods = hasShift ? 1 : 0;
            bk_slot_push_event(slot, ev);
            [self requestDisplayLinkWake:YES];
            return YES;
        }""")


def surfaces(kit):
    ink = kit / "src/panel_surface.blood"
    editor = (OPAL["QUILL"] / "surface.blood").read_text().split("priv fn ui_draw_panel")[0]
    with ink.open("a") as output:
        output.write("\n" + editor + (SRC / "surface.blood").read_text())
    replace(ink, "mut ctx: RenderContext, cr: Rect, part: GlintPanel",
            "mut ctx: RenderContext, win: u64, cr: Rect, part: GlintPanel")
    marker = "    ctx_pop_decorative(mut ctx)"
    replace(ink, marker, marker + "\n    chord_field(mut rt, mut ctx, win, cr, part)")
    replace(ink, '        let m = ctx_measure_text(mut ctx, mark.text,',
            '        ctx_push_clip(mut ctx, Rect.new(r.x, r.y - 5.0, r.w, r.h + 10.0))\n'
            '        let m = ctx_measure_text(mut ctx, mark.text,')
    replace(ink, '            r.w, mark.size, mark.weight, false, ink, VIBRANCY_NONE)',
            '            r.w, mark.size, mark.weight, false, ink, VIBRANCY_NONE)\n        ctx_pop_clip(mut ctx)')


def stage(packages, target, panel_optics, art):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Chord", "dev.bloodkit.chord", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "chord"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "commands", "palette", "contextmenu", "segments", "clearsegs", "slider", '
            '"glint", "quill", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = ", ".join('Dep { name: "' + n + '" }' for n in ("chordkit", "printroom", "quillkit", "contextmenu", "glasscontrols"))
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
