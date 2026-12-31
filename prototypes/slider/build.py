#!/usr/bin/env python3
"""Build the glass slider without changing installed BloodKit packages."""
import argparse
from base64 import b64encode
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/slider"
COMPOSER = HERE.parent / "composer"
NATIVE = OUT / "native"


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def web():
    wasm = OUT / "slider.wasm"
    run("blood", "build", "slider_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    harness = HERE.parent / "segments/web"
    html = (src / "index.html").read_text()
    css = "\n".join(path.read_text() for path in
                    (COMPOSER / "web/picker.css", harness / "style.css", src / "slider.css", src / "style.css"))
    scripts = ["bridge.js", "glass.js", "canvas.js", "slider.js", "editor.js"]
    html = html.replace("/*STYLE*/", css).replace("/*SHADER*/", (src / "glass.wgsl").read_text())
    html = html.replace("/*SCRIPT*/", (harness / "icons.js").read_text() + "\n" + "\n".join((src / file).read_text() for file in scripts))
    for key, path in [("WASMBASE64", wasm), ("ARTWORK", COMPOSER / "Headlands.jpg")]:
        html = html.replace(key, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("Slider.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(html.replace("EMBED_FLAG", flag))
        print(OUT / name)


def replace(path, old, new, expected=1):
    text = path.read_text()
    if text.count(old) != expected:
        raise RuntimeError(f"Update the prototype adapter for {path.name} ({old!r})")
    path.write_text(text.replace(old, new))


def copy_core(folder):
    shutil.copytree(HERE / "core", folder / "core", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".blood", "build"))


def compat():
    # Keep the stock UI dependency out of the import-free Wasm module and the native app.
    folder = OUT / "compat"
    folder.mkdir(exist_ok=True)
    copy_core(folder)
    shutil.copytree(HERE / "compat", folder / "glass", dirs_exist_ok=True)
    (folder / "workspace.blood").write_text(
        'Workspace {\n    toolchain: "0.0.25"\n    members: ["core", "glass"]\n}\n')
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    marker = NATIVE / ".slider-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Lumen", "dev.bloodkit.slider", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "lumen"
    src = HERE / "apple"
    copy_core(NATIVE)
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "surface.blood", kit / "src/slider_surface.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "slider" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "slider" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(COMPOSER / "Headlands.jpg", NATIVE)
    replace(NATIVE / "scripts/bundle-app.sh", 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"',
            'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"\ncp ' + shlex.quote(str(NATIVE / 'Headlands.jpg')) + ' "$RES_DIR/"')

    # Carry control descriptions with the canvas and keep one motion per window and control id.
    for name in ("ui_plan", "ui_builders"):
        replace(kit / f"src/{name}.blood", "    pub regions: Vec<UiCanvasRegion> = Vec.new()",
                "    pub regions: Vec<UiCanvasRegion> = Vec.new()\n    pub lenses: Vec<GlassSlider> = Vec.new()")
    replace(kit / "src/ui_canvas.blood", "    c.regions = std.mem.take(mut cv.regions)",
            "    c.regions = std.mem.take(mut cv.regions)\n    c.lenses = std.mem.take(mut cv.lenses)")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {",
            "pub struct UiWindowRuntime {\n    slider_tracks: Vec<SliderTrack> = Vec.new()")
    canvas = kit / "src/ui_runtime_canvas.blood"
    replace(canvas, "    if quiet { ctx_pop_decorative(mut ctx) }",
            "    for part in c.lenses.view_of() { ui_draw_slider(mut rt, mut ctx, cr, part, photo) }\n"
            "    if quiet { ctx_pop_decorative(mut ctx) }")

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

    # A keyboard/VoiceOver step is a semantic increment. Turning it into a
    # short pointer gesture would lose it in the grab tolerance of the thumb.
    replace(kit / "src/ui_canvas.blood", "pub struct UiCanvasDragEv {",
            "pub struct UiCanvasDragEv {\n    pub nudge: i32 = 0i32\n    pub fine: bool = false")
    replace(canvas, "y: f32, phase: CanvasDragPhase) {", "y: f32, phase: CanvasDragPhase, fine: bool = false) {")
    replace(canvas, "phase, raw_x: x, raw_y: y }", "phase, raw_x: x, raw_y: y, fine }")
    replace(canvas, "spot.id, raw.0, raw.1, .Began)", "spot.id, raw.0, raw.1, .Began, (ev.mods & MOD_SHIFT) != 0u32)")
    replace(canvas, "hold.raw.1, if up { .Ended } else { .Changed })",
            "hold.raw.1, if up { .Ended } else { .Changed }, (ev.mods & MOD_SHIFT) != 0u32)")
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasRegion {",
            "pub struct UiCanvasRegion {\n    pub is_slider: bool = false")
    replace(canvas, "priv struct UiCanvasSpot {", "priv struct UiCanvasSpot {\n    is_slider: bool = false")
    replace(canvas, "mirrored: ctx_is_rtl(ctx), at: area.at",
            "mirrored: ctx_is_rtl(ctx), at: area.at, is_slider: area.is_slider")
    replace(canvas, "    let to = fmin_f32(fmax_f32(spot.at", """    if spot.is_slider {
        at.drags.push(UiCanvasDragEv { id: spot.id.clone(), phase: .Ended, x: spot.at, y: 0.5,
            nudge: if forward { 1i32 } else { -1i32 } })
        presses.push(move at)
        return
    }
    let to = fmin_f32(fmax_f32(spot.at""")
    replace(canvas, "if !area.drags { hr.cursor", "if !area.drags || area.is_slider { hr.cursor")

    # The canvas photo is the first picture. The histogram is cached with that
    # texture and the current grade is passed to the original image draw.
    replace(canvas, "    if room is .Some(around) {", "    let photo = 0u32\n    if room is .Some(around) {")
    replace(canvas, "        ui_draw_canvas_cmds(mut ctx, layer, cr, ",
            "        if pictures.len() > 0u64 { photo = pictures[0].0 }\n"
            "        ui_draw_canvas_cmds(mut ctx, layer, cr, ", expected=2)
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasDraw {",
            "pub struct UiCanvasDraw {\n    pub grade: PhotoGrade = PhotoGrade {}")
    replace(canvas, "        if c.kind == UI_CV_IMAGE { ctx_add_image_fill(mut ctx, layer, r, pic.0, pic.1, pic.2, radius, 1.0) }",
            """        if c.kind == UI_CV_IMAGE {
            let l = clamp_l(layer)
            let n = ctx.card_layers[l].len()
            ctx_add_image_fill(mut ctx, layer, r, pic.0, pic.1, pic.2, radius, 1.0)
            if c.grade.enabled && ctx.card_layers[l].len() > n {
                ctx.card_layers[l][n].tint_color = Vec4 { x: c.grade.gain, y: c.grade.saturation, z: c.grade.warmth, w: 0.0 }
                ctx.card_layers[l][n].params4.z = c.grade.offset - 1.0
            }
        }""")
    textures = kit / "mac/metal/09_textures.inc"
    upload = "static id<MTLTexture> bk_metal_upload_rgba_texture("
    replace(textures, upload, (src / "histogram.inc").read_text() + "\n" + upload)
    row = "withBytes:rgba bytesPerRow:(NSUInteger)w * 4];"
    replace(textures, row, row + "\n    bk_slider_measure(tex, rgba, w, h);")
    release = "void     bk_metal_texture_release(BkMetalEngine *eng, uint32_t tex_id);"
    replace(kit / "mac/bloodkit_internal.h", release, release + "\n"
            "void bk_metal_slider_histogram(BkMetalEngine *eng, uint32_t tex_id, float *out, size_t count);")
    for name in ("mac/appkit/media.inc", "ios/private/23_window_events_and_rendering.inc"):
        replace(kit / name, "void bk_texture_release(", """void bk_slider_histogram(uint64_t handle, uint32_t tex_id, float *out, size_t n) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_slider_histogram(slot->metal, tex_id, out, n);
}

void bk_texture_release(""")
    replace(kit / "src/ffi.blood", "    fn texture_release(",
            '    fn slider_histogram(handle: u64, tex_id: u32, mut bins: [f32]) = "bk_slider_histogram"\n'
            "    fn texture_release(")

    shader = kit / "shaders/liquid_glass.metal"
    replace(shader, "float dimAmount = in.params4.z;", "float dimAmount = max(in.params4.z, 0.0);")
    read = "        float4 texS = rgbaTex.sample(s, uv, uvStep);"
    replace(shader, read, read + "\n" + (src / "photo.metal").read_text())
    replace(shader, "fragment float4 uiSurfaceFragment(",
            (src / "lens.metal").read_text() + "\nfragment float4 uiSurfaceFragment(")
    replace(shader, "        // Frosted: a blur",
            "        if (in.params4.x == 1.0) return sliderPixel(in, glassMipTex);\n\n        // Frosted: a blur")
    run("./bin/bk", "shaders", cwd=NATIVE)
    print(NATIVE, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["web", "test", "apple", "mac", "ios", "compat"])
    target = parser.parse_args().target
    OUT.mkdir(parents=True, exist_ok=True)
    if target == "compat":
        compat()
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
    if target in ("web", "test"):
        web()
        if target == "test":
            run("node", "tests/wasm.cjs")
    else:
        apple()
        if target == "mac":
            run("./bin/bk", "build", "mac", cwd=NATIVE)
        if target == "ios":
            run("./bin/bk", "build", "ios", "--resource", NATIVE / "Headlands.jpg", cwd=NATIVE)


if __name__ == "__main__":
    main()
