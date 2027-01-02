"""Stage the native adapter only in a disposable bk new app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-toolbar/native"
LOOM = runpy.run_path(str(HERE.parent / "glass-split-inspector/apple/stage.py"))
QUILL = runpy.run_path(str(HERE.parent / "glass-inputs/apple/stage.py"))
PANELS = LOOM["PANELS"]
replace = PANELS["replace"]
excerpt = PANELS["excerpt"]


LEDGER = runpy.run_path(str(HERE.parent / "glass-form-settings/apple/stage.py"))


def inputs(kit):
    src = kit / "src"
    path = src / "panel_input.blood"
    for target in (path, src / "ui_inputs.blood"):
        replace(target, "ledgerkit.Event", "marinerkit.Event", expected=target.read_text().count("ledgerkit.Event"))
    replace(path, "pub style: glasscontrols.Style", """pub style: marinerkit.Style
    pub appearance: marinerkit.Appearance""")
    replace(src / "ui_inputs.blood", "pub unfolded: bool", """pub solid_glass: bool = false
    pub contrast_glass: bool = false
    pub unfolded: bool""")
    replace(path, "pub touch: bool", """pub solid: bool = false
    pub contrast: bool = false
    pub touch: bool""")
    replace(path, "touch: app.is_ios()", "touch: app.is_ios(), solid: app.inputs.solid_glass, contrast: app.inputs.contrast_glass")
    for suffix, host in (("events", "app"), ("ios_run", "host")):
        marker = f"    inp.reduce_motion = ctx_reduce_motion({host}.ctx)"
        replace(src / f"ui_runtime_{suffix}.blood", marker, marker + f"""
    inp.solid_glass = {host}.ctx.prefs.reduce_transparency != 0u32
    inp.contrast_glass = {host}.ctx.prefs.increase_contrast != 0u32""")
    # Keep the real unified NSToolbar and standard window buttons. A
    # full-size canvas supplies the title and uses the empty titlebar area.
    mac = src / "ui_runtime_mac_render.blood"
    replace(mac, "mac_toolbar_set_show_title(mut tb, on_top)", "mac_toolbar_set_show_title(mut tb, on_top && is_settings_window)")
    code = mac.read_text()
    measure = excerpt(code, "                // The toolbar is laid out later", "                let area = Size.new(lay.content.w")
    replace(mac, measure, "                let top = 0.0f32\n")
    replace(mac, "let top_inset = if tb_lay.content_top_y", "let top_inset = if !is_settings_window { 0.0f32 } else if tb_lay.content_top_y")


def titlebar(kit):
    mac = kit / "mac"
    header = mac / "bloodkit_internal.h"
    marker = "@interface BKWindow : NSWindow"
    replace(header, marker, marker + "\n@property (nonatomic) BOOL marinerCapture;")
    window = mac / "appkit/window_views.inc"
    marker = "@implementation BKWindow"
    replace(window, marker, """@interface BKCanvasView (Mariner)
- (BOOL)marinerControlAt:(NSPoint)point;
@end

""" + marker + "\n" + (SRC / "toolbar.inc").read_text())
    marker = "    if (slot && bk_is_tab(event)) [slot->canvas linkKeyViews];"
    replace(window, marker, """    if (slot && [self marinerRoute:event canvas:slot->canvas]) return;
""" + marker)
    # BloodKit publishes its hit rectangles every frame independently of
    # whether the lazy VoiceOver objects have been requested.
    path = mac / "appkit/canvas/accessibility_and_overlays.inc"
    marker = "- (uint32_t)axBuildCount"
    replace(path, marker, """- (BOOL)marinerControlAt:(NSPoint)point {
    NSPoint p = [self convertPoint:point fromView:nil];
    if (p.y < 0 || p.y >= 52) return NO;
    enum { Button = 1, Radio = 4 }; // BkAxNode.role
    for (size_t i = 0; i < _axCount; ++i) {
        const BkAxNode *n = &_axNodes[i];
        if (n->role != Button && n->role != Radio) continue;
        if (n->flags & BK_AX_FLAG_NATIVE_HOSTED) continue;
        if (NSPointInRect(p, NSMakeRect(n->x, n->y, n->w, n->h))) return YES;
    }
    return NO;
}

