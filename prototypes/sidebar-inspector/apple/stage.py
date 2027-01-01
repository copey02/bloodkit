"""Install Vantage's hooks only in a generated bk new app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/sidebar-inspector/native"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
SHARED = CLEAR["SHARED"]
FOLIO = HERE.parent / "context-menu/apple"
replace = SHARED["replace"]
excerpt = CLEAR["excerpt"]


def hardware(kit):
    CLEAR["keyboard"](kit)
    # Keep Prism's navigation handling and use the demo keys in place of 1–3.
    path = kit / "ios/private/20_control_sync_and_events.inc"
    def cases(keys):
        return "\n".join(f"                case UIKeyboardHIDUsageKeyboard{k}: code = {n}; break;" for k, n in keys)
    replace(path, cases([("1", 18), ("2", 19), ("3", 20)]),
            cases([("Spacebar", 49), ("ReturnOrEnter", 36), ("Tab", 48),
                   ("S", 1), ("I", 34), ("F", 3), ("OpenBracket", 33), ("CloseBracket", 30)]))
    replace(path, "if (!(mods & (UIKeyModifierShift | UIKeyModifierAlternate | UIKeyModifierControl)) &&",
            "if ((!(mods & UIKeyModifierShift) || keyCode == UIKeyboardHIDUsageKeyboardTab) && "
            "!(mods & (UIKeyModifierAlternate | UIKeyModifierControl | UIKeyModifierCommand)) &&")
    replace(path, "                ev.a = code;\n                bk_slot_push_event(slot, ev);",
            "                ev.a = code;\n                ev.mods = (mods & UIKeyModifierShift) ? 1 : 0;\n"
            "                bk_slot_push_event(slot, ev);")


def geometry(kit):
    # The demo fills the page with a photograph, including under
    # the status bar. Give UIKit the correct contrast from launch.
    launch = "    <key>UILaunchScreen</key><dict/>"
    replace(NATIVE / "scripts/build-ios.sh", launch,
            launch + "\n    <key>UIUserInterfaceStyle</key><string>Dark</string>")
    # Same hinge observer and canvas-local origin convention as Folio.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub panel_events: Vec<sidebar.Event> = Vec.new()
    pub unfolded: bool = false
    pub panel_origin: Point = Point.new(0.0, 0.0)""")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", """pub struct UiWindowRuntime {
    panel_area: Rect = Rect.zero()
    panel_capture: bool = false
    panel_blocked: bool = false
    unfolded: bool = false""")
    replace(kit / "src/ui_runtime_events.blood", "    let next = UiFrameInputs.empty()",
            "    let next = UiFrameInputs.empty()\n    next.unfolded = inp.unfolded\n    next.panel_origin = inp.panel_origin")
    for name, host in (("events", "app"), ("ios_run", "host")):
        path = kit / f"src/ui_runtime_{name}.blood"
        marker = "        ui_dev_event(mut rt, ev.kind, ev.a)"
        replace(path, marker, marker + f"\n        if ui_panel_event(mut rt, mut inp, {host}.ctx, ev) {{ continue }}" + """
        if ev.kind == 0x464F4C44u32 {
            rt.panel_capture = false
            inp.panel_events.clear()
            inp.panel_events.push(.Cancel)
            rt.unfolded = ev.a != 0u32
            inp.unfolded = rt.unfolded
            continue
        }""")
        marker = "    inp.clock.now_s = host_wall_clock_seconds()"
        replace(path, marker, marker + f"\n    inp.reduce_motion = ctx_reduce_motion({host}.ctx)\n"
                "    inp.unfolded = rt.unfolded\n    inp.panel_origin = Point.new(rt.panel_area.x, rt.panel_area.y)")
    ios = kit / "ios/private/11_metal_canvas_and_surfaces.inc"
    marker = "    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches"
    replace(ios, marker, (FOLIO / "hinge.inc").read_text() + "\n" + marker)
    # This example's only root is the full-screen photo canvas.
    replace(kit / "src/ui_runtime_ios_render.blood", "hosted_bars_enable_nav_pages(mut hb, true, false)",
            'hosted_bars_enable_nav_pages(mut hb, false, dest.root_page.title == "")')


def controls(kit):
    source = kit / "src"
    env = excerpt((HERE.parent / "color-picker/apple/input.blood").read_text(),
                  "@derive(Copy)\npub struct IrisEnvironment", "/// Divide")
    env = env.replace("Iris", "Panel").replace("iris", "panel")
    (source / "panel_input.blood").write_text("namespace bloodkit\n\n" + env + (SRC / "input.blood").read_text())
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(source / f"{name}.blood", marker, marker + "\n    pub panels: Vec<SidebarPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(source / "ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    replace(source / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub destination: bool = false
    pub chosen: bool = false""")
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
    marker = "    hr.no_scroll_cancel = area.drags"
    replace(canvas, marker, marker + "\n    if area.destination { hr.role = AX_ROLE_RADIO; hr.selected = area.chosen }\n    if area.drags { hr.cursor = CURSOR_RESIZE_EW }")
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")


def metal(kit, panel_optics):
    (kit / "src/panel_surface.blood").write_text("namespace bloodkit\n\n" + (SRC / "surface.blood").read_text())
    shader = kit / "shaders/liquid_glass.metal"
    glass = panel_optics(SHARED["metal_optics"]()) + (HERE.parent / "toast/apple/lens.metal").read_text()
    marker = "fragment float4 uiSurfaceFragment("
    replace(shader, marker, glass + "\n" + marker)
    replace(shader, "    float mode = in.params0.z;", """    float mode = in.params0.z;
    if (mode == 1.0 && in.params4.x == 1.0) {
        UIVertexOut lens = in;
        lens.params1.x = in.params2.z;
        lens.params4.z = in.params2.y;
        lens.params2 = in.params3;
        lens.params3 = float4(0.0);
        return toastPixel(lens, sceneTex, glassMipTex);
    }""")


def stage(packages, target, panel_optics):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Vantage", "dev.bloodkit.vantage", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "vantage"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "sidebar" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "gallery" },' + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    media.mkdir(exist_ok=True)
    for image in [*sorted((HERE / "art").glob("*.jpg")), HERE.parent / "media-transport/art/Pacific.jpg"]:
        shutil.copy2(image, media)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    hardware(kit)
    geometry(kit)
    controls(kit)
    metal(kit, panel_optics)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
