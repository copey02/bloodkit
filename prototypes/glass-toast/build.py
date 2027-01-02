#!/usr/bin/env python3
"""Build the glass toast without changing installed BloodKit packages."""
import argparse
from base64 import b64encode
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-toast"
COMPOSER = HERE.parent / "composer"
NATIVE = OUT / "native"
RELAY = HERE.parent / "toast"
OPTICS = RELAY / "glass/optics.wgsl"


def metal_optics():
    """Share the shader math. Only unqualified float functions and locals differ in syntax."""
    def signature(match):
        name, args, result = match.groups()
        params = ", ".join(" ".join(reversed(arg.strip().split(":"))) for arg in args.split(","))
        return f"static {result} {name}({params}) {{"

    source = re.sub(r"^fn (\w+)\(([^)]*)\) -> (\w+) \{", signature, OPTICS.read_text(), flags=re.M)
    source = re.sub(r"\bvec([234])f\b", r"float\1", source)
    source = re.sub(r"\bf32\b", "float", source)
    return re.sub(r"\b(let|var)\b", "auto", source)


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def web():
    wasm = OUT / "toast.wasm"
    run("blood", "build", "toast_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    harness = HERE.parent / "segments/web"
    html = (src / "index.html").read_text()
    css = "\n".join(path.read_text() for path in
                    (COMPOSER / "web/picker.css", harness / "style.css", src / "toast.css", src / "style.css"))
    scripts = ["bridge.js", "glass.js", "canvas.js", "toast.js", "demo.js"]
    shader = OPTICS.read_text() + (RELAY / "web/glass.wgsl").read_text()
    common = (harness / "icons.js").read_text() + "\n" + "\n".join(
        ((RELAY / "web" if file in ("glass.js", "canvas.js") else src) / file).read_text()
        for file in scripts[:-1])
    html = html.replace("/*STYLE*/", css).replace("/*SHADER*/", shader)
    html = html.replace("/*SCRIPT*/", common + "\n" + (src / "demo.js").read_text())
    data = b64encode(wasm.read_bytes()).decode("ascii")
    (OUT / "Beacon.mjs").write_text(
        f'const bytes=Uint8Array.from(atob("{data}"),c=>c.charCodeAt(0));\n'
        + "const shader = `" + shader + "`;\n" + common + "\n" + (src / "embed.js").read_text())
    scoped = (src / "toast.css").read_text().replace("#notices", ":scope").replace(
        "#demo ", ":scope ").replace("#bridge", ".bridge")
    (OUT / "Beacon.css").write_text("""@scope (.beacon-host) {
    * { box-sizing:border-box }
    [hidden] { display:none!important }
    button { display:flex; align-items:center; justify-content:center; padding:0; border:none;
             background:none; color:inherit; font:inherit; cursor:pointer }
    """ + scoped + "}\n")
    for key, path in [("WASMBASE64", wasm), ("ARTWORK", COMPOSER / "Headlands.jpg")]:
        html = html.replace(key, b64encode(path.read_bytes()).decode("ascii"))
    for name, flag in [("Toast.html", "false"), ("Inline.html", "true")]:
        (OUT / name).write_text(html.replace("EMBED_FLAG", flag))
        print(OUT / name)


def replace(path, old, new, expected=1):
    text = path.read_text()
    if text.count(old) != expected:
        raise RuntimeError(f"Update the prototype adapter for {path.name} ({old!r})")
    path.write_text(text.replace(old, new))


def photo_meter(kit, src):
    """Reuse the native decoder and its cache, with a 16 KiB meter per photo."""
    textures = kit / "mac/metal/09_textures.inc"
    marker = "static uint64_t bk_metal_texture_byte_size("
    replace(textures, marker, (src / "meter.inc").read_text() + "\n" + marker)
    marker = "id<MTLTexture> tex = bk_metal_upload_rgba_texture(dev, rgba, w, h);"
    replace(textures, marker, marker + "\n    bk_toast_meter(tex, rgba, w, h);")
    args = "uint32_t tex_id, float u, float v, float du, float dv)"
    signature = "float bk_toast_luma(uint64_t handle, " + args
    marker = "uint32_t bk_metal_texture_load_file("
    replace(kit / "mac/bloodkit_internal.h", marker,
            "float bk_metal_toast_luma(BkMetalEngine *eng, " + args + ";\n" + marker)
    marker = "uint32_t bk_texture_load_file("
    replace(kit / "mac/bloodkit_abi.h", marker, signature + ";\n" + marker)
    for host in ("mac/appkit/rendering.inc", "ios/private/23_window_events_and_rendering.inc"):
        replace(kit / host, marker, signature + " {\n"
                "    BkWindowSlot *slot = bk_slot_get(handle);\n"
                "    return slot ? bk_metal_toast_luma(slot->metal, tex_id, u, v, du, dv) : -1.0f;\n"
                "}\n\n" + marker)
    marker = "pub extern service BkHost {"
    replace(kit / "src/ffi.blood", marker, marker +
            '\n    fn toast_luma(handle: u64, tex_id: u32, u: f32, v: f32, du: f32, dv: f32) -> f32 = "bk_toast_luma"')


def apple():
    """Stage hooks in a throwaway bk new workspace. The installed libraries stay untouched."""
    marker = NATIVE / ".toast-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Beacon", "dev.bloodkit.beacon", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()

    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "beacon"
    src = HERE / "apple"
    for package in ("core", "example"):
        shutil.copytree(HERE / package, NATIVE / package, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(".blood", "build"))
    for name in ("draw", "state", "tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "surface.blood", kit / "src/toast_surface.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "beaconkit" }, Dep { name: "postcard" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "beaconkit" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    shutil.copy2(COMPOSER / "Headlands.jpg", NATIVE)
    replace(NATIVE / "scripts/bundle-app.sh", 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"',
            'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"\ncp ' + shlex.quote(str(NATIVE / 'Headlands.jpg')) + ' "$RES_DIR/"')

    # Keep optics, text and accessible hit regions in the same canvas plan.
    photo_meter(kit, src)
    for name in ("ui_plan", "ui_builders"):
        replace(kit / f"src/{name}.blood", "    pub regions: Vec<UiCanvasRegion> = Vec.new()",
                "    pub regions: Vec<UiCanvasRegion> = Vec.new()\n    pub notices: Vec<GlassNotice> = Vec.new()")
    replace(kit / "src/ui_canvas.blood", "    c.regions = std.mem.take(mut cv.regions)",
            "    c.regions = std.mem.take(mut cv.regions)\n    c.notices = std.mem.take(mut cv.notices)")
    canvas = kit / "src/ui_runtime_canvas.blood"
    marker = "    if quiet { ctx_push_decorative(mut ctx) }"
    replace(canvas, marker, "    let first_image = ctx.card_layers[clamp_l(layer)].len()\n" + marker)
    replace(canvas, "    if quiet { ctx_pop_decorative(mut ctx) }",
            "    for part in c.notices.view_of() { ui_draw_notice(mut rt, mut ctx, win, layer, first_image, cr, part) }\n"
            "    if quiet { ctx_pop_decorative(mut ctx) }")

    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.notices.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")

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

    # Pass native motion preferences and Mac hover and focus into the Blood host.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {",
            "pub struct UiFrameInputs {\n    pub unfolded: bool = false\n    pub toast_over: bool = false")
    ios = kit / "ios/private/11_metal_canvas_and_surfaces.inc"
    marker = "    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches"
    replace(ios, marker, (HERE.parent / "context-menu/apple/hinge.inc").read_text() + "\n" + marker)
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", "pub struct UiWindowRuntime {\n    unfolded: bool = false")
    for name, host in (("events", "app"), ("ios_run", "host")):
        event = "        ui_dev_event(mut rt, ev.kind, ev.a)"
        replace(kit / f"src/ui_runtime_{name}.blood", event, event +
                "\n        if ev.kind == 0x464F4C44u32 { rt.unfolded = ev.a != 0u32; inp.unfolded = rt.unfolded; continue }")
        marker = "    inp.clock.now_s = host_wall_clock_seconds()"
        extra = f"\n    inp.unfolded = rt.unfolded\n    inp.reduce_motion = ctx_reduce_motion({host}.ctx)"
        if host == "app":
            extra += "\n    inp.toast_over = ui_notice_over(app.ctx)"
        replace(kit / f"src/ui_runtime_{name}.blood", marker, marker + extra)

    shader = kit / "shaders/liquid_glass.metal"
    replace(shader, "fragment float4 uiSurfaceFragment(",
            metal_optics() + (RELAY / "apple/lens.metal").read_text() + "\nfragment float4 uiSurfaceFragment(")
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

    else:
        apple()
        if target == "mac":
            run("./bin/bk", "build", "mac", cwd=NATIVE)
        if target == "ios":
            run("./bin/bk", "build", "ios", "--resource", NATIVE / "Headlands.jpg", cwd=NATIVE)


if __name__ == "__main__":
    main()
