"""Install Halo's hooks only in a generated bk new app."""
from pathlib import Path
import re
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/progress-gauge/native"
GLINT = runpy.run_path(str(HERE.parent / "glass-controls/apple/stage.py"))
SHARED = GLINT["SHARED"]
replace = SHARED["replace"]
excerpt = GLINT["excerpt"]


def controls(kit):
    # Glint supplies the canvas event routing, not its interactive slider
    # regions. Indicators are read-only and must never register as taps.
    GLINT["geometry"](kit)
    source = kit / "src"
    replace(source / "ui_inputs.blood", "Vec<glasscontrols.Event>", "Vec<halokit.Event>")
    env = excerpt((HERE.parent / "color-picker/apple/input.blood").read_text(),
                  "@derive(Copy)\npub struct IrisEnvironment", "/// Divide")
    env = env.replace("Iris", "Panel").replace("iris", "panel")
    keys = excerpt((HERE.parent / "glass-controls/apple/input.blood").read_text(),
                   "priv fn panel_key", "/// UIKit exposes")
    keys = keys.replace("glasscontrols.Event", "halokit.Event")
    (source / "panel_input.blood").write_text("namespace bloodkit\n\n" + env + keys + (SRC / "input.blood").read_text())
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(source / f"{name}.blood", marker, marker + "\n    pub panels: Vec<HaloPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(source / "ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    replace(source / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub halo_role: u32 = 0u32
    pub unavailable: bool = false
    pub chosen: bool = false
    pub key_focus: bool = false""")
    canvas = source / "ui_runtime_canvas.blood"
    # Use the artwork's backing color while the texture loads, including
    # the strips under the bars where a central photo glyph would be clipped.
    marker = "    ctx_add_rect_over_images(mut ctx, layer, r, ctx.palette.surface_subtle, radius)"
    replace(canvas, marker, """    if c.tint is .Custom(backing) {
        ctx_add_rect_over_images(mut ctx, layer, r, backing, radius)
        return
    }
""" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker, marker + "\n    for part in c.panels.view_of() { ui_draw_panel(mut rt, mut ctx, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.panels.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")
    replace(canvas, "    ctx_add_hit(mut ctx, ui_canvas_region_hit(area, r))", """    if area.halo_role == AX_ROLE_PROGRESS {
        // Touch exploration picks the highest region. Place the readout
        // above the canvas group (10) without registering a tap handler.
        let progress = HitRegion.new(area.id, r, 20, AX_ROLE_PROGRESS, area.label)
        progress.value_str = area.value.clone()
        ctx_add_hit(mut ctx, progress)
        return
    }
    let hit = ui_canvas_region_hit(area, r)
    ui_panel_traits(mut hit, area, ctx.is_ios_platform)
    ctx_add_hit(mut ctx, hit)""")
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")


def flow_optics():
    # Relay's restricted WGSL subset uses only value arguments, local
    # bindings and vector arithmetic. Translate those spellings for MSL.
    def signature(match):
        name, args, result = match.groups()
        params = ", ".join(" ".join(reversed(arg.strip().split(":"))) for arg in args.split(","))
        return f"static {result} {name}({params}) {{"

    source = (HERE / "glass/flow.wgsl").read_text()
    source = re.sub(r"^fn (\w+)\(([^)]*)\) -> (\w+) \{", signature, source, flags=re.M)
    source = re.sub(r"\bvec([234])f\b", r"float\1", source)
    return re.sub(r"\b(let|var)\b", "auto", source.replace("f32", "float"))


def metal(kit, panel_optics):
    (kit / "src/panel_surface.blood").write_text("namespace bloodkit\n\n" + (SRC / "surface.blood").read_text())
    shader = kit / "shaders/liquid_glass.metal"
    optics = panel_optics(SHARED["metal_optics"]()) + flow_optics()
    sample = (HERE.parent / "toast/apple/lens.metal").read_text().split("static float4 toastPixel")[0]
    glass = optics + sample + (SRC / "halo.metal").read_text()
    pad = "    float padPx = isGlass * 1.5 * max(inst.params1.w, 1.0);"
    replace(shader, pad, pad + """
    if (inst.params0.z == 1.0 && inst.params4.x == 24.0)
        padPx = 32.0 * inst.params1.w;""")
    marker = "fragment float4 uiSurfaceFragment("
    replace(shader, marker, glass + "\n" + marker)
    mode = "    float mode = in.params0.z;"
    replace(shader, mode, mode + """
    if (mode == 1.0 && in.params4.x == 24.0)
        return haloPixel(in, sceneTex, glassMipTex);""")


def stage(packages, target, panel_optics):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Halo", "dev.bloodkit.halo", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "halo"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "halokit" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "downlink" },' + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    media.mkdir(exist_ok=True)
    for image in sorted((HERE / "art").glob("*.jpg")):
        shutil.copy2(image, media)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    GLINT["SHEET"]["hardware"](kit)
    controls(kit)
    metal(kit, panel_optics)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
