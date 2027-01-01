#!/usr/bin/env python3
"""Stage Prism Clear without changing Prism, the library or generated app templates."""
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
PRISM = HERE.parent / "segments"
FOLIO = HERE.parent / "context-menu"
RELAY = HERE.parent / "toast"
COVE = HERE.parent / "tab-bar"
ART = HERE.parent / "composer/Headlands.jpg"
OUT = ROOT / "build/segmented-control"
SOURCE = OUT / "source"
NATIVE = OUT / "native"
SHARED = runpy.run_path(str(RELAY / "build.py"))
replace = SHARED["replace"]


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def workspace(folder):
    marker = folder / ".prism-clear"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()


def packages(folder):
    sources = {"prism": PRISM / "core", "contextmenu": FOLIO / "core", "core": HERE / "core"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
    elif folder != NATIVE:
        sources["glass"] = PRISM / "compat"
    for name, source in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(source, dest, ignore=shutil.ignore_patterns(".blood", "build"))


def stage():
    workspace(SOURCE)
    packages(SOURCE)
    shutil.copy2(HERE / "workspace.blood.in", SOURCE / "workspace.blood")


def swap(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Update the Prism adapter for {old!r}")
    return text.replace(old, new)


def label_band(text, software=False):
    # Keep detail in shadow and highlight regions instead of clamping them
    # to a single grey. Use Cove's broader band for the two-line layout.
    code = runpy.run_path(str(COVE / "build.py"))["label_band"](text, software)
    if software:
        code = swap(code, "(.515-l)/Math.max(.001,1-l)", "1-.54/Math.sqrt(.2916+(1-l)*(1-l))")
        return swap(code, ".414/Math.max(.001,rms)", ".445/Math.sqrt(.198025+rms*rms)")
    code = swap(code, "(0.515-y)/max(0.001,1.0-y)", "1.0-0.54/sqrt(0.2916+(1.0-y)*(1.0-y))")
    return swap(code, "0.414/max(0.001,rms)", "0.445/sqrt(0.198025+rms*rms)")


def renderer():
    # A segment has no trailing bead. Carry the photograph's grade in
    # the unused x slot so scrubbing never uploads a new photograph.
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "    async upload(image) {", "    ink: await inkPipeline(device,format),\n    async upload(image) {")
    gpu = swap(gpu, "p.bx-p.x, p.by-p.y", "p.grade, 0")
    cpu = label_band((RELAY / "web/canvas.js").read_text(), software=True)
    cpu = swap(cpu, "p.br,p.opacity,scale", "p.br,p.grade,p.opacity,scale")
    for channel in "rgb":
        cpu = swap(cpu, f"const c{channel}=sample(", f"let c{channel}=sample(")
    cpu = swap(cpu, "            const lum=", """            if(p.grade) {
              const gray=cr*.2126+cg*.7152+cb*.0722;
              const offset=gray*(1-1.86);
              if(p.grade===2) cr=cg=cb=unit((gray-.5)*1.13+.5);
              else {
                cr=unit((cr*1.86+offset-.5)*1.12+.5);
                cg=unit((cg*1.86+offset-.5)*1.12+.5);
                cb=unit((cb*1.86+offset-.5)*1.12+.5);
              }
            }
            const lum=""")
    return gpu + cpu


def optics():
    code = (RELAY / "web/glass.wgsl").read_text()
    code = swap(code, "  return rgb;", """  let gray = vec3f(dot(rgb,vec3f(0.2126,0.7152,0.0722)));
  if (u.bead.x>1.5) { return saturate((gray-0.5)*1.13+0.5); }
  if (u.bead.x>0.5) { return saturate((mix(gray,rgb,1.86)-0.5)*1.12+0.5); }
  return rgb;""")
    return label_band((RELAY / "glass/optics.wgsl").read_text()) + code


def bundle():
    src = HERE / "web"
    css = (src / "control.css").read_text()
    rays = ink()
    wasm = b64encode((OUT / "prism.wasm").read_bytes()).decode("ascii")
    code = f'const bytes = Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += f"const shader = `{optics()}`;\nconst inkShader = `{rays}`;\n" + renderer()
    for part in ("bridge", "ink", "mask", "surface", "control"):
        code += (src / f"{part}.js").read_text()
    code += "\nconst createPrism=prismEngine(bytes);\n"
    (OUT / "PrismClear.mjs").write_text(code + "export { createPrism, mountPrism };\n")
    (OUT / "PrismClear.css").write_text(css)
    styles = [ART.parent / "web/picker.css", PRISM / "web/style.css", HERE.parent / "popover/web/style.css", src / "demo.css"]
    shell = "\n".join(path.read_text() for path in styles)
    page = swap((src / "index.html").read_text(), "/*STYLE*/", "@layer shell {\n" + shell + "\n}\n" + css)
    demo = (PRISM / "web/icons.js").read_text() + (src / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    page = swap(page, "ARTWORK", b64encode(ART.read_bytes()).decode("ascii"))
    for name, flag in (("Segments.html", "false"), ("Inline.html", "true")):
        (OUT / name).write_text(swap(page, "EMBED_FLAG", flag))
        print(OUT / name)


def web():
    run("blood", "build", "clear_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "prism.wasm")
    bundle()


def ink(metal=False):
    """The ink rays are authored once in the WGSL/MSL subset."""
    code = (HERE / "glass/ink.wgsl").read_text()
    if not metal:
        return code + (HERE / "web/ink.wgsl").read_text()

    def signature(match):
        name, arguments, result = match.groups()
        pairs = (arg.strip().split(":") for arg in arguments.split(","))
        params = ", ".join(kind + " " + var for var, kind in pairs)
        return f"static {result} {name}({params})"

    code = re.sub(r"fn (\w+)\(([^)]+)\) -> (\w+)", signature, code)
    for n in (2, 3, 4):
        code = code.replace(f"vec{n}f", f"float{n}")
    return code.replace("f32", "float").replace("let ", "auto ").replace("var ", "auto ")


def excerpt(code, start, end):
    a = code.index(start)
    return code[a:code.index(end, a)]


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    workspace(NATIVE)
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Prism Clear", "dev.bloodkit.prismclear", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "prism_clear"
    src = HERE / "apple"
    packages(NATIVE)
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    # Reuse Prism's image command, Iris's device measurements and Cove's
    # optical pass. Each is staged once, alongside the new capsule renderer.
    environment = (HERE.parent / "color-picker/apple/input.blood").read_text()
    env = excerpt(environment, "@derive(Copy)\npub struct IrisEnvironment", "/// Divide")
    photo = excerpt((PRISM / "apple/surface.blood").read_text(), "/// A normal image", "priv fn ui_segment_event")
    common = excerpt((COVE / "apple/surface.blood").read_text(), "/// Use this canvas", "priv fn ui_tab_rect")
    shell = env.replace("Iris", "Prism").replace("iris", "prism") + photo
    (kit / "src/prism_input.blood").write_text("namespace bloodkit\n\n" + shell + (src / "input.blood").read_text())
    glass = common.replace("ui_tab_", "ui_prism_").replace("tabbar.Glass", "contextmenu.Glass")
    (kit / "src/prism_surface.blood").write_text("namespace bloodkit\n\n" + glass + (src / "surface.blood").read_text())
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "prism", "contextmenu", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [",
            'deps: [Dep { name: "contextmenu" }, Dep { name: "segments" }, Dep { name: "clearsegs" },')
    replace(kit / "package.blood", 'name: "bloodkit"',
            'name: "bloodkit"\n    deps: [Dep { name: "contextmenu" }, Dep { name: "segments" }, Dep { name: "clearsegs" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(ART, NATIVE)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker,
            marker + '\ncp ' + shlex.quote(str(NATIVE / ART.name)) + ' "$RES_DIR/"')
    SHARED["photo_meter"](kit, RELAY / "apple")
    keyboard(kit)
    # Expose the measured canvas and input stream only to this generated app.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub unfolded: bool = false
    pub prism_origin: Point = Point.new(0.0, 0.0)""")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", """pub struct UiWindowRuntime {
    prism_area: Rect = Rect.zero()
    unfolded: bool = false""")
    replace(kit / "src/ui_runtime_events.blood", "    let next = UiFrameInputs.empty()",
            "    let next = UiFrameInputs.empty()\n    next.unfolded = inp.unfolded\n    next.prism_origin = inp.prism_origin")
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
        replace(kit / f"src/{name}.blood", marker, marker + "\n    pub prisms: Vec<PrismRail> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(kit / "src/ui_canvas.blood", marker, marker + "\n    c.prisms = std.mem.take(mut cv.prisms)")
    canvas = kit / "src/ui_runtime_canvas.blood"
    marker = "    if quiet { ctx_push_decorative(mut ctx) }"
    replace(canvas, marker, "    let first_image = ctx.card_layers[clamp_l(layer)].len()\n" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker,
            marker + "\n    for part in c.prisms.view_of() { ui_draw_prism(mut rt, mut ctx, win, layer, first_image, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.prisms.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub segment: bool = false
    pub chosen: bool = false
    pub locked: bool = false""")
    marker = "    hr.no_scroll_cancel = area.drags"
    replace(canvas, marker, marker + """
    if area.segment {
        hr.role = AX_ROLE_RADIO
        hr.selected = area.chosen
        hr.disabled = area.locked
        if !area.locked { hr.cursor = CURSOR_POINTER }
    }""")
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
            "sys, UI_CV_PASS_ALL, pictures.view_of(), c.prisms.len() == 0u64)", expected=2)
    shared = kit / "src/ui_runtime_shared.blood"
    replace(shared, "pictures: [(u32, f32, f32)] = []) needs",
            "pictures: [(u32, f32, f32)] = [], placeholder: bool = true) needs")
    replace(shared, "if shown < pictures.len() { pictures[shown] } else { (0u32, 0.0, 0.0) })",
            "if shown < pictures.len() { pictures[shown] } else { (0u32, 0.0, 0.0) }, placeholder)")

    for name, host in (("events", "app"), ("ios_run", "host")):
        marker = "    inp.clock.now_s = host_wall_clock_seconds()"
        replace(kit / f"src/ui_runtime_{name}.blood", marker,
                marker + f"\n    inp.reduce_motion = ctx_reduce_motion({host}.ctx)\n"
                "    inp.unfolded = rt.unfolded\n    inp.prism_origin = Point.new(rt.prism_area.x, rt.prism_area.y)")

    # A local image command can preview a colour treatment without reloading a texture.
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasDraw {",
            "pub struct UiCanvasDraw {\n    pub treatment: u32 = 0u32")
    replace(canvas, "        if c.kind == UI_CV_IMAGE { ctx_add_image_fill(mut ctx, layer, r, pic.0, pic.1, pic.2, radius, 1.0) }",
            """        if c.kind == UI_CV_IMAGE {
            let l = clamp_l(layer)
            let n = ctx.card_layers[l].len()
            ctx_add_image_fill(mut ctx, layer, r, pic.0, pic.1, pic.2, radius, 1.0)
            if c.treatment > 0u32 && ctx.card_layers[l].len() > n { ctx.card_layers[l][n].params4.z = -c.treatment.to_f32() }
        }""")
    shader = kit / "shaders/liquid_glass.metal"
    replace(shader, "float dimAmount = in.params4.z;", "float dimAmount = max(in.params4.z, 0.0);")
    read = "        float4 texS = rgbaTex.sample(s, uv, uvStep);"
    replace(shader, read, read + "\n" + (PRISM / "apple/photo.metal").read_text())
    metal(shader, src)
    run("./bin/bk", "shaders", cwd=NATIVE)
    print(NATIVE, flush=True)


def keyboard(kit):
    # Only the demo's canvas gets these shortcuts. Hosted text fields, marked
    # text and system shortcuts stay on their normal responder paths.
    keys = [(123, "LeftArrow", "left"), (124, "RightArrow", "right"),
            (125, "DownArrow", "down"), (126, "UpArrow", "up"),
            (115, "Home", "home"), (119, "End", "end"),
            (18, "1", "1"), (19, "2", "2"), (20, "3", "3")]
    events = kit / "src/ui_runtime_events.blood"
    marker = '    else if kc == 53u32 { "escape" }'
    mapping = [f'    else if kc == {code}u32 {{ "{key}" }}' for code, _, key in keys]
    replace(events, marker, "\n".join([marker] + mapping))
    menu = kit / "mac/appkit/services_and_menus.inc"
    marker = '    if ([lo isEqualToString:@"left"])'
    replace(menu, marker, """    if ([lo isEqualToString:@"home"]) { unichar c = NSHomeFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"end"]) { unichar c = NSEndFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
""" + marker)
    ios = kit / "ios/private/20_control_sync_and_events.inc"
    marker = "        return NO; // Tab / arrows / Escape / Delete go to UIFocusSystem & UIResponder"
    cases = [f"                case UIKeyboardHIDUsageKeyboard{hid}: code = {code}; break;"
             for code, hid, _ in keys + [(53, "Escape", "escape")]]
    replace(ios, marker, """        if (!(mods & (UIKeyModifierShift | UIKeyModifierAlternate | UIKeyModifierControl)) &&
            !self.bkRootViewController.presentedViewController) {
            uint32_t code = 0;
            switch (keyCode) {
""" + "\n".join(cases) + """
                default: break;
            }
            if (code) {
                BkEvent ev = {0};
                ev.kind = BK_EV_KEY_DOWN;
                ev.a = code;
                bk_slot_push_event(slot, ev);
                [self requestDisplayLinkWake:YES];
                return YES;
            }
        }
""" + marker)


def metal(shader, src):
    lens = label_band(SHARED["metal_optics"]()) + (RELAY / "apple/lens.metal").read_text()
    helpers = ink(metal=True) + (src / "ink.metal").read_text()
    marker = "fragment float4 uiSurfaceFragment("
    replace(shader, marker, lens + helpers + "\n" + marker)
    replace(shader, "    float mode = in.params0.z;", """    float mode = in.params0.z;
    if (mode == 11.0) return prismBadge(in);
    if (mode == 1.0 && in.params4.x == 1.0) return toastPixel(in, sceneTex, glassMipTex);""")
    replace(shader, "struct GlyphVertexOut {", """struct GlyphVertexOut {
    float4 prismRect [[flat]];
    float4 prismUV [[flat]];
    float4 prismLens [[flat]];""")
    replace(shader, "    if (hasTransform(g.xform)) {", """    if (g.xform.z < -2.0) {
        // The largest possible displacement is bounded by (0.16 + 0.17) r.
        float bleed = 1.0 + 0.34 * floor(g.xform.w) / 16.0;
        pos += (2.0 * c - 1.0) * bleed;
    } else if (hasTransform(g.xform)) {""")
    replace(shader, "    GlyphVertexOut out;", """    GlyphVertexOut out;
    out.prismRect = g.rect;
    out.prismUV = g.uvRect;
    out.prismLens = g.xform;""")
    marker = "    float2 atlasSz = float2("
    replace(shader, marker, (src / "glyph.metal").read_text() + marker)


def compat():
    """Exercise Prism's stock ui.View entry point with the copied Clear style."""
    folder = OUT / "compat"
    workspace(folder)
    packages(folder)
    (folder / "workspace.blood").write_text(
        (HERE / "workspace.blood.in").read_text().replace('"wasm"', '"glass"'))
    replace(folder / "glass/package.blood", "deps: [", 'deps: [Dep { name: "clearsegs" },')
    style = (OUT / "copied-style.txt").read_text()
    sample = (HERE / "tests/style.blood.in").read_text()
    (folder / "glass/src/copied.blood").write_text(swap(sample, "COPIED_STYLE", style))
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", "glass", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def test():
    run("blood", "check", "--all-errors")
    run("blood", "lint", "core")
    run("blood", "lint", "wasm")
    run("blood", "test", "prism")
    run("blood", "test", "core")
    web()
    run("node", HERE / "tests/wasm.cjs", OUT / "copied-style.txt")
    snippet = (HERE / "README.md").read_text().split("```blood\n", 1)[1].split("\n```", 1)[0]
    (SOURCE / "core/src/guide.blood").write_text(
        'namespace clearsegs\ntest "guide example" {\n' + textwrap.indent(snippet, "    ") + '\n}\n')
    run("blood", "test", "core")
    compat()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "stage", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("stage", "web", "test"):
        stage()
        if target == "test":
            test()
        elif target == "web":
            web()
    else:
        apple()
        if target == "mac":
            run("./bin/bk", "run", "mac", cwd=NATIVE)
        if target == "ios":
            run("./bin/bk", "run", "ios", "--resource", NATIVE / ART.name, cwd=NATIVE)


if __name__ == "__main__":
    main()
