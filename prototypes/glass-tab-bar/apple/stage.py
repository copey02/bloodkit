"""Adapt existing glass, keyboard, hinge and accessibility hooks in the generated host."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-tab-bar/native"
LOOM = runpy.run_path(str(HERE.parent / "glass-split-inspector/apple/stage.py"))
PANELS = LOOM["PANELS"]
replace = PANELS["replace"]


def input_hooks(kit):
    source = kit / "src"
    path = source / "panel_input.blood"
    for src in (path, source / "ui_inputs.blood"):
        replace(src, "glasscontrols.Event", "harborkit.Event", expected=src.read_text().count("glasscontrols.Event"))
    replace(path, "pub style: glasscontrols.Style", """pub style: harborkit.Style
    pub dark: bool
    pub lift: f32
    pub shade: f32""")
    replace(path, '123u32 => if rtl { "right" } else { "left" },', '''123u32 => if shift {
            if rtl { "later" } else { "earlier" }
        } else if rtl { "right" } else { "left" },''')
    replace(path, '124u32 => if rtl { "left" } else { "right" },', '''124u32 => if shift {
            if rtl { "earlier" } else { "later" }
        } else if rtl { "left" } else { "right" },''')
    marker = "    if ev.kind == EV_KEY_DOWN"
    replace(path, marker, """    if ev.kind == EV_KEY_DOWN && ev.a == 48u32 && !ctx_is_text_focused(ctx)
        && (ev.mods & (MOD_CTRL | MOD_CMD | MOD_ALT)) == MOD_CTRL {
        rt.panel_capture = false
        inp.panel_events.push(.Key(if (ev.mods & MOD_SHIFT) != 0u32 { "previous" } else { "next" }))
        return true
    }
""" + marker)
    # Match the loading surface to the ink polarity before the first
    # decoded photograph arrives. The caption still has a local vignette.
    replace(path, "path: str, b: contextmenu.Box)", "path: str, b: contextmenu.Box, dark: bool)")
    replace(path, "Color.hex(0x0D1A22u32, 1.0)", "Color.hex(if dark { 0x0D1A22u32 } else { 0xD2EDF3u32 }, 1.0)")
    # This prototype uses only pressable controls. Keep Glint's native
    # accessibility regions, with explicit tab state and no slider nudges.
    code = path.read_text()
    old = PANELS["excerpt"](code, "            let role = match t.role", "            let j = cv.regions.len()")
    replace(path, old, """            let role = if t.role == "tab" { AX_ROLE_TAB } else { AX_ROLE_BUTTON }
            let label = if t.role == "tab" { "${t.label}, tab" } else { t.label.clone() }
            cv.tap_region(name, b.x, b.y, b.w, b.h, label, emit(.Activate(t.id.clone())))
""")
    # AppKit maps AX_ROLE_TAB to a radio button. Supply its check value
    # as well as the selected state that UIKit uses.
    replace(path, "(!ios && role == AX_ROLE_RADIO)", "(!ios && (role == AX_ROLE_RADIO || role == AX_ROLE_TAB))")
    # A modal replaces all of the canvas actions. If VoiceOver was on an
    # action that just disappeared, follow the same ID as keyboard focus.
    ax = kit / "ios/private/21_accessibility_and_swipe_sync.inc"
    marker = "        bk_reconcile_dict(_axById, ids, nil);"
    replace(ax, marker, """        id current = UIAccessibilityIsVoiceOverRunning()
            ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
        if ([current isKindOfClass:BKIOSA11yElement.class]) {
            BKIOSA11yElement *old = current;
            NSNumber *key = @(old.bkNodeId);
            if (_axById[key] == old && ![ids containsObject:key]) {
                __weak BKIOSCanvasView *weakCanvas = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    BKIOSCanvasView *canvas = weakCanvas;
                    if (!canvas.window || !UIAccessibilityIsVoiceOverRunning()) return;
                    id now = UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier);
                    if (now && now != old) return;
                    for (id item in canvas.accessibilityElements) {
                        if (![item isKindOfClass:BKIOSA11yElement.class]) continue;
                        BKIOSA11yElement *el = item;
                        if (!(el.bkFlags & BK_AX_FLAG_FOCUSED)) continue;
                        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, el);
                        break;
                    }
                });
            }
        }
""" + marker)
    # AppKit's otherMouseDown carries the physical button number. The
    # generated canvas forwards only button 2 and leaves right-click alone.
    mac = kit / "mac/appkit/canvas/input_and_drag.inc"
    marker = "- (void)mouseDown:(NSEvent *)event {"
    replace(mac, marker, """- (void)otherMouseDown:(NSEvent *)event {
    if (event.buttonNumber != 2 || _inSheet || self.window.attachedSheet) {
        [super otherMouseDown:event];
        return;
    }
    [self pushMouseEvent:BK_EV_MOUSE_DOWN event:event];
}
""" + marker)
    marker = "        ev.a = (uint32_t)event.clickCount;"
    replace(mac, marker, """        if (event.type == NSEventTypeOtherMouseDown) ev.b = (uint32_t)event.buttonNumber;
