#!/usr/bin/env python3
"""Build Mariner's isolated Blood workspace, Apple examples and offline web demos."""
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-toolbar"
SOURCE = OUT / "source"
GLINT = HERE.parent / "glass-controls"
PANELS = runpy.run_path(str(GLINT / "build.py"))
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = [HERE.parent / f"{folder}/art/{name}.jpg" for folder, name in (
    ("glass-date-picker", "Coast"), ("glass-media-transport", "BlueHour"),
    ("sidebar-inspector", "Tide"), ("sidebar-inspector", "Stillwater"),
    ("sheet-dialog", "Ascent"), ("sidebar-inspector", "Switchback"), ("glass-form-settings", "Summit"),
)]


def packages(folder):
    marker = folder / ".mariner"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": HERE.parent / "context-menu/core", "slider": HERE.parent / "slider/core",
               "segments": HERE.parent / "segments/core", "clearsegs": HERE.parent / "segmented-control/core",
               "glint": GLINT / "core",
               "quill": HERE.parent / "glass-inputs/core", "core": HERE / "core", "example": HERE / "example"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
        shutil.copy2(HERE / "workspace.blood.in", folder / "workspace.blood")
    for name, source in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(source, dest, ignore=shutil.ignore_patterns(".blood", "target", "build"))


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    b64 = PANELS["b64"]
    wasm = b64(OUT / "mariner.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    renderer = PANELS["renderer"](GLINT / "web")
    renderer = swap(renderer, "let shadow = lensShadow(q,u.body.w,p/u.screen.z);",
                    "let shadow = lensShadow(q,u.body.w,p/u.screen.z)*select(0.42,0.18,u.body.z==0.0);")
    code += swap(renderer, "unit(shade*255))*(1-a);", "unit(shade*255))*(1-a)*(r===0?.18:.42);")
    ink = (PANELS["VANTAGE"] / "web/ink.js").read_text()
    ink = swap(ink, '    let text=item.text;', '    g.beginPath();g.rect(b.x-2,b.y-5,b.w+4,b.h+10);g.clip();\n    let text=item.text;')
    ink = swap(ink, '"chevron.forward","sidebar.left"', '"chevron.forward","sidebar.left","sidebar.right"')
    code += swap(ink, "'-apple-system,BlinkMacSystemFont,", "'-apple-system,BlinkMacSystemFont,system-ui,")
    code += (GLINT / "web/drop.js").read_text() + "\n"
    # The wide sidebar samples the wallpaper. Toolbar groups above opaque
    # paper use the same solid backdrop as Metal, without a second GPU device.
    surface = (GLINT / "web/surface.js").read_text()
    grade = surface[surface.index("      const {saturation"):surface.index("      const rgb=")]
    surface = swap(surface, grade, "")
    code += swap(surface, "        const {id,radius", """        const profile=item.kind==="plate"?f.grade:f.paper;
        const {saturation,gain,offset,warmth}=profile;
        const grade=[saturation,gain,offset,warmth],palette=glintMatrix(profile);
        const {id,radius""") + "\n"
    for name in ("bridge", "mariner"):
        code += (web / f"{name}.js").read_text() + "\n"
    code += "const createMariner=marinerEngine(bytes);\n"
    css = (GLINT / "web/controls.css").read_text() + (web / "mariner.css").read_text()
    # Preserve application layout and input, including rich media in host slots.
    css = swap(css, ".glint canvas,.glint img,", ".mariner>canvas,.mariner>.glint-photo,.mariner-photos>img,")
    (OUT / "Mariner.mjs").write_text(code + "export { createMariner, mountMariner };\n")
    (OUT / "Mariner.css").write_text(css)
    page = swap((web / "index.html").read_text(), "/*STYLE*/", css + (web / "demo.css").read_text())
    images = {f.stem: "data:image/jpeg;base64," + b64(f) for f in ART}
    demo = "const images=" + json.dumps(images) + ";\n" + (web / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    for name, mode in (("Mariner.html", "full"), ("Inline.html", "inline")):
        output = swap(page, "HOST_HEIGHT", "100dvh" if mode == "full" else "574px")
        (OUT / name).write_text(swap(output, "HOST_MODE", mode))
        print(OUT / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["stage", "check", "test", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target, ART)
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target in ("test", "check"):
        subprocess.run(["blood", "check", "--all-errors"], cwd=SOURCE, check=True)
        if target == "check":
            return
        subprocess.run(["blood", "lint"], cwd=SOURCE, check=True)
        for name in ("core", "example", "glint", "quill"):
            subprocess.run(["blood", "test", name], cwd=SOURCE, check=True)
    subprocess.run(["blood", "build", "mariner_web.open", "--target", "wasm32-unknown-unknown",
                    "--emit", "cdylib", "--opt", "z", "-o", OUT / "mariner.wasm"], cwd=SOURCE, check=True)
    if target != "wasm":
        bundle()
    if target == "test":
        subprocess.run(["node", HERE / "tests/wasm.cjs"], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
