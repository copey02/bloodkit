"""Stage Glint and Trellis together in disposable Blood workspaces."""
import argparse
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import shutil
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "glass-controls"
OUT = HERE.parents[1] / "build/glass-control-center"


def module(file):
    spec = spec_from_file_location(file.stem, file)
    obj = module_from_spec(spec)
    spec.loader.exec_module(obj)
    return obj


glint = module(BASE / "build.py")
glint.OUT = OUT
glint.SOURCE = OUT / "source"
replace = glint.CLEAR["replace"]


def packages(dest):
    glint.packages(dest)
    core = dest / "core/src"
    shutil.copytree(HERE / "core/src", core, dirs_exist_ok=True)
    shutil.copytree(HERE / "example/src", dest / "example/src", dirs_exist_ok=True)
    replace(core / "model.blood", "pub struct Kit {", """pub struct Kit {
    center_panel: bool = false
    picker: bool = false
    track_index: u32 = 0u32
    focus_mode: u32 = 0u32
    clarity: u32 = 1u32
    keyed: bool = false
    instant: bool = false
    turn: Spring = Spring {}
    disc: i32 = 0i32
    spin: Spring = Spring {}
    aim: str = ""
    hush: str = ""
    tip: str = ""
    wait: f32 = 0.0
    warm: f32 = 0.0
    veil: Spring = Spring {}""")
    replace(core / "model.blood", "struct Control {", "struct Control {\n    meter: bool = false")
    replace(core / "layout.blood", "fn Kit.arrange(mut k: Kit) {",
            "fn Kit.arrange(mut k: Kit) {\n    if k.center_panel { k.grid(); return }")
    replace(core / "layout.blood", "fn Control.track(c: Control, compact: bool) -> contextmenu.Box {",
            """fn Control.track(c: Control, compact: bool) -> contextmenu.Box {
    if c.meter { return rect(c.box.x + 40.0, c.box.y, c.box.w - 52.0, c.box.h) }""")
    replace(core / "frame.blood", "    f.heading(k.title)",
            "    if k.center_panel { k.bento(mut f, ms, snap); return f }\n    f.heading(k.title)")


def overlay(name):
    location = OUT / "overlay" / name
    shutil.copytree(BASE / name, location, dirs_exist_ok=True)
    shutil.copytree(HERE / name, location, dirs_exist_ok=True)
    return location


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["apple", "web", "test"])
    target = parser.parse_args().target
    if target == "apple":
        apple = module(BASE / "apple/stage.py")
        apple.NATIVE = OUT / "native"
        apple.SRC = overlay("apple")
        apple.stage(packages, "apple")
        manifest = apple.NATIVE / "bk.json"
        replace(manifest, '"Glint"', '"Trellis"')
        replace(manifest, '"dev.bloodkit.glint"', '"dev.bloodkit.trellis"')
        return
    packages(glint.SOURCE)

    def run(*cmd):
        glint.run(*cmd, cwd=glint.SOURCE)

    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        for name in ("core", "example"):
            run("blood", "test", name)
    run("blood", "build", "glint_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "glint.wasm")
    web = overlay("web")
    # Only a visible keyboard focus gets a ring, not a window coming back.
    replace(web / "controls.js", "if(!settingFocus&&!blocked())send(",
            'if(!settingFocus&&!blocked()&&e.target.matches(":focus-visible"))send(')
    shutil.copytree(BASE / "glass", OUT / "overlay/glass", dirs_exist_ok=True)
    glint.HERE = OUT / "overlay"
    glint.bundle()
    for name in ("Controls.html", "Inline.html", "Glint.mjs"):
        replace(OUT / name, 'else if(name==="heart.fill")','else if(name.endsWith(".fill") && icons.has(name))g.fill(icons.get(name));else if(name==="heart.fill")')
    if target == "test":
        run("node", HERE / "tests/wasm.cjs")


if __name__ == "__main__":
    main()