""" + marker)
    marker = "    if ev.kind == EV_MOUSE_DOWN && inside {"
    replace(path, marker, """    if ev.kind == EV_MOUSE_DOWN && inside && !ctx.is_ios_platform && ev.b == 2u32 {
        inp.panel_events.push(.Middle(p))
        return true
    }
""" + marker)
    # Leave Command-W for the document while a window owns the workspace.
    replace(source / "ui_runtime_mac_render.blood", 'UI_MENU_CLOSE_WIN, "Close Window", "w", MOD_CMD)',
            'UI_MENU_CLOSE_WIN, "Close Window", "w", MOD_CMD | MOD_SHIFT)')


def commands(kit):
    PANELS["SHEET"]["hardware"](kit)
    private = kit / "ios/private"
    marker = "    _scrollToTopSentinel.isAccessibilityElement = NO;"
    replace(private / "22_root_controller_and_scene.inc", marker,
            marker + "\n    _scrollToTopSentinel.accessibilityElementsHidden = YES;")
    # Forward Shift+Left/Right and Control+[Shift+]Tab only on the canvas.
    # Leave text selection, VoiceOver chords and sheets on UIKit's path.
    keys = private / "20_control_sync_and_events.inc"
    replace(keys, "                case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: code = 51; break;",
            """                case UIKeyboardHIDUsageKeyboardPageUp: code = 116; break;
                case UIKeyboardHIDUsageKeyboardPageDown: code = 121; break;""")
    replace(keys, "        if ((!(mods & UIKeyModifierShift) || keyCode == UIKeyboardHIDUsageKeyboardTab) && "
            "!(mods & (UIKeyModifierAlternate | UIKeyModifierControl | UIKeyModifierCommand)) &&",
            """        BOOL tab = keyCode == UIKeyboardHIDUsageKeyboardTab;
        BOOL horizontal = keyCode == UIKeyboardHIDUsageKeyboardLeftArrow || keyCode == UIKeyboardHIDUsageKeyboardRightArrow;
        if (!(mods & UIKeyModifierAlternate) && (!(mods & UIKeyModifierControl) || tab) &&
            (!hasShift || tab || horizontal) &&""")
    replace(keys, "                ev.mods = (mods & UIKeyModifierShift) ? 1 : 0;",
            """                ev.mods = (hasShift ? BK_MOD_SHIFT : 0) | ((mods & UIKeyModifierControl) ? BK_MOD_CTRL : 0);""")
    # Publish the same declared shortcuts on the canvas responder. On
    # iPhone the app's menu builder alone does not install its key commands.
    menu = private / "16_context_menus_and_keyboard.inc"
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

def surfaces(kit):
    surface = kit / "src/panel_surface.blood"
    replace(surface, "let glass = part.style.finish(opaque)", """let glass = part.style.finish(tabbar.Backdrop { dark: part.dark, opaque }, part.lift)""")
    marker = "    for lens in f.lenses.view_of() {"
    replace(surface, marker, """    if part.shade >= 0.0 && part.shade < cr.h {
        let y = cr.y + part.shade
        let h = std.num.min(123.0f32, cr.h - part.shade)
        // Like the photo, extend the vignette under the iPhone's safe
        // area. Only controls are inset for the camera and home indicator.
        let x = if ctx.is_ios_platform { 0.0f32 } else { cr.x }
        let w = if ctx.is_ios_platform { ctx.viewport.w } else { cr.w }
        let bottom = if ctx.is_ios_platform { ctx.viewport.h } else { cr.y + cr.h }
        let fade = Rect.new(x, y, w, h)
        let tail = Rect.new(x, y + h, w, bottom - y - h)
        ctx_add_gradient(mut ctx, LAYER_GLASS_CHROME, fade, Color.black(0.0), Color.black(0.60),
            0.0, 0.0, 0.0, Color.clear())
        ctx_add_gradient(mut ctx, LAYER_GLASS_CHROME, tail, Color.black(0.60), Color.black(0.48),
            0.0, 0.0, 0.0, Color.clear())
    }
""" + marker)


def stage(packages, target, panel_optics, art):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Harbor", "dev.bloodkit.harbor", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "harbor"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]',
            '"vendor/bloodkit", "panel", "contextmenu", "segments", "clearsegs", "slider", '
            '"glint", "cove", "core", "example"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = ", ".join('Dep { name: "' + n + '" }' for n in ("harborkit", "contactsheet", "tabbar", "contextmenu", "glasscontrols"))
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
    commands(kit)
    PANELS["metal"](kit, panel_optics)
    LOOM["surfaces"](kit)
    surfaces(kit)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