""" + marker)


def surfaces(kit):
    src = kit / "src"
    surface = src / "panel_surface.blood"
    # Text and placeholder colors follow the host, including dark mode.
    code = surface.read_text()
    replace(surface, excerpt(code, "    ctx.is_light_mode = false", "    let hint = ctx.palette"), "")
    replace(surface, excerpt(code, "    // Keep just the status", "    rt.panel_area ="), "")
    replace(surface, excerpt(code, "    let opaque = ctx.prefs", "    for lens in f.lenses"), """    let glass = part.style.finish(part.appearance)
    ctx_push_decorative(mut ctx)
""")
    # Keep the measured advance for truncation. A glyph's ink can extend
    # beyond that advance at either end, especially on right-aligned labels.
    replace(surface, "Rect.new(r.x, r.y - 5.0, r.w, r.h + 10.0)",
            "Rect.new(r.x - 2.0, r.y - 5.0, r.w + 4.0, r.h + 10.0)")
    # Symbols have very different intrinsic aspect ratios. Fit the emitted
    # glyph into the shared icon slot without stretching it or clipping ink.
    marker = "        ctx_add_symbol(mut ctx, LAYER_GLASS_CHROME, mark.text,"
    replace(surface, marker, """        let layer = clamp_l(LAYER_GLASS_CHROME)
        let before = ctx.glyph_layers[layer].len()
""" + marker)
    marker = "            mark.size, mark.weight, ink, VIBRANCY_NONE)"
    replace(surface, marker, marker + """
        if ctx.glyph_layers[layer].len() > before {
            let g = ctx.glyph_layers[layer][before].rect
            let limit = mark.size * ctx.scale * 1.08
            let size = fmax_f32(g.z, g.w)
            if size > limit {
                let k = limit / size
                ctx.glyph_layers[layer][before].rect = Vec4 { x: g.x + g.z * (1.0 - k) * 0.5,
                    y: g.y + g.w * (1.0 - k) * 0.5, z: g.z * k, w: g.w * k }
            }
        }""")
    # The wallpaper and sidebar material extend into the same safe-area
    # strips. Keep images, editors and targets in the original safe bounds.
    canvas = src / "ui_runtime_canvas.blood"
    marker = "    if if picture { !wide || !tall }"
    replace(canvas, marker, """    if picture && c.tint is .Custom(_) {
        return mariner_edges(contextmenu.Box { x: c.x, y: c.y, w: c.w, h: c.h }, size, room)
    }
