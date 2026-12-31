#!/usr/bin/env python3
"""Build the glass segmented control without changing installed BloodKit packages."""
import argparse
from base64 import b64encode
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/segments"
COMPOSER = HERE.parent / "composer"
NATIVE = OUT / "native"


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def web():
    wasm = OUT / "segments.wasm"
    run("blood", "build", "segments_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    html = (src / "index.html").read_text()
    css = "\n".join(path.read_text() for path in
                    (COMPOSER / "web/picker.css", src / "style.css", src / "segments.css"))
    scripts = ["bridge.js", "icons.js", "glass.js", "canvas.js", "segments.js", "playground.js"]
    html = html.replace("/*STYLE*/", css).replace("/*SHADER*/", (src / "glass.wgsl").read_text())
    html = html.replace("/*SCRIPT*/", "\n".join((src / file).read_text() for file in scripts))
    for key, path in [("WASMBASE64", wasm), ("ARTWORK", COMPOSER / "Headlands.jpg")]:
        html = html.replace(key, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("Segments.html", "false"), ("Inline.html", "true")]:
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
    marker = NATIVE / ".segments-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Prism", "dev.bloodkit.segments", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "prism"
    src = HERE / "apple"
    copy_core(NATIVE)
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "surface.blood", kit / "src/segment_surface.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "segments" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "segments" }]')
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
                "    pub regions: Vec<UiCanvasRegion> = Vec.new()\n    pub lenses: Vec<GlassSegments> = Vec.new()")
    replace(kit / "src/ui_canvas.blood", "    c.regions = std.mem.take(mut cv.regions)",
            "    c.regions = std.mem.take(mut cv.regions)\n    c.lenses = std.mem.take(mut cv.lenses)")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {",
            "pub struct UiWindowRuntime {\n    segment_tracks: Vec<SegmentTrack> = Vec.new()")
    canvas = kit / "src/ui_runtime_canvas.blood"
    replace(canvas, "    if quiet { ctx_pop_decorative(mut ctx) }",
            "    for part in c.lenses.view_of() { ui_draw_segments(mut rt, mut ctx, cr, part) }\n"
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

    # Keyboard and VoiceOver advance by exactly one segment. Ordinary canvas sliders keep their step.
    replace(kit / "src/ui_plan.blood", "pub struct UiCanvasRegion {",
            "pub struct UiCanvasRegion {\n    pub step: f32 = 0.1")
    replace(canvas, "priv struct UiCanvasSpot {", "priv struct UiCanvasSpot {\n    step: f32 = 0.1")
    replace(canvas, "mirrored: ctx_is_rtl(ctx), at: area.at", "mirrored: ctx_is_rtl(ctx), at: area.at, step: area.step")
    replace(canvas, "if forward { UI_CANVAS_STEP } else { 0.0 - UI_CANVAS_STEP }",
            "if forward { spot.step } else { 0.0 - spot.step }")
    replace(canvas, "if !area.drags { hr.cursor", "if !area.drags || area.step != UI_CANVAS_STEP { hr.cursor")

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
    replace(shader, read, read + "\n" + (src / "photo.metal").read_text())
    replace(shader, "        // Frosted: a blur", (src / "lens.metal").read_text() + "\n        // Frosted: a blur")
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
