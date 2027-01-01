"""Compose the Glint, Loom and Quill host adapters inside a generated bk new app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-form-settings/native"
LOOM = runpy.run_path(str(HERE.parent / "glass-split-inspector/apple/stage.py"))
QUILL = runpy.run_path(str(HERE.parent / "glass-inputs/apple/stage.py"))
PANELS = LOOM["PANELS"]
replace = PANELS["replace"]
excerpt = PANELS["excerpt"]


def input_hooks(kit):
    source = kit / "src"
    path = source / "panel_input.blood"
    for src in (path, source / "ui_inputs.blood"):
        replace(src, "glasscontrols.Event", "ledgerkit.Event", expected=src.read_text().count("glasscontrols.Event"))
    # Keep UIKit's editing rectangle and the hinge in the same coordinate
    # space. A landscape phone may only have room for one editor at a time.
    replace(path, "pub origin: Point", "pub origin: Point\n    pub keyboard: f32 = 0.0")
    replace(path, "origin: app.inputs.panel_origin", "origin: app.inputs.panel_origin, keyboard: app.inputs.keyboard_h")
    replace(path, "    if !env.unfolded", """    if env.touch && env.keyboard > 0.0 {
        v.height = std.num.min(height, std.num.max(146.0f32, env.screen.y - env.origin.y - env.keyboard - 4.0))
    }
    if !env.unfolded""")
    replace(path, "w: 12.0, h: height", "w: 12.0, h: v.height")
    # Wire native fields into the shared input queue. Do not also expose
    # a canvas button for those fields in the VoiceOver rotor.
    quill = (QUILL["SRC"] / "input.blood").read_text()
    wire = excerpt(quill, "@derive(Eq)\npub struct QuillWire", "@derive(Eq)\npub struct QuillPanel")
    builder = excerpt(quill, "pub fn Page.quill_field", "pub fn CanvasScope.panel_photo")
    builder = builder.replace("editor: quillkit.Editor", "value: str").replace("editor.model.value", "value")
    builder = builder.replace('if editor.model.kind == "area" { UI_CTRL_TEXT_AREA } else { UI_CTRL_TEXT_FIELD }',
                              'UI_CTRL_TEXT_FIELD')
    marker = "@derive(Eq)\npub struct GlintPanel {"
    replace(path, marker, wire + builder + marker + """
    pub fields: Vec<QuillWire>
    pub editors: Vec<quillkit.Field>""")
    marker = "        for t in part.frame.targets.view_of() {"
    replace(path, marker, marker + '\n            if t.role == "search" || t.role == "field" { continue }')
    marker = "    panel_area: Rect = Rect.zero()"
    replace(source / "ui_runtime.blood", marker, marker + "\n    quill_fields: Vec<QuillWire> = Vec.new()")
    marker = "    if ev.kind == EV_KEY_DOWN"
    replace(path, marker, """    if ev.kind == EV_NATIVE_TEXT_FOCUSED {
        for wire in rt.quill_fields.view_of() {
            if fnv1a_u32(wire.key) != ev.a { continue }
            if ev.b != 0u32 { inp.panel_events.push(.Focus(wire.name.clone())) }
            else { inp.panel_events.push(.Blur(wire.name.clone())) }
            break
        }
        return false
    }
""" + marker)


def field_surfaces(kit):
    source = kit / "src"
    path = source / "panel_surface.blood"
    editor = excerpt((QUILL["SRC"] / "surface.blood").read_text(), "priv fn quill_editor", "priv fn ui_draw_panel")
    editor = editor.replace("_ => RET_NEXT", "_ => RET_DEFAULT")
    marker = "priv fn ui_draw_panel(mut rt: UiWindowRuntime, mut ctx: RenderContext, "
    replace(path, marker, editor + marker + "win: u64, ")
    replace(source / "ui_runtime_canvas.blood", "ui_draw_panel(mut rt, mut ctx, cr, part)",
            "ui_draw_panel(mut rt, mut ctx, win, cr, part)")
    marker = "    ctx_pop_decorative(mut ctx)"
    replace(path, marker, marker + """
    rt.quill_fields = part.fields.clone()
    for field in part.editors.view_of() {
        for wire in part.fields.view_of() {
            if field.id != wire.name { continue }
            let off = part.blocked
            for target in f.targets.view_of() {
                if target.id == field.id && target.disabled { off = true }
            }
            quill_editor(mut rt, mut ctx, win, panel_bounds(cr, field.box), field, wire, off)
        }
    }""")


def stage(packages, target, panel_optics, art):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Ledger", "dev.bloodkit.ledger", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "ledger"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "sidebar", "panel", "contextmenu", "segments", "clearsegs", "slider", '
            '"glint", "quill", "loom", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = ", ".join('Dep { name: "' + n + '" }' for n in ("ledgerkit", "summit", "quillkit", "contextmenu", "glasscontrols"))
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
    input_hooks(kit)
    LOOM["keyboard"](kit)
    # Match the web shortcut outside a text editor. Unmodified keys
    # go through the panel, so a native field still receives a literal /.
    replace(kit / "ios/private/20_control_sync_and_events.inc",
            "case UIKeyboardHIDUsageKeyboardF: code = 3; break;",
            "case UIKeyboardHIDUsageKeyboardSlash: code = 44; break;")
    replace(kit / "src/panel_input.blood", '49u32 => "space"', '44u32 => if shift { "" } else { "search" }, 49u32 => "space"')
    QUILL["editors"](kit)
    # An ordinary AppKit form reselects the submitted field. Ledger
    # sends Return to the first result or validation error instead.
    replace(kit / "mac/appkit/canvas/text.inc", "else [self.window makeFirstResponder:e.field]",
            "else if (!e.quillEditor) [self.window makeFirstResponder:e.field]")
    # AppKit matches the first Cmd-Z in the menu bar, even when disabled.
    # While the form advertises Undo, use it in Edit. Removing that
    # shortcut on focus restores the standard field-editor undo action.
    replace(kit / "src/ui_runtime_mac_render.blood", "menu_bar_add_item(act_m, sc.menu_id, title, sc.key, sc.mods)",
            'menu_bar_add_item(if sc.key == "z" { edit_m } else { act_m }, sc.menu_id, title, sc.key, sc.mods)')
    marker = "    item.keyEquivalentModifierMask = mask;\n    [g_pending_submenus[menu_idx] addItem:item];"
    replace(kit / "mac/appkit/services_and_menus.inc", marker, """    NSMenu *menu = g_pending_submenus[menu_idx];
    if ([k isEqualToString:@"z"] && mask == NSEventModifierFlagCommand && menu.itemArray.firstObject.action == @selector(undo:)) {
        item.keyEquivalentModifierMask = mask;
        [menu removeItemAtIndex:0];
        [menu insertItem:item atIndex:0];
        return;
    }
""" + marker)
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
    PANELS["metal"](kit, panel_optics)
    LOOM["surfaces"](kit)
    field_surfaces(kit)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
