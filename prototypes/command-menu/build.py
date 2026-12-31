#!/usr/bin/env python3
"""Run the same menu against the real composer on Apple platforms and the web."""
import argparse
from base64 import b64encode
import importlib.util
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
COMPOSER = HERE.parent / "composer"
OUT = ROOT / "build/command"
NATIVE = OUT / "native"


def run(*args, cwd=HERE):
    subprocess.run(args, cwd=cwd, check=True)


def composer():
    spec = importlib.util.spec_from_file_location("composer", COMPOSER / "build.py")
    host = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(host)
    host.ROOT = ROOT
    host.OUT = OUT / "host"
    host.NATIVE = NATIVE
    host.OUT.mkdir(parents=True, exist_ok=True)
    return host


def web():
    host = composer()
    host.web()
    wasm = OUT / "menu.wasm"
    run("blood", "build", "command_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    web = HERE / "web"
    script = "\n".join((web / path).read_text() for path in ("bridge.js", "icons.js", "panel.js", "demo.js"))
    script = script.replace("MENUBYTES", b64encode(wasm.read_bytes()).decode("ascii"))
    for old, new in [("Composer.html", "CommandMenu.html"), ("Inline.html", "Inline.html")]:
        output = OUT / new
        shutil.copyfile(host.OUT / old, output)
        # The harness now switches menu examples. Keep the Pi Desk layout under every example.
        host.replace(output, "touch,line,mode,", "touch,line,0,")
        host.replace(output, "BloodKit · Composer", "BloodKit · Command Menu")
        for a, b in (("Pi Desk", "Models"), ("Pill", "Palette"), ("Adaptive", "Context")):
            host.replace(output, ">" + a + "</button>", ">" + b + "</button>")
        host.replace(output, "Replay growth (R)", "Replay menu (R)", expected=2)
        host.replace(output, "</style>", (web / "menu.css").read_text() + "\n</style>")
        host.replace(output, "</main>", (web / "menu.html").read_text() + "\n</main>")
        host.replace(output, "</body>", "<script>\n" + script + "\n</script></body>")
        print(output, flush=True)


def apple():
    # Keep the stock app, native editing, queue, file drop and Quick Look paths of the composer.
    # Only this disposable copy gets an AppKit menu surface. UIKit hosts it in an ordinary sheet.
    host = composer()
    host.apple("dev.bloodkit.commandmenu")
    patch = host.replace
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "composer"
    src = HERE / "apple"
    for folder, name in [("core", "commands"), ("example", "menudemo")]:
        shutil.copytree(HERE / folder, NATIVE / name, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(".blood", "build"))
    patch(NATIVE / "workspace.blood", '"core"]', '"core", "commands", "menudemo"]')
    patch(app / "package.blood", "deps: [", 'deps: [Dep { name: "commands" }, Dep { name: "menudemo" }, ')
    patch(kit / "package.blood", 'deps: [', 'deps: [Dep { name: "commands" }, ')
    for name in ("menu", "sheet", "menu_tests"):
        shutil.copy2(src / (name + ".blood"), app / "src")
    shutil.copy2(src / "panel.blood", kit / "src/command_panel.blood")

    state = app / "src/state.blood"
    patch(state, 'pub struct Win {', 'pub struct Win {\n    pub picker: Picker = Picker {}')
    patch(state, 'pub enum Msg {', 'pub enum Msg {\n    Open(str, bool), Navigate(commands.Event),')
    patch(state, '    if scene == "pill"', '    menu_scene(mut win, scene)\n    if scene == "pill"')
    patch(state, '    match msg {', '''    match msg {
        .Open(page, touch) => open_menu(data, mut win, page, touch, mut fx),
        .Navigate(event) => navigate(mut data, mut win, move event, mut fx),''')
    patch(state, '.Reset => {', '.Reset => { win.picker.style = commands.Style.standard();')
    draw = app / "src/draw.blood"
    patch(draw, '    app.title("Composer")', '''    app.title("Command Menu")
    // bk-lint: allow draw-scan (the sheet draws one Metal row per visible command)
    menu_controls(mut win, mut app)''')
    patch(draw, '    let label = if win.layout is .Desk { "Pi Desk"', '    let label = if win.layout is .Desk { "Commands"')
    patch(draw, '        p.toolbar_menu("layout", "Composer layout", "rectangle.3.group") { m =>',
          '''        p.toolbar_button("commands", "Search commands", "command", .Plain, .Open("palette", touch))
        p.toolbar_button("context", "Image actions", "ellipsis.circle", .Plain, .Open("context", touch))
        p.toolbar_menu("layout", "Composer layout", "rectangle.3.group") { m =>''')
    patch(draw, '            c.composer("draft", .Action(.Send)) { b =>',
          '''            if !touch && win.picker.state.visible() {
                c.command_menu(win.picker.state.view, win.picker.root, win.picker.style, win.picker.anchor) { event => .Navigate(event.clone()) }
            }
            c.composer("draft", .Action(.Send)) { b =>''')
    patch(draw, '''                b.menu("agent", "", draft.agent) { m =>
                    for name in agents { m.option(name, name == draft.agent, .Agent(name.clone())) }
                }
                if win.effort {
                    b.menu("effort", "", draft.effort) { m =>
                        for level in levels { m.option(level, level == draft.effort, .Effort(level.clone())) }
                    }
                }''', '''                b.button("agent", "", draft.agent, .Open("models", touch))
                if win.effort { b.button("effort", "", draft.effort, .Open("effort", touch)) }''')
    # The plus button reaches the same picker when a narrow layout hides its trigger.
    patch(draw, '''                let agents = ["Opus 5.6", "Sonnet 5.6", "GPT-6.3", "Auto"]
                let levels = ["Low", "Medium", "High", "Extra high"]
''', '')
    patch(draw, '''                    for name in agents { m.submenu_option("Model", name, name == draft.agent, .Agent(name.clone())) }
                    if win.effort {
                        for level in levels { m.submenu_option("Effort", level, level == draft.effort, .Effort(level.clone())) }
                    }''',
          '''                    m.option("Switch model", false, .Open("models", touch))
                    if win.effort { m.option("Reasoning effort", false, .Open("effort", touch)) }''')
    patch(draw, '                f.section("Surface") { s =>',
          '''                menu_settings(mut win.picker.style, touch, mut f)
                f.section("Composer") { s =>''')
    patch(kit / "src/ui_chat.blood", 'pub struct UiChatPlan {',
          'pub struct UiChatPlan {\n    pub commands_panel: Option<CommandPanel> = .None')
    patch(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {",
          'pub struct UiFrameInputs {\n    pub command_point: Option<Point> = .None\n    pub command_hover: str = ""')
    patch(kit / "src/ui_runtime_events.blood", '            let act = app_route_event(mut app, ev)',
          '''            let act = app_route_event(mut app, ev)
            if ev.kind == EV_MOUSE_MOVE && app.ctx.hovered_id.starts_with("cmd-row-") {
                inp.command_hover = app.ctx.hovered_id.clone()
            }''')
    patch(kit / "src/ui_runtime_events.blood", '            } else if act.kind == ACTION_RIGHT_CLICK && ui_rich_context_menu',
          '''            } else if act.kind == ACTION_RIGHT_CLICK && act.id == "cmd-art" {
                inp.command_point = .Some(act.pt)
                app.needs_redraw = true
            } else if act.kind == ACTION_RIGHT_CLICK && ui_rich_context_menu''')
    patch(kit / "src/ui_runtime_ios_run.blood", '        if ui_rich_event_ios(mut rt, host.ctx, host.win.handle, ev) { continue }',
          '''        if ev.kind == EV_RIGHT_MOUSE_DOWN && ctx_hit_test_event(host.ctx, ev) is .Some(hit) && hit.id == "cmd-art" {
            inp.command_point = .Some(Point.new(ev.x, ev.y))
            continue
        }
        if ui_rich_event_ios(mut rt, host.ctx, host.win.handle, ev) { continue }''')
    gestures = kit / "ios/private/13_canvas_lifecycle_and_layout.inc"
    patch(gestures, "- (void)addTextSelectPress {", (src / "hold.inc").read_text() + '''
- (void)addTextSelectPress {
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(cmdHeld:)];
    hold.name = @"cmd-hold";
    hold.delegate = self;
    [self addGestureRecognizer:hold];''')
    patch(gestures, "- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {",
          '''- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {
    if ([gr.name isEqualToString:@"cmd-hold"]) return [self cmdCanOpenAt:[gr locationInView:self]];''')
    patch(kit / "src/ui_runtime_ios_render.blood", "    cfg.a11y_label = c.label.clone()\n    cfg.secure = c.secure",
          '''    cfg.a11y_label = c.label.clone()
    if ui_key_id(c.id) == "cmd-search" {
        cfg.autocap = AUTOCAP_NONE
        cfg.autocorrect = AUTOCORRECT_NO
        cfg.return_key = RET_SEARCH
        cfg.placeholder_color = if ctx.is_light_mode { Color.black(0.62) } else { Color.white(0.75) }
    }
    cfg.secure = c.secure''')
    patch(kit / "ios/private/19_text_editing_and_focus.inc", "                tf.returnKeyType = retType;",
          '''                tf.returnKeyType = retType;
                if (retType == UIReturnKeySearch && !tf.leftView) {
                    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
                    UIView *inset = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 39, 38)];
                    [inset.widthAnchor constraintEqualToConstant:39].active = YES;
                    [inset.heightAnchor constraintEqualToConstant:38].active = YES;
                    icon.frame = CGRectMake(3, 0, 36, 38);
                    icon.contentMode = UIViewContentModeCenter;
                    icon.tintColor = UIColor.secondaryLabelColor;
                    [inset addSubview:icon];
                    tf.leftView = inset;
                    tf.leftViewMode = UITextFieldViewModeAlways;
                    tf.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
                        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
                            ? [UIColor.whiteColor colorWithAlphaComponent:0.11] : [UIColor.blackColor colorWithAlphaComponent:0.055];
                    }];
                    tf.layer.cornerRadius = 24;
                    tf.layer.cornerCurve = kCACornerCurveContinuous;
                }''')
    patch(kit / "src/ui_runtime_ios_render.blood", "    if si == 0u64 && ui_is_header(sections[0]) { return ui_ios_header_gap(flush) }",
          '''    if si == 0u64 && sections[0].controls.len() > 0u64 {
        let first = ui_key_id(sections[0].controls[0].id)
        if first == "cmd-search" || first == "cmd-rows" { return 6.0 }
    }
    if si == 0u64 && ui_is_header(sections[0]) { return ui_ios_header_gap(flush) }''')
    patch(kit / "ios/private/27_hosted_ui_exports.inc", "        svc.bkFormHeaderConfirmItem.enabled = en;",
          '''        svc.bkFormHeaderConfirmItem.enabled = en;
        if ([symStr isEqualToString:@"chevron.backward"]) {
            svc.bkFormHeaderConfirmItem.style = UIBarButtonItemStylePlain;
            svc.navigationItem.rightBarButtonItem = nil;
            svc.navigationItem.leftBarButtonItem = svc.bkFormHeaderConfirmItem;
            svc.navigationItem.rightBarButtonItem = svc.bkFormHeaderCloseItem;
        } else if ([svc.bkFormHeaderConfirmSym isEqualToString:@"chevron.backward"]) {
            svc.navigationItem.leftBarButtonItem = svc.bkFormHeaderCloseItem;
        }''')
    patch(kit / "src/ui_runtime_chat.blood", "priv struct UiChatRt {",
          '''priv struct UiChatRt {
    command_page: str = ""
    command_active: str = ""
    command_start: f64 = 0.0''')
    surface = kit / "src/composer_surface.blood"
    patch(surface, '        ui_chat_tool(mut rt, mut ctx, win, layer, k, b, fields, tool, composer_rect(card, box))',
          '''        if name == "agent" || name == "effort" {
            ui_chat_button(mut ctx, layer, k, tool.button, composer_rect(card, box), UI_CHAT_PLAIN, true)
        } else { ui_chat_tool(mut rt, mut ctx, win, layer, k, b, fields, tool, composer_rect(card, box)) }''')
    patch(surface, '    card.y\n}', '''    command_overlay(mut rt, mut ctx, win, k, chat, fields, si, card, f, bottom - room, opts.artwork)
    card.y
}''')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["web", "test", "apple", "mac", "ios"])
    target = parser.parse_args().target
    OUT.mkdir(parents=True, exist_ok=True)
    if target in ("apple", "mac", "ios"):
        apple()
        if target == "mac":
            run("./bin/bk", "build", "mac", cwd=NATIVE)
        elif target == "ios":
            run("./bin/bk", "build", "ios", "--framework", "QuickLook", "--resource", NATIVE / "Headlands.jpg", cwd=NATIVE)
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
        run("blood", "test", "example")
    web()
    if target == "test":
        run("node", "tests/wasm.cjs")


if __name__ == "__main__":
    main()
