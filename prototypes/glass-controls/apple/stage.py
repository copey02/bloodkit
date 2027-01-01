"""Install Glint's hooks only in a generated bk new app."""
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
NATIVE = ROOT / "build/glass-controls/native"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
SHARED = CLEAR["SHARED"]
FOLIO = HERE.parent / "context-menu/apple"
replace = SHARED["replace"]
excerpt = CLEAR["excerpt"]


SHEET = runpy.run_path(str(HERE.parent / "sheet-dialog/apple/stage.py"))


def geometry(kit):
    # Same hinge observer and canvas-local origin convention as Folio.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub panel_events: Vec<glasscontrols.Event> = Vec.new()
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
    # The canvas has no text input to take focus on launch. Without a
    # first responder UIKit never sends the first Tab to pressesBegan.
    controller = kit / "ios/private/22_root_controller_and_scene.inc"
    marker = "        [self watchWindowUnderCover:self.view.window];"
    replace(controller, marker, marker + """
        if (!self.presentedViewController && ![_canvasView hasEditingResponder]) {
            [_canvasView becomeFirstResponder];
        }""")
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
        replace(source / f"{name}.blood", marker, marker + "\n    pub panels: Vec<GlintPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(source / "ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    replace(source / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub glint_role: u32 = 0u32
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
    replace(canvas, "    ctx_add_hit(mut ctx, ui_canvas_region_hit(area, r))", """    let hit = ui_canvas_region_hit(area, r)
    ui_panel_traits(mut hit, area, ctx.is_ios_platform)
    ctx_add_hit(mut ctx, hit)""")
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")

    # VoiceOver reads accessibilityValue before the nudge callback
    # returns. Apply it in Blood, then refresh UIKit's lazy elements so
    # the focused slider already holds the new formatted value.
    elements = kit / "ios/private/01_imports_scroll_log_and_slots.inc"
    marker = "@interface BKIOSCanvasView (AxScroll)"
    replace(elements, marker, marker + "\n- (void)runBloodTick:(double)now;")
    for direction in ("INCREMENT", "DECREMENT"):
        marker = f"""    ev.kind = BK_EV_AX_{direction};
    ev.a = self.bkNodeId;
    bk_slot_push_event(slot, ev);
    [owner requestDisplayLinkWake:YES];"""
        replace(elements, marker, marker + """
    if (NSThread.isMainThread) {
        [slot->canvas runBloodTick:CACurrentMediaTime()];
        (void)owner.accessibilityElements;
    }""")

    # A spoken increment is one tick (or one percent for a continuous
    # rail). Preserve the direction through the canvas event as Iris does.
    replace(kit / "src/ui_canvas.blood", "pub struct UiCanvasDragEv {",
            "pub struct UiCanvasDragEv {\n    pub nudge: i32 = 0i32")
    replace(canvas, "priv struct UiCanvasSpot {", "priv struct UiCanvasSpot {\n    glint_slider: bool = false")
    replace(canvas, "mirrored: ctx_is_rtl(ctx), at: area.at",
            "mirrored: ctx_is_rtl(ctx), at: area.at, glint_slider: area.glint_role == AX_ROLE_SLIDER")
    replace(canvas, "    let to = fmin_f32(fmax_f32(spot.at", """    if spot.glint_slider {
        at.drags.push(UiCanvasDragEv { id: spot.id.clone(), phase: .Ended, x: spot.at, y: 0.5,
            nudge: if forward { 1i32 } else { -1i32 } })
        presses.push(move at)
        return
    }
    let to = fmin_f32(fmax_f32(spot.at""")
    replace(canvas, "if !area.drags { hr.cursor", "if !area.drags || area.glint_role == AX_ROLE_SLIDER { hr.cursor")


def drop_optics():
    # Relay's restricted WGSL subset uses only value arguments, local
    # bindings and vector arithmetic. Translate those spellings for MSL.
    def signature(match):
        name, args, result = match.groups()
        params = ", ".join(" ".join(reversed(arg.strip().split(":"))) for arg in args.split(","))
        return f"static {result} {name}({params}) {{"

    source = (HERE / "glass/drop.wgsl").read_text()
    source = re.sub(r"^fn (\w+)\(([^)]*)\) -> (\w+) \{", signature, source, flags=re.M)
    source = re.sub(r"\bvec([234])f\b", r"float\1", source)
    return re.sub(r"\b(let|var)\b", "auto", source.replace("f32", "float"))


def metal(kit, panel_optics):
    (kit / "src/panel_surface.blood").write_text("namespace bloodkit\n\n" + (SRC / "surface.blood").read_text())
    shader = kit / "shaders/liquid_glass.metal"
    optics = panel_optics(SHARED["metal_optics"]()) + drop_optics()
    sample = (HERE.parent / "toast/apple/lens.metal").read_text().split("static float4 toastPixel")[0]
    glass = optics + sample + (SRC / "glint.metal").read_text()
    pad = "    float padPx = isGlass * 1.5 * max(inst.params1.w, 1.0);"
    replace(shader, pad, pad + """
    if (inst.params0.z == 1.0 && inst.params4.x == 23.0)
        padPx = inst.params1.x >= 4.0 ? 0.0 : 32.0 * inst.params1.w;""")
    marker = "fragment float4 uiSurfaceFragment("
    replace(shader, marker, glass + "\n" + marker)
    mode = "    float mode = in.params0.z;"
    replace(shader, mode, mode + """
    if (mode == 1.0 && in.params4.x == 23.0)
        return glintPixel(in, sceneTex, glassMipTex);""")


def stage(packages, target, panel_optics):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Glint", "dev.bloodkit.glint", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "glint"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "segments", "clearsegs", "slider", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "glasscontrols" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "seaglass" },' + deps + ",")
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
    SHEET["hardware"](kit)
    path = kit / "ios/private/20_control_sync_and_events.inc"
    entry = "                case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: code = 51; break;"
    replace(path, entry, """                case UIKeyboardHIDUsageKeyboardPageUp: code = 116; break;
                case UIKeyboardHIDUsageKeyboardPageDown: code = 121; break;""")
    geometry(kit)
    controls(kit)
    metal(kit, panel_optics)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
