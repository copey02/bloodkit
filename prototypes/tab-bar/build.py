#!/usr/bin/env python3
"""Build Cove in an isolated workspace. No changes to installed BloodKit."""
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
OUT = ROOT / "build/tab-bar"
NATIVE = OUT / "native"
COMPOSER = HERE.parent / "composer"
GLASS = HERE.parent / "toast"


def relay_sources():
    """Use the shared renderer, including when testing the two PRs side by side."""
    if (GLASS / "build.py").is_file():
        return GLASS
    revision = "72eabc7e4c0165120e4bd45d4b083a088dde0143"
    folder = OUT / "relay" / revision
    for name in ("build.py", "apple/meter.inc", "apple/lens.metal", "glass/optics.wgsl",
                 "web/canvas.js", "web/glass.js", "web/glass.wgsl"):
        data = subprocess.check_output(["git", "show", f"{revision}:prototypes/toast/{name}"], cwd=ROOT)
        target = folder / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    return folder


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def label_band(source, software=False):
    """Protect both the symbol and caption. Relay centers just one line.

    Keep the optical rim intact. The luminance correction only engages on
    pixels that would disappear into the foreground color.
    """
    profile = (
        (("ease((d-4)/8)", "ease((d-1.25)/3.25)"),
         ("(Math.abs(y)/Math.max(hh,.1)-.44)/.4", "(Math.abs(y)/Math.max(hh,.1)-.78)/.17"))
        if software else
        (("smoothstep(4.0,12.0,d)", "smoothstep(1.25,4.5,d)"),
         ("smoothstep(0.44,0.84,abs(p.y)", "smoothstep(0.78,0.95,abs(p.y)"))
    )
    for old, new in profile:
        if source.count(old) != 1:
            raise ValueError(f"Update the two-line label profile for {old}")
        source = source.replace(old, new)
    return source