""" + marker)
    replace(canvas, "ui_draw_panel(mut rt, mut ctx, win, cr, part)",
            "ui_draw_panel(mut rt, mut ctx, win, cr, part, if room is .Some(insets) { insets } else { EdgeInsets.zero() })")
    marker = "priv fn ui_draw_panel("
    replace(surface, marker, (SRC / "edges.blood").read_text() + "\n" + marker)
    replace(surface, "cr: Rect, part: GlintPanel)", "cr: Rect, part: GlintPanel, room: EdgeInsets)")
    replace(surface, "glint_surface(mut ctx, panel_bounds(cr, lens.box),", """let r = if lens.kind == "plate" { mariner_bounds(cr, lens.box, room) } else { panel_bounds(cr, lens.box) }
        glint_surface(mut ctx, r,""")
    replace(surface, "for mark in f.ink.view_of() { panel_ink(mut ctx, panel_bounds(cr, mark.box), mark) }", """for mark in f.ink.view_of() {
        let r = if mark.kind == "fill" && mark.box.h >= cr.h - 0.5 {
            mariner_bounds(cr, mark.box, room)
        } else { panel_bounds(cr, mark.box) }
        panel_ink(mut ctx, r, mark)
    }""")
    # A small toolbar group casts a shorter shadow than a floating panel.
    shader = kit / "shaders/liquid_glass.metal"
    replace(shader, "result = lensShadow(q, body.w, p / pixel);",
            "result = lensShadow(q, body.w, p / pixel) * (body.z == 0.0 ? 0.18 : 0.42);")


def stage(packages, target, art):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Mariner", "dev.bloodkit.mariner", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "mariner"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "contextmenu", "segments", "clearsegs", "slider", '
            '"glint", "quill", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = ", ".join('Dep { name: "' + n + '" }' for n in ("marinerkit", "voyage", "quillkit", "contextmenu", "glasscontrols"))
    replace(app / "package.blood", "deps: [", 'deps: [' + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    media.mkdir(exist_ok=True)
    for image in art:
        shutil.copy2(image, media)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    PANELS["geometry"](kit)
    PANELS["controls"](kit)
    LEDGER["input_hooks"](kit)
    inputs(kit)
    titlebar(kit)
    LOOM["keyboard"](kit)
    # Match the web shortcut outside a text editor. Unmodified keys
    # go through the panel, so a native field still receives a literal /.
    replace(kit / "ios/private/20_control_sync_and_events.inc",
            "case UIKeyboardHIDUsageKeyboardF: code = 3; break;",
            "case UIKeyboardHIDUsageKeyboardSlash: code = 44; break;")
    replace(kit / "src/panel_input.blood", '49u32 => "space"', '44u32 => if shift { "" } else { "search" }, 49u32 => "space"')
    QUILL["editors"](kit)
    # Return dismisses the editor. Keep the current filter.
    replace(kit / "mac/appkit/canvas/text.inc", "else [self.window makeFirstResponder:e.field]",
            "else if (!e.quillEditor) [self.window makeFirstResponder:e.field]")
    # Publish the same declared shortcuts on the canvas responder. On
    # iPhone the app's menu builder alone does not install its key commands.
    menu = kit / "ios/private/16_context_menus_and_keyboard.inc"
    replace(menu, "k.wantsPriorityOverSystemBehavior = NO;",
            "k.wantsPriorityOverSystemBehavior = (mods & UIKeyModifierCommand) != 0;")
    marker = "- (void)bkInvokeCommand:(UICommand *)command {"
    replace(menu, marker, """- (NSArray<UIKeyCommand *> *)keyCommands {
    NSMutableArray<UIKeyCommand *> *keys = [NSMutableArray arrayWithArray:[super keyCommands] ?: @[]];
    if (self.bkRootViewController.presentedViewController) return keys;
    for (UIMenu *menu in (_masterCanvas ?: self).bkCommandMenus) {
        for (UIMenuElement *item in menu.children) {
            if (![item isKindOfClass:UIKeyCommand.class]) continue;
            UIKeyCommand *cmd = (UIKeyCommand *)item;
            if (cmd.action != @selector(bkInvokeCommand:) || !(cmd.modifierFlags & UIKeyModifierCommand)) continue;
            if (![self canPerformAction:cmd.action withSender:cmd]) continue;
            [keys addObject:cmd];
        }
    }
    return keys;
}

""" + marker)
    # Once UIKit relinquishes a field, keyboard arrows and Tab belong to
    # the canvas again. Never displace another editor or a presented sheet.
    marker = "    BKIOSHostedTextField *hf = (BKIOSHostedTextField *)textField;"
    path = kit / "ios/private/19_text_editing_and_focus.inc"
    marker = "- (void)textFieldDidEndEditing:(UITextField *)textField {" + """
    if (![textField isKindOfClass:[BKIOSHostedTextField class]]) return;
""" + marker
    replace(path, marker, marker + """
    if (hf.quillEditor) {
        BKIOSCanvasView *canvas = _masterCanvas ?: self;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (canvas.window && !canvas.pendingFocusFieldId && !canvas.bkRootViewController.presentedViewController &&
                ![canvas hasEditingResponder]) [canvas becomeFirstResponder];
        });
    }""")
    PANELS["metal"](kit)
    LOOM["surfaces"](kit)
    LEDGER["field_surfaces"](kit)
    surfaces(kit)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
