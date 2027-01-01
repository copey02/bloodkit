#!/usr/bin/env python3
"""Build Folio in isolation. Apple hooks only modify a generated demo app."""
import argparse
from base64 import b64encode
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/context-menu"
NATIVE = OUT / "native"
ART = HERE.parent / "composer/Headlands.jpg"
RELAY = HERE.parent / "toast"
PANEL = HERE.parent / "popover"
GLASS = runpy.run_path(str(PANEL / "build.py"))
SHARED = GLASS["SHARED"]


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def web():
    wasm = OUT / "context.wasm"
    run("blood", "build", "context_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    shared = HERE.parent / "segments/web"
    page = (src / "index.html").read_text()
    styles = [ART.parent / "web/picker.css", shared / "style.css", PANEL / "web/style.css", src / "menu.css"]
    scripts = [shared / "icons.js", src / "icons.js", src / "bridge.js",
               src / "surface.js", src / "menu.js", src / "demo.js"]
    page = page.replace("/*STYLE*/", "\n".join(path.read_text() for path in styles))
    page = page.replace("/*SHADER*/", GLASS["optics"]())
    page = page.replace("/*SCRIPT*/", GLASS["renderer"]() + "\n".join(path.read_text() for path in scripts))
    for name, path in [("WASMBASE64", wasm), ("ARTWORK", ART)]:
        page = page.replace(name, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("ContextMenu.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(page.replace("EMBED_FLAG", flag))
        print(OUT / name)


def compat():
    """Compile a pasted Blood style in a stock ui.View host."""
    folder = OUT / "compat"
    folder.mkdir(parents=True, exist_ok=True)
    for src, dest in (("core", "core"), ("compat", "glass")):
        shutil.copytree(HERE / src, folder / dest, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(".blood", "build"))
    (folder / "workspace.blood").write_text(
        'Workspace {\n    toolchain: "0.0.25"\n    members: ["core", "glass"]\n}\n')
    literal = (OUT / "copied-style.txt").read_text()
    (folder / "glass/src/copied.blood").write_text(
        'namespace glass\ntest "paste Blood style from the interactive preview" {\n'
        + '    let style = ' + literal + '\n'
        + '    assert(style.material is .Regular && style.tint == 0.2)\n'
        + '    assert(!style.icons && style.row == 42.0 && style.radius == 21.0)\n'
        + '    assert(style.liquid == 0.425 && style.blur == 7.5 && style.width == 353.0)\n}\n')
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    replace = SHARED["replace"]
    marker = NATIVE / ".context-menu-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Folio", "dev.bloodkit.folio", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "folio"
    src = HERE / "apple"
    shutil.copytree(HERE / "core", NATIVE / "core", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".blood", "build"))
    shutil.copytree(HERE / "example", NATIVE / "example", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".blood", "build"))
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    for name in ("surface", "input"):
        shutil.copy2(src / (name + ".blood"), kit / f"src/context_{name}.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "contextmenu" }, Dep { name: "photomenu" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "contextmenu" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(ART, NATIVE)
    replace(NATIVE / "scripts/bundle-app.sh", 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"',
            'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"\ncp ' + shlex.quote(str(NATIVE / 'Headlands.jpg')) + ' "$RES_DIR/"')

    SHARED["photo_meter"](kit, RELAY / "apple")
    # Capture raw context clicks and holds on this demo's canvas only.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub menu_events: Vec<MenuInput> = Vec.new()
    pub unfolded: bool = false
    pub menu_origin: Point = Point.new(0.0, 0.0)""")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", """pub struct UiWindowRuntime {
    menu_area: Rect = Rect.zero()
    menu_capture: bool = false
    unfolded: bool = false""")
    replace(kit / "src/ui_runtime_events.blood", "    let next = UiFrameInputs.empty()",
            "    let next = UiFrameInputs.empty()\n    next.unfolded = inp.unfolded\n    next.menu_origin = inp.menu_origin")
    for name, host in (("events", "app"), ("ios_run", "host")):
        marker = "        ui_dev_event(mut rt, ev.kind, ev.a)"
        replace(kit / f"src/ui_runtime_{name}.blood", marker,
                marker + f"\n        if ui_menu_event(mut rt, mut inp, {host}.ctx, ev) {{ continue }}")
    mac = kit / "mac/appkit/canvas/input_and_drag.inc"
    marker = "- (void)rightMouseUp:(NSEvent *)event"
    replace(mac, marker, "- (void)rightMouseDragged:(NSEvent *)event { [self pushMouseEvent:BK_EV_MOUSE_DRAGGED event:event]; }\n" + marker)
    ios = kit / "ios/private/11_metal_canvas_and_surfaces.inc"
    marker = "    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches"
    replace(ios, marker, (src / "hinge.inc").read_text() + "\n" + marker)
    keys = kit / "ios/private/16_context_menus_and_keyboard.inc"
    marker = '        if ([@[@"escape", @"esc"] containsObject:key.lowercaseString]) key = UIKeyInputEscape;'
    replace(keys, marker, marker + r'''
        else if ([key isEqualToString:@"up"]) key = UIKeyInputUpArrow;
        else if ([key isEqualToString:@"down"]) key = UIKeyInputDownArrow;
        else if ([key isEqualToString:@"left"]) key = UIKeyInputLeftArrow;
        else if ([key isEqualToString:@"right"]) key = UIKeyInputRightArrow;
        else if ([key isEqualToString:@"home"]) key = UIKeyInputHome;
        else if ([key isEqualToString:@"end"]) key = UIKeyInputEnd;
        else if ([key isEqualToString:@"return"]) key = @"\r";
        else if ([key isEqualToString:@"space"]) key = @" ";''')
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(kit / f"src/{name}.blood", marker, marker + "\n    pub panels: Vec<GlassPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(kit / "src/ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    canvas = kit / "src/ui_runtime_canvas.blood"
    marker = "    if quiet { ctx_push_decorative(mut ctx) }"
    replace(canvas, marker, "    let first_image = ctx.card_layers[clamp_l(layer)].len()\n" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker,
            "    for part in c.panels.view_of() { ui_draw_glass_panel(mut rt, mut ctx, win, layer, first_image, cr, part) }\n" + marker)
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
    lens = GLASS["optics"](metal=True)
    replace(shader, "fragment float4 uiSurfaceFragment(", lens + "\nfragment float4 uiSurfaceFragment(")
    replace(shader, "        // Frosted: a blur",
            "        if (in.params4.x == 1.0) return toastPixel(in, sceneTex, glassMipTex);\n\n        // Frosted: a blur")
    run("./bin/bk", "shaders", cwd=NATIVE)
    print(NATIVE, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["web", "test", "apple", "mac", "ios"])
    target = parser.parse_args().target
    OUT.mkdir(parents=True, exist_ok=True)
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
        run("blood", "test", "example")
    if target in ("web", "test"):
        web()
        if target == "test":
            run("node", "tests/wasm.cjs")
            compat()
    else:
        apple()
        if target == "mac":
            run("./bin/bk", "build", "mac", cwd=NATIVE)
        if target == "ios":
            run("./bin/bk", "build", "ios", "--resource", NATIVE / "Headlands.jpg", cwd=NATIVE)


if __name__ == "__main__":
    main()
