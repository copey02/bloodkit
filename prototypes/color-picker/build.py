#!/usr/bin/env python3
"""Build Iris in isolated Blood workspaces. The library and app templates stay untouched."""
import argparse
from base64 import b64encode
from pathlib import Path
import re
import runpy
import shlex
import shutil
import subprocess
import tempfile
import textwrap

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/color-picker"
SOURCE = OUT / "source"
NATIVE = OUT / "native"
PANEL = HERE.parent / "popover"
GLASS = runpy.run_path(str(PANEL / "build.py"))
FOLIO = HERE.parent / "context-menu"
ART = HERE.parent / "composer/Headlands.jpg"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def workspace(folder):
    marker = folder / ".iris-prototype"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()


def packages(folder):
    sources = {"contextmenu": FOLIO / "core", "core": HERE / "core"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
    elif folder != NATIVE:
        sources["glass"] = HERE / "compat"
    for name, src in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(src, dest, ignore=shutil.ignore_patterns(".blood", "build"))


def stage():
    workspace(SOURCE)
    packages(SOURCE)
    shutil.copy2(HERE / "workspace.blood.in", SOURCE / "workspace.blood")


def spectrum(metal=False):
    """The spectrum and loupe are authored once in the WGSL/MSL subset."""
    code = (HERE / "glass/spectrum.wgsl").read_text()
    if not metal:
        return code + (HERE / "web/spectrum.wgsl").read_text()

    def signature(match):
        name, arguments, result = match.groups()
        pairs = (arg.strip().split(":") for arg in arguments.split(","))
        params = ", ".join(kind + " " + var for var, kind in pairs)
        return f"static {result} {name}({params})"

    code = re.sub(r"fn (\w+)\(([^)]+)\) -> (\w+)", signature, code)
    for n in (2, 3, 4):
        code = code.replace(f"vec{n}f", f"float{n}")
    return code.replace("f32", "float").replace("let ", "auto ").replace("var ", "auto ")


def optics(metal=False):
    # Use Beacon's shoulder so the photo remains legible under a tall panel.
    return GLASS["swap"](GLASS["optics"](metal), "0.414/max(0.001,rms)",
                         "0.445/sqrt(0.198025+rms*rms)")


def renderer():
    code = GLASS["swap"](GLASS["renderer"](), ".414/Math.max(.001,rms)",
                         ".445/Math.sqrt(.198025+rms*rms)")
    return GLASS["swap"](code, "    async upload(image) {",
                         "    spectrum: await irisPipeline(device,format),\n    async upload(image) {")


def bundle():
    src = HERE / "web"
    shared = HERE.parent / "segments/web"
    page = (src / "index.html").read_text()
    styles = [ART.parent / "web/picker.css", shared / "style.css", PANEL / "web/style.css", src / "demo.css"]
    scripts = [shared / "icons.js", FOLIO / "web/icons.js", src / "bridge.js", src / "spectrum.js",
               src / "surface.js", src / "picker.js"]
    css = (src / "picker.css").read_text()
    code = renderer() + "\n".join(path.read_text() for path in scripts)
    wasm = b64encode((OUT / "iris.wasm").read_bytes()).decode("ascii")
    shaders = f"const spectrumShader = `{spectrum()}`;\nconst shader = `{optics()}`;\n"
    module = f'const bytes = Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n' + shaders + code
    (OUT / "Iris.mjs").write_text(module + "\nexport const createIris = irisEngine(bytes);\n"
                                 "export {mountIris, webGPU as createGlassRenderer};\n")
    (OUT / "Iris.css").write_text(css)
    shell = "\n".join(path.read_text() for path in styles)
    page = page.replace("/*STYLE*/", "@layer shell {\n" + shell + "\n}\n" + css)
    page = page.replace("/*SCRIPT*/", module + "\n" + (src / "demo.js").read_text())
    page = page.replace("ARTWORK", b64encode(ART.read_bytes()).decode("ascii"))
    for name, flag in [("ColorPicker.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(page.replace("EMBED_FLAG", flag))
        print(OUT / name)


def web():
    run("blood", "build", "iris_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "iris.wasm")
    bundle()


def examples():
    """Check the guide and the exact literal copied out of Wasm."""
    literal = (OUT / "copied-style.txt").read_text()
    snippet = (HERE / "README.md").read_text().split("```blood\n", 1)[1].split("\n```", 1)[0]
    (SOURCE / "core/src/pasted.blood").write_text(
        'namespace colorpicker\ntest "guide example" {\n'
        + textwrap.indent(snippet, "    ") + '\n}\n'
        'test "compile a style copied out of the browser" {\n'
        '    let style = ' + literal + '\n'
        '    assert(style.material is .Regular && style.width == 427.0 && style.loupe == 58.0)\n'
        '    assert(style.track == 18.0 && style.blur == 7.5 && style.magnification == 2.55)\n}\n')
    run("blood", "test", "core")


def compat():
    folder = OUT / "compat"
    workspace(folder)
    packages(folder)
    (folder / "workspace.blood").write_text(
        (HERE / "workspace.blood.in").read_text().replace('"wasm"', '"glass"'))
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", "glass", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    replace = GLASS["SHARED"]["replace"]
    workspace(NATIVE)
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Iris", "dev.bloodkit.iris", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "iris"
    src = HERE / "apple"
    packages(NATIVE)
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "input.blood", kit / "src/iris_input.blood")
    common, marker, _ = (FOLIO / "apple/surface.blood").read_text().partition("priv fn menu_rows(")
    if not marker:
        raise RuntimeError("Update the shared Apple glass adapter")
    (kit / "src/iris_surface.blood").write_text(common + (src / "surface.blood").read_text())
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "contextmenu", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [",
            'deps: [Dep { name: "contextmenu" }, Dep { name: "colorpicker" },')
    replace(kit / "package.blood", 'name: "bloodkit"',
            'name: "bloodkit"\n    deps: [Dep { name: "contextmenu" }, Dep { name: "colorpicker" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(ART, NATIVE)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker,
            marker + '\ncp ' + shlex.quote(str(NATIVE / ART.name)) + ' "$RES_DIR/"')
    GLASS["SHARED"]["photo_meter"](kit, HERE.parent / "toast/apple")
    # Expose the measured canvas and input stream only to this generated app.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub unfolded: bool = false
    pub iris_origin: Point = Point.new(0.0, 0.0)""")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", """pub struct UiWindowRuntime {
    iris_area: Rect = Rect.zero()
    unfolded: bool = false""")
    replace(kit / "src/ui_runtime_events.blood", "    let next = UiFrameInputs.empty()",
            "    let next = UiFrameInputs.empty()\n    next.unfolded = inp.unfolded\n    next.iris_origin = inp.iris_origin")
    for name in ("events", "ios_run"):
        marker = "        ui_dev_event(mut rt, ev.kind, ev.a)"
        replace(kit / f"src/ui_runtime_{name}.blood", marker, marker + """
        if ev.kind == 0x464F4C44u32 {
            rt.unfolded = ev.a != 0u32
            inp.unfolded = rt.unfolded
            continue
        }""")
    ios = kit / "ios/private/11_metal_canvas_and_surfaces.inc"
    marker = "    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches"
    replace(ios, marker, (FOLIO / "apple/hinge.inc").read_text() + "\n" + marker)
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(kit / f"src/{name}.blood", marker, marker + "\n    pub panels: Vec<IrisPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(kit / "src/ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    canvas = kit / "src/ui_runtime_canvas.blood"
    marker = "    if quiet { ctx_push_decorative(mut ctx) }"
    replace(canvas, marker, "    let first_image = ctx.card_layers[clamp_l(layer)].len()\n" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker,
            marker + "\n    for part in c.panels.view_of() { ui_draw_iris(mut rt, mut ctx, win, layer, first_image, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.panels.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")
    # Keyboard and accessibility increments target one axis. A synthetic
    # two-dimensional drag would also change the other coordinate.
    replace(kit / "src/ui_canvas.blood", "pub struct UiCanvasDragEv {",
            "pub struct UiCanvasDragEv {\n    pub nudge: i32 = 0i32")
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasRegion {",
            "pub struct UiCanvasRegion {\n    pub iris_axis: bool = false")
    replace(canvas, "priv struct UiCanvasSpot {", "priv struct UiCanvasSpot {\n    iris_axis: bool = false")
    replace(canvas, "mirrored: ctx_is_rtl(ctx), at: area.at",
            "mirrored: ctx_is_rtl(ctx), at: area.at, iris_axis: area.iris_axis")
    replace(canvas, "    let to = fmin_f32(fmax_f32(spot.at", """    if spot.iris_axis {
        at.drags.push(UiCanvasDragEv { id: spot.id.clone(), phase: .Ended, x: spot.at, y: 0.5,
            nudge: if forward { 1i32 } else { -1i32 } })
        presses.push(move at)
        return
    }
    let to = fmin_f32(fmax_f32(spot.at""")
    replace(canvas, "if !area.drags { hr.cursor", "if !area.drags || area.iris_axis { hr.cursor")
    replace(canvas, "    if rt.canvas_hold is .None { return false }", """    if ev.kind == EV_FOCUS_CHANGED && ev.a == 0u32 ||
        (ev.kind == EV_TOUCH_BEGAN && ev.c == 0u32) {
        ui_canvas_drag_end(mut rt, mut presses, at)
        return false
    }
    if rt.canvas_hold is .None { return false }""")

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
                "    inp.unfolded = rt.unfolded\n    inp.iris_origin = Point.new(rt.iris_area.x, rt.iris_area.y)")

    # Metal samples the native scene using the same edge profile as WebGPU.
    shader = kit / "shaders/liquid_glass.metal"
    lens = optics(metal=True) + spectrum(metal=True) + (src / "spectrum.metal").read_text()
    replace(shader, "fragment float4 uiSurfaceFragment(", lens + "\nfragment float4 uiSurfaceFragment(")
    # Analytic ramps and chips don't sample the backdrop. Keep HSV uniforms
    # out of the glass tint path, including its estimated contrast calculation.
    replace(shader, "    float mode = in.params0.z;", """    float mode = in.params0.z;
    if (mode == 11.0) return irisSurface(in);
    if (mode == 12.0) return irisChip(in);
    if (mode == 1.0 && in.params4.x == 1.0) return toastPixel(in, sceneTex, glassMipTex);""")
    run("./bin/bk", "shaders", cwd=NATIVE)
    print(NATIVE, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["stage", "test", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("stage", "web", "test"):
        stage()
        if target == "test":
            run("blood", "check", "--all-errors")
            run("blood", "lint", "core")
            run("blood", "lint", "wasm")
            run("blood", "test", "core")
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
            run("./bin/bk", "build", "ios", "--resource", NATIVE / ART.name, cwd=NATIVE)


if __name__ == "__main__":
    main()
