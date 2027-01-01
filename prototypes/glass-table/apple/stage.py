"""Install Cairn's hooks only in a generated bk new app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-table/native"
GLINT = runpy.run_path(str(HERE.parent / "glass-controls/apple/stage.py"))
SHARED = GLINT["SHARED"]
replace = SHARED["replace"]
excerpt = GLINT["excerpt"]


def controls(kit):
    GLINT["geometry"](kit)
    src = kit / "src"
    replace(src / "ui_inputs.blood", "Vec<glasscontrols.Event>", "Vec<cairnkit.Event>")
    replace(src / "ui_runtime.blood", "    panel_area: Rect = Rect.zero()",
            """    panel_area: Rect = Rect.zero()
    panel_targets: Vec<cairnkit.Target> = Vec.new()
    panel_jump: u64 = 0u64
    panel_hover: str = ""
""")
    for name in ("events", "ios_run"):
        replace(src / f"ui_runtime_{name}.blood", "            inp.panel_events.push(.Cancel)\n", "")
    env = excerpt((HERE.parent / "color-picker/apple/input.blood").read_text(),
                  "@derive(Copy)\npub struct IrisEnvironment", "/// Divide")
    env = env.replace("Iris", "Panel").replace("iris", "panel")
    keys = excerpt((HERE.parent / "glass-controls/apple/input.blood").read_text(),
                   "priv fn panel_key", "/// Only intercept")
    (src / "panel_input.blood").write_text("namespace bloodkit\n\n" + env + keys + (SRC / "input.blood").read_text())
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(src / f"{name}.blood", marker, marker + "\n    pub panels: Vec<CairnPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(src / "ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    replace(src / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub table_action: u32 = 0u32
    pub table_content: contextmenu.Box = contextmenu.Box {}
    pub table_viewport: contextmenu.Box = contextmenu.Box {}
    pub table_row: bool = false
    pub checked: bool = false
    pub mixed: bool = false
    pub chosen: bool = false
    pub key_focus: bool = false""")
    canvas = src / "ui_runtime_canvas.blood"
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker, marker + "\n    for part in c.panels.view_of() { ui_draw_panel(mut rt, mut ctx, win, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.panels.len() > 0u64 { LAYER_OVERLAY } else { layer }, cr, part)")
    replace(canvas, "    ctx_add_hit(mut ctx, ui_canvas_region_hit(area, r))", """    let hit = ui_canvas_region_hit(area, r)
    if area.table_content.w > 0.0 {
        // Hit-test the original row inside the scroll port. VoiceOver
        // focuses only its unobscured center, clear of both accessories.
        let port = area.table_viewport
        hit.rect = panel_bounds(cr, area.table_content)
        hit.ax_rect = r
        hit.has_clip = true
        hit.clip_rect = Rect.new(0.0, cr.y + port.y, ctx.viewport.w, port.h)
        if area.table_row {
            hit.press_row = true
            hit.z_order -= 1
        }
    }
    hit.table_action = area.table_action
    hit.focused = area.key_focus
    hit.selected = area.chosen
    if area.checked {
        hit.role = AX_ROLE_CHECKBOX
        if ctx.is_ios_platform {
            hit.selected = false
            hit.value_str = if area.mixed { "Mixed" } else if area.chosen { "Checked" } else { "Unchecked" }
        } else { hit.value_str = if area.mixed { "2" } else if area.chosen { "1" } else { "0" } }
    }
    ctx_add_hit(mut ctx, hit)""")
    for name, start in (("mac", "        // The page of the window itself starts below AppKit"),
                        ("ios", "        // Above it is UIKit's bar")):
        replace(canvas, start, (SRC / f"{name}-scroll.blood").read_text() + start)
    # The canvas has a prominent title. Retain the window's accessible
    # title without repeating dark toolbar text against a dark photograph.
    replace(src / "ui_runtime_mac_render.blood", "mac_toolbar_set_show_title(mut tb, on_top)",
            'mac_toolbar_set_show_title(mut tb, on_top && plan.app_title != "Cairn")')
    replace(kit / "ios/private/18_scroll_tiles_and_bars.inc", "uint32_t wantSB = light ? 2u : 1u;",
            "uint32_t wantSB = _isSubSurface && light ? 2u : 1u;")
    # Native Edit menus validate against the same enabled regions that
    # VoiceOver can activate, including Copy with an offscreen selection.
    # Bits 12 and 13 are private to this generated app's AX records.
    scene = src / "scene.blood"
    replace(scene, "pub struct HitRegion {", "pub struct HitRegion {\n    pub table_action: u32 = 0u32")
    marker = "| (if r.row_below { AX_FLAG_ROW_BELOW } else { 0u32 })"
    replace(scene, marker, marker + " | r.table_action", expected=2)
    menus = kit / "ios/private/16_context_menus_and_keyboard.inc"
    marker = "    uint32_t f = _bkEditRegion.region_id ? _bkEditRegion.flags : 0;"
    replace(menus, marker, marker + """
    if ((a == @selector(copy:) || a == @selector(selectAll:)) && !self.bkRootViewController.presentedViewController) {
        uint32_t bit = a == @selector(copy:) ? (1u << 12) : (1u << 13);
        for (size_t i = 0; i < _axNodeCount; i++) if (_axNodes[i].flags & bit) return YES;
    }""")
    chrome = kit / "mac/appkit/canvas/window_chrome.inc"
    marker = "    if (act == @selector(copy:)) return [self drawnTextFocused]"
    replace(chrome, marker, """    if (act == @selector(copy:) && !_inSheet) {
        for (size_t i = 0; i < _axCount; i++) if (_axNodes[i].flags & (1u << 12)) return YES;
    }
""" + marker)
    ios = kit / "ios/private/20_control_sync_and_events.inc"
    replace(ios, "(!(mods & UIKeyModifierShift) || keyCode == UIKeyboardHIDUsageKeyboardTab) && ", "")
    replace(ios, "                case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: code = 51; break;",
            """                case UIKeyboardHIDUsageKeyboardPageUp: code = 116; break;
                case UIKeyboardHIDUsageKeyboardPageDown: code = 121; break;""")
    # Some keyboard configurations deliver Cmd+A/C directly to the first
    # responder instead of dispatching the system menu. Reuse its command.
    marker = "    // UIKit dispatches the main menu commands."
    replace(ios, marker, """    if (key && !self.bkRootViewController.presentedViewController &&
        (key.modifierFlags & UIKeyModifierCommand) &&
        !(key.modifierFlags & (UIKeyModifierControl | UIKeyModifierAlternate | UIKeyModifierShift)) &&
        (key.keyCode == UIKeyboardHIDUsageKeyboardA || key.keyCode == UIKeyboardHIDUsageKeyboardC) &&
        [self bkInterceptHardwareKeyCode:key.keyCode modifiers:key.modifierFlags]) return;
""" + marker)
    mac = kit / "mac/appkit/canvas/input_and_drag.inc"
    marker = "    // Let macOS IME & responder chain interpret key events unless Cmd chord"
    replace(mac, marker, """    if (event.keyCode == 48 && !(event.modifierFlags &
        (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand))) return;
""" + marker)


