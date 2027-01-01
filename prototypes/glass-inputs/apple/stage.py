"""Install Quill's hooks only in a generated bk new app."""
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
NATIVE = ROOT / "build/glass-inputs/native"
GLINT = runpy.run_path(str(HERE.parent / "glass-controls/apple/stage.py"))
SHARED = GLINT["SHARED"]
replace = SHARED["replace"]
excerpt = GLINT["excerpt"]


def controls(kit):
    GLINT["geometry"](kit)
    source = kit / "src"
    replace(source / "ui_inputs.blood", "Vec<glasscontrols.Event>", "Vec<quillkit.Event>")
    replace(source / "ui_runtime.blood", "    panel_area: Rect = Rect.zero()",
            """    panel_area: Rect = Rect.zero()
    quill_fields: Vec<QuillWire> = Vec.new()
    quill_hit: quillkit.Frame = quillkit.Frame {}
    quill_pad: str = ""
""")
    for name in ("events", "ios_run"):
        replace(source / f"ui_runtime_{name}.blood", "            inp.panel_events.push(.Cancel)\n", "")
    env = excerpt((HERE.parent / "color-picker/apple/input.blood").read_text(),
                  "@derive(Copy)\npub struct IrisEnvironment", "/// Divide")
    env = env.replace("Iris", "Panel").replace("iris", "panel")
    env = env.replace("pub origin: Point", "pub origin: Point\n    pub keyboard: f32 = 0.0")
    env = env.replace("origin: app.inputs.panel_origin", "origin: app.inputs.panel_origin, keyboard: app.inputs.keyboard_h")
    env = env.replace("    if !env.unfolded", """    if env.touch && env.keyboard > 0.0 {
        v.height = std.num.min(height, std.num.max(146.0f32, env.screen.y - env.origin.y - env.keyboard - 4.0))
    }
    if !env.unfolded""")
    keys = excerpt((HERE.parent / "glass-controls/apple/input.blood").read_text(),
                   "priv fn panel_key", "/// Only intercept")
    (source / "panel_input.blood").write_text("namespace bloodkit\n\n" + env + keys + (SRC / "input.blood").read_text())
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(source / f"{name}.blood", marker, marker + "\n    pub panels: Vec<QuillPanel> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(source / "ui_canvas.blood", marker, marker + "\n    c.panels = std.mem.take(mut cv.panels)")
    replace(source / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub chosen: bool = false
    pub key_focus: bool = false""")
    canvas = source / "ui_runtime_canvas.blood"
    marker = "    ctx_add_rect_over_images(mut ctx, layer, r, ctx.palette.surface_subtle, radius)"
    replace(canvas, marker, """    if c.tint is .Custom(backing) {
        ctx_add_rect_over_images(mut ctx, layer, r, backing, radius)
        return
    }
""" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker, marker + "\n    for part in c.panels.view_of() { ui_draw_panel(mut rt, mut ctx, win, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.panels.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")
    replace(canvas, "    ctx_add_hit(mut ctx, ui_canvas_region_hit(area, r))", """    let hit = ui_canvas_region_hit(area, r)
    hit.selected = area.chosen
    hit.focused = area.key_focus
    ctx_add_hit(mut ctx, hit)""")
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")
    # Align the portrait artwork to the top, as on the web.
    replace(source / "scene.blood", "            v0 = pad\n            v1 = 1.0 - pad",
            "            v0 = if tex_h > tex_w { 0.0 } else { pad }\n            v1 = v0 + keep")
    replace(kit / "ios/private/18_scroll_tiles_and_bars.inc", "uint32_t wantSB = light ? 2u : 1u;",
            "uint32_t wantSB = _isSubSurface && light ? 2u : 1u;")
    editors(kit)


def editors(kit):
    source = kit / "src"
    marker = "priv fn ui_page_field_key(page: UiPagePlan, id: str) -> str {"
    replace(source / "ui_runtime_shared.blood", marker, marker + """
    for section in page.form_sections {
        for c in section.controls {
            for p in c.panels {
                if p.blocked { continue }
                for wire in p.fields { if wire.name == id { return wire.key.clone() } }
            }
        }
    }""")
    marker = 'else if ev.a == IME_CMD_TAB { "tab" } else { "escape" }'
    replace(source / "ui_runtime_events.blood", marker, """else if ev.a == IME_CMD_BACKTAB { "backtab" }
        else if ev.a == IME_CMD_LEFT { "left" } else if ev.a == IME_CMD_RIGHT { "right" }
        else if ev.a == IME_CMD_LINE_START { "home" } else if ev.a == IME_CMD_LINE_END { "end" }
        else if ev.a == IME_CMD_DELETE_BACKWARD { "backspace" } else if ev.a == IME_CMD_DELETE_FORWARD { "delete" }
        """ + marker)
    replace(source / "ui_plan.blood", "if c.kind != UI_CTRL_TEXT_AREA { return escapes }",
            "if c.kind != UI_CTRL_TEXT_AREA { return if o.lists { NTF_LISTS | NTF_DOCKED } else { escapes } }")
    mac = source / "ui_runtime_mac_render.blood"
    replace(mac, "if area && opts.font_size > 4.0", "if (area || opts.docked) && opts.font_size > 4.0")
    replace(mac, "if area { opts.return_key }", "if area || opts.docked { opts.return_key }")
    replace(mac, "let fr = if area { r } else { Rect.new(r.x - 2.0,",
            """let fr = if area { r } else if opts.docked {
        Rect.new(r.x - 2.0, r.y + (r.h - font_pt * 1.24) * 0.5, r.w + 4.0, font_pt * 1.45)
    } else { Rect.new(r.x - 2.0,""")
    replace(mac, "if area { TEXT_ALIGN_LEADING }", "if area || opts.docked { TEXT_ALIGN_LEADING }")
    ios = source / "ui_runtime_ios_render.blood"
    replace(ios, "if c.kind == UI_CTRL_TEXT_AREA {\n        if opts.font_size", """if opts.docked { cfg.clear_button = CLEAR_NEVER }
    if c.kind == UI_CTRL_TEXT_AREA || opts.docked {
        if opts.font_size""")
    replace(ios, "    let extra = ui_text_option_flags(c)", """    let extra = ui_text_option_flags(c)
        | (if opts.docked { NTF_DOCKED } else { 0u32 })""")
    native_commands(kit)


def native_commands(kit):
    mac = kit / "mac/appkit/canvas/text.inc"
    views = kit / "mac/appkit/hosted_views.inc"
    marker = "@interface BKMacHostedTextEntry : BKMacHostedEntry"
    replace(views, marker, marker + """
@property (nonatomic, assign) BOOL quillEditor;
@property (nonatomic, assign) uint32_t quillReturn;""")
    # A single-line field editor converts pasted newlines into spaces
    # before the delegate receives them. Keep scrolling and let Blood
    # split the original text instead. Return still submits the tag.
    replace(mac, "                tf.usesSingleLineMode = YES;", """                BOOL tags = (f->flags & BK_NTF_LISTS) && f->return_key_type == 9u;
                tf.usesSingleLineMode = !tags;
                if (tags) tf.cell.wraps = NO;""")
    marker = "        entry.lists = (f->flags & BK_NTF_LISTS) != 0u;"
    replace(mac, marker, marker + """
        entry.quillEditor = (f->flags & BK_NTF_DOCKED) != 0u;
        entry.quillReturn = f->return_key_type;
        if (entry.quillEditor) entry.field.focusRingType = NSFocusRingTypeNone;""")
    marker = "- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {"
    replace(mac, marker, (SRC / "commands.inc").read_text() + "\n" + marker)
    for marker in ("    if ([textView isKindOfClass:[NSTextView class]] && textView.hasMarkedText) return NO;",
                   "    if (!e || !e.textView) return NO;"):
        replace(mac, marker, marker + "\n    if ([self quillSelector:commandSelector entry:e editor:textView]) return YES;")
    marker = "            if (![entry.keyView.accessibilityLabel isEqualToString:lbl]) entry.keyView.accessibilityLabel = lbl;"
    replace(mac, marker, marker + """
            if (entry.quillEditor && ![entry.keyView.accessibilityTitle isEqualToString:lbl])
                entry.keyView.accessibilityTitle = lbl;
            if (entry.quillEditor && entry.field && ![entry.field.cell.accessibilityLabel isEqualToString:lbl])
                entry.field.cell.accessibilityLabel = lbl;""")
    # A canvas Tab is already in the Blood event queue. Letting AppKit
    # interpret it again would also move its independent key-view loop.
    key = kit / "mac/appkit/canvas/input_and_drag.inc"
    marker = "    // Let macOS IME & responder chain interpret key events unless Cmd chord"
    replace(key, marker, """    if (event.keyCode == 48 && !(event.modifierFlags &
        (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl))) {
        [self requestDisplayLinkWake:YES];
        return;
    }

""" + marker)
    ios = kit / "ios/private/02_text_inputs_and_controls.inc"
    for name, base in (("Field", "UITextField"), ("View", "UITextView")):
        marker = f"@interface BKIOSHostedText{name} : {base}"
        replace(ios, marker, marker + "\n@property (nonatomic, assign) BOOL quillEditor;")
    commands = (SRC / "keyboard.inc").read_text()
    marker = "@implementation BKIOSHostedTextField"
    replace(ios, marker, marker + "\n" + commands + "\n" + (SRC / "single.inc").read_text())
    marker = "- (void)bkListKeyCommand:(UIKeyCommand *)command {"
    replace(ios, marker, commands + "\n" + marker)
    marker = "    if (!_bkLists || self.markedTextRange) return own;"
    replace(ios, marker, "    if (self.quillEditor) return [self quillCommands:own];\n" + marker)
    marker = "        entry.textField.bkEscapes = entry.textView.bkEscapes = (f->flags & BK_NTF_ESCAPES) != 0u;"
    replace(kit / "ios/private/19_text_editing_and_focus.inc", marker, marker + """
        entry.textField.quillEditor = entry.textView.quillEditor = (f->flags & BK_NTF_DOCKED) != 0u;""")


def focus_optics():
    # Relay's restricted WGSL subset uses only value arguments, local
    # bindings and vector arithmetic. Translate those spellings for MSL.
    def signature(match):
        name, args, result = match.groups()
        params = ", ".join(" ".join(reversed(arg.strip().split(":"))) for arg in args.split(","))
        return f"static {result} {name}({params}) {{"

    source = (HERE / "glass/focus.wgsl").read_text()
    source = re.sub(r"^fn (\w+)\(([^)]*)\) -> (\w+) \{", signature, source, flags=re.M)
    source = re.sub(r"\bvec([234])f\b", r"float\1", source)
    return re.sub(r"\b(let|var)\b", "auto", source.replace("f32", "float"))


def metal(kit, panel_optics):
    source = (HERE.parent / "sidebar-inspector/apple/surface.blood").read_text().split("priv fn ui_draw_panel")[0]
    source = source.replace("sidebar.Ink", "quillkit.Ink").replace("lift: f32)", "lift: f32, focus: Color)")
    source = source.replace("fill_color_bottom: no_grad()", "fill_color_bottom: color_to_vec4(focus)")
    (kit / "src/panel_surface.blood").write_text("namespace bloodkit\n\n" + source + (SRC / "surface.blood").read_text())
    shader = kit / "shaders/liquid_glass.metal"
    glass = panel_optics(SHARED["metal_optics"]()) + focus_optics() + (HERE.parent / "toast/apple/lens.metal").read_text()
    glass = GLINT["CLEAR"]["swap"](glass, "        result = mix(result,", """
        rgb = quillRim(rgb, max(0.0, -q.x), in.fillColorBottom, pixel);
        result = mix(result,""")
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
        subprocess.run([ROOT / "bin/bk", "new", "Quill", "dev.bloodkit.quill", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "quill"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "quillkit" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "fieldnotes" }, ' + deps + ",")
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
