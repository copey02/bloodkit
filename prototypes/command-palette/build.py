#!/usr/bin/env python3
"""Stage the Command Palette with its prototype dependencies in a private Blood workspace."""
import argparse
from base64 import b64encode
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile
import textwrap

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/command-palette"
SOURCE = OUT / "source"
NATIVE = OUT / "native"
FOLIO = HERE.parent / "context-menu"
PANEL = HERE.parent / "popover"
GLASS = runpy.run_path(str(PANEL / "build.py"))
ART = HERE.parent / "composer/Headlands.jpg"
COVERS = ROOT / "examples/records/covers"
IMAGES = [ART, COVERS / "night-drive.png", COVERS / "low-tide.png"]


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def workspace(folder):
    marker = folder / ".beacon-prototype"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()


def packages(folder, *, adapter=False):
    # Blood path dependencies must live inside the workspace. Keep a single
    # source for the command engine, the optical material and fold geometry.
    sources = {"commands": HERE.parent / "command-menu/core", "contextmenu": FOLIO / "core",
               "core": HERE / "core"}
    if adapter:
        sources["glass"] = HERE / "compat"
    else:
        sources["example"] = HERE / "example"
        if folder == SOURCE:
            sources["wasm"] = HERE / "wasm"
    for name, src in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(src, dest, ignore=shutil.ignore_patterns(".blood", "build"))


def stage():
    workspace(SOURCE)
    packages(SOURCE)
    shutil.copy2(HERE / "workspace.blood.in", SOURCE / "workspace.blood")


def optics(metal=False):
    # A soft shoulder keeps the sky and water distinct behind a tall panel.
    return GLASS["swap"](GLASS["optics"](metal), "0.414/max(0.001,rms)",
                         "0.445/sqrt(0.198025+rms*rms)")


def renderer():
    return GLASS["swap"](GLASS["renderer"](), ".414/Math.max(.001,rms)",
                         ".445/Math.sqrt(.198025+rms*rms)")


