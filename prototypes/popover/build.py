#!/usr/bin/env python3
"""Build Drift in isolation. Apple hooks only modify a generated demo app."""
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
OUT = ROOT / "build/popover"
NATIVE = OUT / "native"
ART = HERE.parent / "composer/Headlands.jpg"
RELAY = HERE.parent / "toast"
SHARED = runpy.run_path(str(RELAY / "build.py"))


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def swap(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError(f"Update the panel renderer for {old!r}")
    return text.replace(old, new)


def optics(metal=False):
    """Reuse the physical glass model. Text can occupy the entire panel."""
    source = SHARED["metal_optics"]() if metal else (RELAY / "glass/optics.wgsl").read_text()
    source = swap(source, "smoothstep(4.0,12.0,d)*(1.0-smoothstep(0.44,0.84,abs(p.y)/max(body.y,0.1)))",
                  "smoothstep(4.0,12.0,d)")
    pointer = (HERE / "glass/pointer.wgsl").read_text()
    if metal:
        pointer = swap(pointer, "fn panelSurface(p:vec2f, body:vec4f, tip:vec4f) -> vec3f {",
                       "static float3 panelSurface(float2 p, float4 body, float4 tip) {")
        for n in (2, 3, 4):
            pointer = pointer.replace(f"vec{n}f", f"float{n}")
        pointer = pointer.replace("let ", "auto ").replace("var ", "auto ")
    host = (RELAY / ("apple/lens.metal" if metal else "web/glass.wgsl")).read_text()
    return source + pointer + swap(host, "lensSurface(", "panelSurface(")


def renderer():
    """Relay allocates for one line and passes a bead in its second vector.
    Use that vector for the pointer and allow for all detent heights.
    """
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "(p.w + 84) / 64)*64, h = 176", "(p.w + 112) / 64)*64, h = Math.ceil((p.h + 112) / 64)*64")
    gpu = swap(gpu, "p.bx-p.x, p.by-p.y, p.br", "p.offset, p.side, p.arrow")
    # Both paths need identical reconstruction filters for high-frequency
    # images. Browser bitmap resizing can differ from the 2D canvas kernel.
    gpu = swap(gpu, "4096/Math.max", "2048/Math.max")
    start = gpu.index("          const bitmap=await createImageBitmap(")
    end = gpu.index("        }\n      } catch(error)", start)
    gpu = gpu[:start] + """          const bitmap=document.createElement("canvas");
          bitmap.width=size[0]; bitmap.height=size[1];
          const ctx=bitmap.getContext("2d",{willReadFrequently:true});
          ctx.imageSmoothingQuality="high";
          ctx.drawImage(image,0,0,...size);
          if (token!==generation) { next.destroy(); return false }
          device.queue.copyExternalImageToTexture({source:bitmap},{texture:next,mipLevel},size);
""" + gpu[end:]
    cpu = (RELAY / "web/canvas.js").read_text()
    cpu = swap(cpu, "p.bx,p.by,p.br", "p.offset,p.side,p.arrow")
    cpu = swap(cpu, "bx=p.bx-p.x,by=p.by-p.y,", "")
    cpu = swap(cpu, "k=Math.min(p.br*1.8,8+pull*13), ", "")
    start = cpu.index("        if(Math.abs(y)>hh+32")
    end = cpu.index("        for(let i=0;i<W;i++)", start)
    cpu = cpu[:start] + "        if(Math.abs(y)>hh+32+p.arrow) continue;\n" + cpu[end:]
    start = cpu.index("          if(p.br>.05)")
    end = cpu.index("          if(sd>32)", start)
    cpu = cpu[:start] + """          if (p.arrow>.05 && sd>=-18) {
            const bent=bendEdge(sd,nx,ny,x,y,p.offset,p.side,p.arrow);
            if (bent) [sd,nx,ny]=bent;
          }
""" + cpu[end:]
    cpu = swap(cpu, "const band=guard*ease", "const band=ease")
    return gpu + (HERE / "glass/pointer.js").read_text() + cpu


def web():
    wasm = OUT / "floatpanel.wasm"
    run("blood", "build", "floatpanel_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    shared = HERE.parent / "segments/web"
    page = (src / "index.html").read_text()
    styles = [ART.parent / "web/picker.css", shared / "style.css", src / "panel.css", src / "style.css"]
    scripts = [shared / "icons.js", src / "bridge.js", src / "panel.js", src / "demo.js"]
    page = page.replace("/*STYLE*/", "\n".join(path.read_text() for path in styles))
    page = page.replace("/*SHADER*/", optics())
    page = page.replace("/*SCRIPT*/", renderer() + "\n".join(path.read_text() for path in scripts))
    for name, path in [("WASMBASE64", wasm), ("ARTWORK", ART)]:
        page = page.replace(name, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("Popover.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(page.replace("EMBED_FLAG", flag))
        print(OUT / name)


def compat():
    """Compile a pasted Blood style alongside both stock call signatures."""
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
        + '    assert(style.side is .Left && style.presentation is .Popover && style.arrow == 9.0)\n'
        + '    assert(style.liquid == 0.425 && style.blur == 7.5 && style.drawer_width == 353.0)\n}\n')
    run("blood", "pkg", "lock", cwd=folder)
    run("blood", "check", "--all-errors", cwd=folder)
    run("blood", "lint", cwd=folder)
    run("blood", "test", "glass", cwd=folder)


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    replace = SHARED["replace"]
    marker = NATIVE / ".popover-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Drift", "dev.bloodkit.drift", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "drift"
    src = HERE / "apple"
    for package in ("core", "example"):
        shutil.copytree(HERE / package, NATIVE / package, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(".blood", "build"))
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "surface.blood", kit / "src/float_panel.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "floatpanel" }, Dep { name: "trail" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "floatpanel" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(ART, NATIVE)
    replace(NATIVE / "scripts/bundle-app.sh", 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"',
            'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"\ncp ' + shlex.quote(str(NATIVE / 'Headlands.jpg')) + ' "$RES_DIR/"')

    SHARED["photo_meter"](kit, RELAY / "apple")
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
            "pub struct UiCanvasRegion {\n    pub panel_backdrop: bool = false\n    pub panel_grip: bool = false")
    marker = "    if !area.drags { hr.cursor = CURSOR_POINTER }"
    replace(canvas, marker, marker + "\n    if area.panel_backdrop { hr.role = AX_ROLE_GROUP; hr.cursor = CURSOR_ARROW }\n"
            "    if area.panel_grip { hr.role = AX_ROLE_BUTTON; hr.cursor = CURSOR_POINTER }")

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

    # Metal samples the native scene using the same edge profile as WebGPU.
    shader = kit / "shaders/liquid_glass.metal"
    lens = optics(metal=True)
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
