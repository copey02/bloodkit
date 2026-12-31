#!/usr/bin/env python3
"""Assemble the standalone browser file and a disposable native BloodKit app."""
import argparse
from base64 import b64encode
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/composer"
NATIVE = OUT / "native"


def run(*args, cwd=HERE, quiet=False):
    result = subprocess.run(args, cwd=cwd, stdout=subprocess.PIPE if quiet else None, text=True)
    if result.returncode and result.stdout:
        print(result.stdout)
    result.check_returncode()


def web():
    wasm = OUT / "compose.wasm"
    run("blood", "build", "compose_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", wasm)
    src = HERE / "web"
    html = (src / "index.html").read_text()
    parts = {"STYLE": ["picker.css", "style.css"], "BRIDGE": ["bridge.js"],
             "GPU": ["gpu.js"], "WGSL": ["glass.wgsl"], "PLAYGROUND": ["playground.js"]}
    for key, files in parts.items():
        html = html.replace("/*" + key + "*/", "\n".join((src / path).read_text() for path in files))
    for key, path in [("WASMBASE64", wasm), ("ARTWORK", HERE / "Headlands.jpg")]:
        html = html.replace(key, b64encode(path.read_bytes()).decode("ascii"))
    for name, inline in [("Composer.html", False), ("Inline.html", True)]:
        (OUT / name).write_text(html.replace("EMBED_FLAG", str(inline).lower()))
        print(OUT / name, flush=True)


def replace(path, old, new, expected=1):
    text = path.read_text()
    if text.count(old) != expected:
        raise RuntimeError(f"Update the prototype adapter for {path.name} ({old!r})")
    path.write_text(text.replace(old, new))


def apple(bundle_id="dev.bloodkit.composerprototype"):
    # bk new supplies the stock app shell. Only the disposable copy has the experimental paint hook.
    marker = NATIVE / ".composer-prototype"
    if NATIVE.exists() and not marker.exists():
        raise RuntimeError(f"Refusing to overwrite a different project in {NATIVE}")
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        fresh = Path(temp) / "native"
        run(ROOT / "bin/bk", "new", "Composer", bundle_id, fresh, cwd=ROOT, quiet=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
        marker.touch()
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "composer"
    src = HERE / "apple"
    shutil.copytree(HERE / "core", NATIVE / "core", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".blood", "build"))
    for name in ("draw.blood", "state.blood", "tests.blood"):
        shutil.copy2(src / name, app / "src" / name)
    shutil.copy2(src / "surface.blood", kit / "src/composer_surface.blood")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "compose" },')
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [Dep { name: "compose" }]')
    replace(NATIVE / "scripts/gen-entry.sh", "std.sys.SystemEnv } {${WORK_START}",
            "std.sys.SystemEnv, std.sys.SystemProcess } {${WORK_START}", expected=2)
    # Distinguish a named text document from a selection dragged between text views.
    replace(kit / "ios/private/04_swipe_cells_and_actions.inc",
            "if ([type conformsToType:UTTypeText] || [type conformsToType:UTTypeURL]) continue;",
            "if ([type conformsToType:UTTypeURL]) continue;\n"
            "        if ([type conformsToType:UTTypeText] && !p.suggestedName.pathExtension.length) continue;")
    replace(app / "package.blood", "value: Ffi {", 'value: Ffi {\n        macos: Link { frameworks: ["Quartz"] }')
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    for impl, parent, anchor in [
        ("mac/appkit/system_services.inc", "win", "NSWindow *win = slot->window;\n        NSView *host = win.contentView.superview ?: win.contentView;"),
        ("ios/private/27_hosted_ui_exports.inc", "top", "while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;\n        BKIOSPictureViewerViewController *viewer = "),
    ]:
        path = kit / impl
        marker = "void bk_lightbox_show(uint64_t handle,"
        replace(path, marker, (src / "preview.inc").read_text() + "\n" + marker)
        first, rest = anchor.split("\n")
        replace(path, anchor, first + "\n        NSURL *doc = composer_document(paths);\n"
                f"        if (doc) {{ composer_preview({parent}, doc); return; }}\n" + rest)
    plan = kit / "src/ui_chat.blood"
    replace(plan, "pub struct UiChatComposerPlan {",
            "pub struct UiChatComposerPlan {\n    pub surface: Option<ComposerSurface> = .None")
    replace(plan, "pub struct UiChatChip {", 'pub struct UiChatChip {\n    pub preview: str = ""')
    runtime = kit / "src/ui_runtime_chat.blood"
    replace(runtime, "priv struct UiChatRt {", """priv struct UiChatRt {
    composer_motion: compose.Motion = compose.Motion.new()
    composer_time: f64 = 0.0
    composer_moving: bool = false""")
    call = "ui_chat_dock(mut rt, mut ctx, win, k, chat, fields, dock_x, dock_w, dock_bottom, dock_bottom - view_top)"
    replace(runtime, call, call.replace("ui_chat_dock", "composer_dock")[:-1] + ", si)")
    replace(runtime, "return rt.chats[si].find.active",
            "return rt.chats[si].find.active || rt.chats[si].composer_moving")
    replace(runtime, "if rt.chats[si].glide_until > 0.0 || rt.chats[si].jump.active",
            "if rt.chats[si].composer_moving || rt.chats[si].glide_until > 0.0 || rt.chats[si].jump.active")
    shutil.copy2(HERE / "Headlands.jpg", NATIVE)
    replace(NATIVE / "scripts/bundle-app.sh", 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"',
            'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"\ncp ' + shlex.quote(str(NATIVE / 'Headlands.jpg')) + ' "$RES_DIR/"')
    print(NATIVE, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["web", "apple", "mac", "ios", "test"])
    target = parser.parse_args().target
    OUT.mkdir(exist_ok=True, parents=True)
    if target == "web":
        web()
    elif target == "test":
        run("blood", "test", "core")
        web()
        run("node", "tests/wasm.cjs")
    else:
        apple()
        if target == "mac":
            run("./bin/bk", "build", "mac", cwd=NATIVE)
        elif target == "ios":
            run("./bin/bk", "build", "ios", "--framework", "QuickLook", "--resource", NATIVE / "Headlands.jpg", cwd=NATIVE)


if __name__ == "__main__":
    main()