def metal(kit, panel_optics):
    # Borrow Vantage's lens and ink, adding a layer argument so rows land
    # *inside* the capture sampled by the header and floating actions.
    source = (HERE.parent / "sidebar-inspector/apple/surface.blood").read_text().split("priv fn ui_draw_panel")[0]
    source = source.replace("sidebar.Ink", "cairnkit.Ink").replace("lift: f32)", "lift: f32, layer: u32)")
    source = source.replace("mark: cairnkit.Ink)", "mark: cairnkit.Ink, layer: u32)")
    source = source.replace("LAYER_GLASS_CHROME", "layer")
    source = GLINT["CLEAR"]["swap"](source, '    } else if mark.kind == "focus" {', """    } else if mark.kind == "stroke" {
        ctx_add_rect(mut ctx, layer, r, Color.clear(), mark.size, 1.3, ink)
    } else if mark.kind == "focus" {""")
    (kit / "src/panel_surface.blood").write_text("namespace bloodkit\n\n" + source + (SRC / "surface.blood").read_text())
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
    graph = kit / "mac/metal/05_frame_graph.inc"
    replace(graph, "    BOOL hasBgVideo = NO;", "    BOOL hasBgVideo = NO;\n    BOOL cairnRows = NO;")
    marker = "        const BkCardInstance *cardPtr = cardBuf ?"
    replace(graph, marker, """        if (uiPtr && hdr->ui_layer_count[1]) {
            const BkUIInstance *card = uiPtr + hdr->ui_layer_offset[1];
            cairnRows = card->params0.z == 1.f && card->params4.x == 1.f;
        }
""" + marker)
    replace(graph, "            for (int l = 0; l <= 2; l++) {\n                bk_encode_layer",
            "            for (int l = 0; l <= (cairnRows ? 0 : 2); l++) {\n                bk_encode_layer")
    marker = "        // Pass 1: Single-Encoder Compute Blur Pyramid"
    replace(graph, marker, (SRC / "rows.inc").read_text() + marker)
    marker = "        eng->sceneCacheValid = YES;"
    replace(graph, marker, "        } // rebuild after the card pass\n" + marker)


def stage(packages, target, panel_optics):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Cairn", "dev.bloodkit.cairn", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "cairn"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "cairnkit" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "trailguide" }, ' + deps + ",")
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