def web():
    glass = relay_sources()
    wasm = OUT / "tabbar.wasm"
    run("blood", "build", "tabbar_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    shared = HERE.parent / "segments/web"
    optics = glass / "web"
    page = (src / "index.html").read_text()
    styles = [COMPOSER / "web/picker.css", shared / "style.css", src / "tabs.css", src / "style.css"]
    scripts = [shared / "icons.js", src / "bridge.js", optics / "glass.js", optics / "canvas.js",
               src / "tabs.js", src / "demo.js"]
    page = page.replace("/*STYLE*/", "\n".join(path.read_text() for path in styles))
    page = page.replace("/*SHADER*/", label_band((glass / "glass/optics.wgsl").read_text()) + (optics / "glass.wgsl").read_text())
    page = page.replace("/*SCRIPT*/", "\n".join(
        label_band(path.read_text(), software=True) if path.name == "canvas.js" else path.read_text()
        for path in scripts))
    for name, path in [("WASMBASE64", wasm), ("ARTWORK", COMPOSER / "Headlands.jpg")]:
        page = page.replace(name, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("TabBar.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(page.replace("EMBED_FLAG", flag))
        print(OUT / name)


def compat():
    """Compile the optional stock ui.View adapter and a real pasted web style."""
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
        + '    assert(style.edge is .Top && style.layout is .Split && style.liquid == 0.425 && style.blur == 7.5)\n}\n')
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    glass = relay_sources()
    shared = runpy.run_path(str(glass / "build.py"))
    replace = shared["replace"]
    marker = NATIVE / ".tab-bar-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Cove", "dev.bloodkit.cove", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "cove"
    src = HERE / "apple"
    for package in ("core", "example"):
        shutil.copytree(HERE / package, NATIVE / package, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(".blood", "build"))
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "surface.blood", kit / "src/tab_bar.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "tabbar" }, Dep { name: "headlands" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "tabbar" }, Dep { name: "headlands" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(COMPOSER / "Headlands.jpg", NATIVE)
    replace(NATIVE / "scripts/bundle-app.sh", 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"',
            'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"\ncp ' + shlex.quote(str(NATIVE / 'Headlands.jpg')) + ' "$RES_DIR/"')

    # Regions double as individually selectable VoiceOver tabs. Use the
    # normal canvas capture path for scrubs and its own keyboard focus ring.
    shared["photo_meter"](kit, glass / "apple")
    plan = kit / "src/ui_plan.blood"
    replace(plan, "pub struct UiCanvasRegion {",
            "pub struct UiCanvasRegion {\n    pub is_tab: bool = false\n    pub chosen: bool = false")
    for name in ("ui_plan", "ui_builders"):
        replace(kit / f"src/{name}.blood", "    pub regions: Vec<UiCanvasRegion> = Vec.new()",
                "    pub regions: Vec<UiCanvasRegion> = Vec.new()\n"
                "    pub bars: Vec<GlassTabBar> = Vec.new()\n    pub camera: headlands.Camera = headlands.Camera {}")
    replace(kit / "src/ui_canvas.blood", "    c.regions = std.mem.take(mut cv.regions)",
            "    c.regions = std.mem.take(mut cv.regions)\n    c.bars = std.mem.take(mut cv.bars)\n    c.camera = cv.camera")
    canvas = kit / "src/ui_runtime_canvas.blood"
    replace(canvas, "    hr.no_scroll_cancel = area.drags",
            "    hr.no_scroll_cancel = area.drags\n"
            "    if area.is_tab { hr.role = AX_ROLE_TAB; hr.selected = area.chosen; hr.cursor = CURSOR_POINTER }")
    marker = "    if quiet { ctx_push_decorative(mut ctx) }"
    replace(canvas, marker, "    let first_image = ctx.card_layers[clamp_l(layer)].len()\n" + marker)
    replace(canvas, "    if quiet { ctx_pop_decorative(mut ctx) }",
            "    ui_tour_crop(mut ctx, layer, first_image, c.camera)\n"
            "    for part in c.bars.view_of() { ui_draw_tabs(mut rt, mut ctx, win, layer, first_image, cr, part) }\n"
            "    if quiet { ctx_pop_decorative(mut ctx) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if part.is_tab { LAYER_GLASS_CHROME } else { layer }, cr, part)")

    # A titleless photograph continues under UIKit's translucent navigation buttons.
    replace(kit / "src/ui_header.blood",
            "if page.header is .Some(_) { HNAV_LARGE_NEVER } else { HNAV_LARGE_ALWAYS }",
            'if page.header is .Some(_) || page.title == "" { HNAV_LARGE_NEVER } else { HNAV_LARGE_ALWAYS }')
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")

    # The photo's centre placeholder belongs to the main pass only. Its narrow safe-area
    # extensions need the same backing colour while loading, without a clipped second glyph.
    replace(canvas, "pic: (u32, f32, f32)) needs", "pic: (u32, f32, f32), placeholder: bool = true) needs")
    replace(canvas, "if side >= 20.0 { ctx_add_symbol", "if placeholder && side >= 20.0 { ctx_add_symbol")
    replace(canvas, "ctx.palette.text_tertiary, VIBRANCY_NONE", "ctx.palette.text_secondary, VIBRANCY_NONE")
    replace(canvas, "r, c, pictures[before])", "r, c, pictures[before], false)")

    for name, host in (("events", "app"), ("ios_run", "host")):
        marker = "    inp.clock.now_s = host_wall_clock_seconds()"
        replace(kit / f"src/ui_runtime_{name}.blood", marker,
                marker + f"\n    inp.reduce_motion = ctx_reduce_motion({host}.ctx)")

    # A glass plate and the moving smaller lens both sample the same scene.
    shader = kit / "shaders/liquid_glass.metal"
    lens = label_band(shared["metal_optics"]()) + (glass / "apple/lens.metal").read_text()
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