def web():
    wasm = OUT / "palette.wasm"
    run("blood", "build", "palette_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    shared = HERE.parent / "segments/web"
    page = (src / "index.html").read_text()
    styles = [ART.parent / "web/picker.css", shared / "style.css", PANEL / "web/style.css", src / "palette.css"]
    scripts = [shared / "icons.js", FOLIO / "web/icons.js", src / "icons.js", src / "bridge.js",
               src / "surface.js", src / "palette.js", src / "demo.js"]
    page = page.replace("/*STYLE*/", "\n".join(path.read_text() for path in styles))
    page = page.replace("/*SHADER*/", optics())
    page = page.replace("/*SCRIPT*/", renderer() + "\n".join(path.read_text() for path in scripts))
    for name, path in zip(["WASMBASE64", "ARTWORK", "NIGHT_DRIVE", "LOW_TIDE"], [wasm, *IMAGES]):
        page = page.replace(name, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("CommandPalette.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(page.replace("EMBED_FLAG", flag))
        print(OUT / name)


def examples():
    literal = (OUT / "copied-style.txt").read_text()
    snippet = (HERE / "README.md").read_text().split("```blood\n", 1)[1].split("\n```", 1)[0]
    (SOURCE / "core/src/pasted.blood").write_text(
        'namespace palette\ntest "run the catalog example in the guide" {\n'
        + textwrap.indent(snippet, "    ") + '\n}\n'
        'test "compile the style copied from the web bridge" {\n'
        '    let s = ' + literal + '\n'
        '    assert(s.material is .Regular && !s.icons && s.width == 483.0 && s.row == 53.0)\n'
        '    assert(s.radius == 21.0 && s.tint == 0.2 && s.blur == 7.5 && s.liquid == 0.425)\n}\n')
    run("blood", "test", "core")


def compat():
    folder = OUT / "compat"
    workspace(folder)
    packages(folder, adapter=True)
    (folder / "workspace.blood").write_text(
        'Workspace {\n    toolchain: "0.0.25"\n    members: ["commands", "contextmenu", "core", "glass"]\n}\n')
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", "glass", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def resources():
    return [arg for path in IMAGES for arg in ("--resource", NATIVE / path.name)]


def editor_hooks(kit, replace):
    """Use the native text area's existing list command path, including Shift+Tab."""
    shared = kit / "src/ui_runtime_shared.blood"
    marker = "priv fn ui_page_field_key(page: UiPagePlan, id: str) -> str {"
    replace(shared, marker, marker + """
    for section in page.form_sections {
        for c in section.controls {
            for p in c.panels {
                if p.frame.opened && !p.blocked && ui_key_id(p.field.id) == id { return p.field.id.clone() }
            }
        }
    }""")
    marker = 'else if ev.a == IME_CMD_TAB { "tab" } else { "escape" }'
    replace(kit / "src/ui_runtime_events.blood", marker,
            'else if ev.a == IME_CMD_BACKTAB { "backtab" } ' + marker)
    marker = "    if (selector == @selector(insertTab:)) return BK_IME_CMD_TAB;"
    replace(kit / "mac/appkit/canvas/text.inc", marker,
            marker + "\n    if (selector == @selector(insertBacktab:)) return BK_IME_CMD_BACKTAB;")
    ios = kit / "ios/private/02_text_inputs_and_controls.inc"
    marker = "    UIEdgeInsets ins = self.textContainerInset;"
    replace(ios, marker, """    if (_bkLists) {
        CGFloat pad = MAX(0, (self.bounds.size.height - self.font.lineHeight) * 0.5);
        UIEdgeInsets insets = UIEdgeInsetsMake(pad, 0, pad, 0);
        if (!UIEdgeInsetsEqualToEdgeInsets(insets, self.textContainerInset)) self.textContainerInset = insets;
    }
""" + marker)
    marker = "static uint32_t bk_list_key(UIKey *key) {"
    replace(ios, marker, marker + """
    if (key && key.keyCode == UIKeyboardHIDUsageKeyboardTab &&
        (key.modifierFlags & (UIKeyModifierShift | UIKeyModifierAlternate | UIKeyModifierCommand |
                              UIKeyModifierControl)) == UIKeyModifierShift) return BK_IME_CMD_BACKTAB;""")
    marker = "    if (_bkLists) [self bkTakeListKey:key commanded:YES];"
    replace(ios, marker, "    if (key == BK_IME_CMD_TAB && (command.modifierFlags & UIKeyModifierShift)) "
            "key = BK_IME_CMD_BACKTAB;\n" + marker)
    marker = "    if (!_bkLists || self.markedTextRange) return own;\n    NSMutableArray<UIKeyCommand *> *all = [NSMutableArray array];"
    replace(ios, marker, marker + r'''
    UIKeyCommand *back = [UIKeyCommand keyCommandWithInput:@"\t" modifierFlags:UIKeyModifierShift
                                                   action:@selector(bkListKeyCommand:)];
    back.wantsPriorityOverSystemBehavior = YES;
    [all addObject:back];''')


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    replace = GLASS["SHARED"]["replace"]
    workspace(NATIVE)
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Beacon", "dev.bloodkit.beacon", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "beacon"
    src = HERE / "apple"
    packages(NATIVE)
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "input.blood", kit / "src/palette_input.blood")
    common, marker, _ = (FOLIO / "apple/surface.blood").read_text().partition("priv fn menu_rows(")
    if not marker:
        raise RuntimeError("Update the shared Apple glass adapter")
    (kit / "src/palette_surface.blood").write_text(common + (src / "surface.blood").read_text())
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "commands", "contextmenu", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [",
            'deps: [Dep { name: "contextmenu" }, Dep { name: "palette" }, Dep { name: "lightbox" },')
    replace(kit / "package.blood", 'name: "bloodkit"',
            'name: "bloodkit"\n    deps: [Dep { name: "contextmenu" }, Dep { name: "palette" }, Dep { name: "commands" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    for path in IMAGES:
        shutil.copy2(path, NATIVE)
    photos = " ".join(shlex.quote(str(NATIVE / path.name)) for path in IMAGES)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp ' + photos + ' "$RES_DIR/"')
    GLASS["SHARED"]["photo_meter"](kit, HERE.parent / "toast/apple")
    # Expose the measured canvas and input stream only to this generated app.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub menu_events: Vec<PaletteInput> = Vec.new()
    pub unfolded: bool = false
    pub menu_origin: Point = Point.new(0.0, 0.0)""")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", """pub struct UiWindowRuntime {
    menu_area: Rect = Rect.zero()
    menu_capture: bool = false
    menu_wheel: f32 = 0.0
    photo_status: u32 = 0u32
    unfolded: bool = false""")
    replace(kit / "src/ui_runtime_events.blood", "    let next = UiFrameInputs.empty()",
            "    let next = UiFrameInputs.empty()\n    next.unfolded = inp.unfolded\n    next.menu_origin = inp.menu_origin")
    for name, host in (("events", "app"), ("ios_run", "host")):
        marker = "        ui_dev_event(mut rt, ev.kind, ev.a)"
        replace(kit / f"src/ui_runtime_{name}.blood", marker,
                marker + f"\n        if ui_menu_event(mut rt, mut inp, {host}.ctx, ev) {{ continue }}")
    ios = kit / "ios/private/11_metal_canvas_and_surfaces.inc"
    marker = "    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches"
    replace(ios, marker, (FOLIO / "apple/hinge.inc").read_text() + "\n" + marker)
    keys = kit / "ios/private/16_context_menus_and_keyboard.inc"
    marker = '        if ([@[@"escape", @"esc"] containsObject:key.lowercaseString]) key = UIKeyInputEscape;'
    replace(keys, marker, marker + r'''
        else if ([key isEqualToString:@"up"]) key = UIKeyInputUpArrow;
        else if ([key isEqualToString:@"down"]) key = UIKeyInputDownArrow;
        else if ([key isEqualToString:@"tab"]) key = @"\t";
        else if ([key isEqualToString:@"home"]) key = UIKeyInputHome;
        else if ([key isEqualToString:@"end"]) key = UIKeyInputEnd;
        else if ([key isEqualToString:@"return"]) key = @"\r";''')
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(kit / f"src/{name}.blood", marker, marker + "\n    pub panels: Vec<PalettePanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(kit / "src/ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    canvas = kit / "src/ui_runtime_canvas.blood"
    marker = "    if quiet { ctx_push_decorative(mut ctx) }"
    replace(canvas, marker, "    let first_image = ctx.card_layers[clamp_l(layer)].len()\n" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker,
            marker + "\n    for part in c.panels.view_of() { ui_draw_glass_panel(mut rt, mut ctx, win, layer, first_image, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.panels.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasRegion {",
            "pub struct UiCanvasRegion {\n    pub panel_backdrop: bool = false")
    marker = "    if !area.drags { hr.cursor = CURSOR_POINTER }"
    replace(canvas, marker, marker + "\n    if area.panel_backdrop { hr.role = AX_ROLE_GROUP; hr.cursor = CURSOR_ARROW }")

    # A titleless photograph continues under UIKit's translucent navigation buttons.
    replace(kit / "src/ui_header.blood",
            "if page.header is .Some(_) { HNAV_LARGE_NEVER } else { HNAV_LARGE_ALWAYS }",
            'if page.header is .Some(_) || page.title == "" { HNAV_LARGE_NEVER } else { HNAV_LARGE_ALWAYS }')
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")

    # Under glass the pending photo is a neutral backing, including its safe-area bleed.
    # A centred placeholder glyph would be visible through the menu's labels.
    replace(canvas, "pic: (u32, f32, f32)) needs", "pic: (u32, f32, f32), placeholder: bool = true) needs")
    replace(canvas, "if side >= 20.0 { ctx_add_symbol", "if placeholder && side >= 20.0 { ctx_add_symbol")
    replace(canvas, "r, c, pictures[before])", "r, c, pictures[before], false)")
    replace(canvas, "sys, UI_CV_PASS_ALL, pictures.view_of())",
            "sys, UI_CV_PASS_ALL, pictures.view_of(), c.panels.len() == 0u64)", expected=2)
    shared = kit / "src/ui_runtime_shared.blood"
    replace(shared, "pictures: [(u32, f32, f32)] = []) needs",
            "pictures: [(u32, f32, f32)] = [], placeholder: bool = true) needs")
    replace(shared, "if shown < pictures.len() { pictures[shown] } else { (0u32, 0.0, 0.0) })",
            "if shown < pictures.len() { pictures[shown] } else { (0u32, 0.0, 0.0) }, placeholder)")

    for name, host in (("events", "app"), ("ios_run", "host")):
        marker = "    inp.clock.now_s = host_wall_clock_seconds()"
        replace(kit / f"src/ui_runtime_{name}.blood", marker,
                marker + f"\n    inp.reduce_motion = ctx_reduce_motion({host}.ctx)\n"
                "    inp.unfolded = rt.unfolded\n    inp.menu_origin = Point.new(rt.menu_area.x, rt.menu_area.y)")

    # Metal samples the native scene using the same edge profile as WebGPU.
    shader = kit / "shaders/liquid_glass.metal"
    lens = optics(metal=True)
    replace(shader, "fragment float4 uiSurfaceFragment(", lens + "\nfragment float4 uiSurfaceFragment(")
    replace(shader, "        // Frosted: a blur",
            "        if (in.params4.x == 1.0) return toastPixel(in, sceneTex, glassMipTex);\n\n        // Frosted: a blur")
    editor_hooks(kit, replace)
    run("./bin/bk", "shaders", cwd=NATIVE)
    print(NATIVE, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["stage", "web", "test", "apple", "mac", "ios"])
    target = parser.parse_args().target
    OUT.mkdir(parents=True, exist_ok=True)
    if target in ("stage", "test", "web"):
        stage()
        if target == "test":
            run("blood", "check", "--all-errors")
            run("blood", "lint", "core")
            run("blood", "lint", "example")
            run("blood", "lint", "wasm")
            run("blood", "test", "core")
            run("blood", "test", "example")
        if target != "stage":
            web()
        if target == "test":
            run("node", "tests/wasm.cjs", cwd=HERE)
            examples()
            compat()
    else:
        apple()
        if target == "mac":
            run("./bin/bk", "build", "mac", cwd=NATIVE)
        if target == "ios":
            run("./bin/bk", "build", "ios", *resources(), cwd=NATIVE)


if __name__ == "__main__":
    main()
