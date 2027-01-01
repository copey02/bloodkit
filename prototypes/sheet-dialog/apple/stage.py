"""Install Aloft's hooks only in a generated bk new app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/sheet-dialog/native"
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
                   ("DeleteOrBackspace", 51)]))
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
    pub panel_events: Vec<glassmodal.Event> = Vec.new()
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
        replace(source / f"{name}.blood", marker, marker + "\n    pub panels: Vec<ModalPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(source / "ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    replace(source / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub choice: bool = false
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
    marker = "    hr.no_scroll_cancel = area.drags"
    replace(canvas, marker, marker + "\n    hr.focused = area.key_focus\n    if area.choice { hr.role = AX_ROLE_RADIO; hr.selected = area.chosen }")
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")


def accessibility(kit):
    # Carry the modal kind on the canvas group, even when the user is
    # dragging and all of its child buttons are temporarily unavailable.
    canvas = kit / "src/ui_runtime_canvas.blood"
    marker = '    if c.label.len() > 0u64 { ctx_add_hit(mut ctx, HitRegion.new(if c.id.len() > 0u64 { c.id } else { "canvas" }, cr, 10, AX_ROLE_GROUP, c.label)) }'
    replace(canvas, marker, """    if c.panels.len() > 0u64 && !c.panels[0].blocked {
        let f = c.panels[0].frame
        if f.modal != "" {
            let sep = if f.title.ends_with("?") || f.title.ends_with("!") || f.title.ends_with(".") { " " } else { ". " }
            let title = if f.description == "" { f.title.clone() } else { "${f.title}${sep}${f.description}" }
            let hr = HitRegion.new(c.id, panel_bounds(cr, f.layout.body), 10, AX_ROLE_GROUP, title)
            hr.modal_kind = if f.modal == "alert" { 2u32 } else { 1u32 }
            ctx_add_hit(mut ctx, hr)
        }
    } else """ + marker.strip())
    scene = kit / "src/scene.blood"
    marker = "pub struct HitRegion {"
    replace(scene, marker, marker + "\n    pub modal_kind: u32 = 0u32")
    marker = "            | (if r.focused { AX_FLAG_FOCUSED } else { 0u32 })"
    replace(scene, marker, marker + "\n            | (r.modal_kind << 28)", expected=2)

    for mobile in (True, False):
        path = kit / ("ios/private/21_accessibility_and_swipe_sync.inc" if mobile else
                      "mac/appkit/canvas/accessibility_and_overlays.inc")
        count = "_axNodeCount" if mobile else "_axCount"
        action = "accessibilityPerformEscape" if mobile else "accessibilityPerformCancel"
        marker = "- (void)updateA11yNodes:(const BkAxNode *)nodes count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len {"
        methods = (SRC / "modal-access.inc").read_text().replace("AX_NODE_COUNT", count).replace("AX_DISMISS", action)
        replace(path, marker, methods + "\n" + marker + "\n    uint32_t before = [self aloftModalKind];")
        marker = ("        _axStringsLen = 0;\n" if mobile else "") + "    }\n    _axDirty = YES;\n    _axCache = nil;"
        changed = """    uint32_t after = [self aloftModalKind];
    if (before != after) {
"""
        if mobile:
            changed += """        self.accessibilityViewIsModal = after != 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self aloftModalKind] == after && self.window)
                UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, nil);
        });
"""
        else:
            changed += """        self.accessibilitySubrole = after ? NSAccessibilityDialogSubrole : nil;
        NSAccessibilityPostNotification(self, NSAccessibilityLayoutChangedNotification);
"""
        replace(path, marker, marker + "\n" + changed + "    }")


def metal(kit, panel_optics):
    (kit / "src/panel_surface.blood").write_text("namespace bloodkit\n\n" + (SRC / "surface.blood").read_text())
    shader = kit / "shaders/liquid_glass.metal"
    glass = panel_optics(SHARED["metal_optics"]()) + (HERE.parent / "toast/apple/lens.metal").read_text()
    # Relay's lensShadow reaches zero at 32 points. Extend only these
    # quads, so layout and accessibility consumers see the true glass face.
    pad = "    float padPx = isGlass * 1.5 * max(inst.params1.w, 1.0);"
    replace(shader, pad, pad + """
    if (inst.params0.z == 1.0 && inst.params4.x == 1.0) padPx = 32.0 * inst.params1.w;""")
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
        subprocess.run([ROOT / "bin/bk", "new", "Aloft", "dev.bloodkit.aloft", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "aloft"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "floatpanel", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "glassmodal" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "itinerary" },' + deps + ",")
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
    hardware(kit)
    geometry(kit)
    controls(kit)
    accessibility(kit)
    metal(kit, panel_optics)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
