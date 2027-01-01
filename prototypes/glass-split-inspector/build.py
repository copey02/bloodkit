#!/usr/bin/env python3
"""Build Loom's isolated Blood workspace, Apple examples and offline web demos."""
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-split-inspector"
SOURCE = OUT / "source"
GLINT = HERE.parent / "glass-controls"
PANELS = runpy.run_path(str(GLINT / "build.py"))
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = [HERE / "art/Beacon.jpg", HERE.parent / "glass-date-picker/art/Coast.jpg",
       HERE.parent / "glass-color-picker/art/Pond.jpg", HERE.parent / "glass-command-menu/art/Lift.jpg",
       HERE.parent / "sheet-dialog/art/Dawn.jpg"]


def packages(folder):
    marker = folder / ".loom"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"sidebar": HERE.parent / "sidebar-inspector/core", "panel": HERE.parent / "popover/core",
               "contextmenu": HERE.parent / "context-menu/core", "slider": HERE.parent / "slider/core",
               "segments": HERE.parent / "segments/core", "clearsegs": HERE.parent / "segmented-control/core",
               "glint": GLINT / "core", "core": HERE / "core", "example": HERE / "example"}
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
    wasm = b64(OUT / "loom.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += PANELS["renderer"](GLINT / "web")
    ink = (PANELS["VANTAGE"] / "web/ink.js").read_text()
    ink = swap(ink, '    let text=item.text;', '    g.beginPath();g.rect(b.x,b.y-5,b.w,b.h+10);g.clip();\n    let text=item.text;')
    ink = swap(ink, '"chevron.forward","sidebar.left"', '"chevron.forward","sidebar.left","sidebar.right"')
    code += swap(ink, "'-apple-system,BlinkMacSystemFont,", "'-apple-system,BlinkMacSystemFont,system-ui,")
    for name in ("drop", "surface"):
        code += (GLINT / f"web/{name}.js").read_text() + "\n"
    for name in ("bridge", "split"):
        code += (web / f"{name}.js").read_text() + "\n"
    code += "const createLoom=loomEngine(bytes);\n"
    css = (GLINT / "web/controls.css").read_text() + (web / "split.css").read_text()
    (OUT / "Loom.mjs").write_text(code + "export { createLoom, mountLoom };\n")
    (OUT / "Loom.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    photos = {f.stem: "data:image/jpeg;base64," + b64(f) for f in ART}
    demo = f"const prints={json.dumps(photos)};\n"
    page = swap(page, "/*SCRIPT*/", code + demo + (web / "demo.js").read_text())
    for name, height in (("Loom.html", "100dvh"), ("Inline.html", "556px")):
        output = swap(page, "HOST_HEIGHT", height)
        (OUT / name).write_text(output)
        print(OUT / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["stage", "check", "test", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target, PANELS["panel_optics"], ART)
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target in ("test", "check"):
        subprocess.run(["blood", "check", "--all-errors"], cwd=SOURCE, check=True)
        if target == "check":
            return
        subprocess.run(["blood", "lint"], cwd=SOURCE, check=True)
        for name in ("core", "example", "sidebar", "panel"):
            subprocess.run(["blood", "test", name], cwd=SOURCE, check=True)
    subprocess.run(["blood", "build", "loom_web.open", "--target", "wasm32-unknown-unknown",
                    "--emit", "cdylib", "--opt", "z", "-o", OUT / "loom.wasm"], cwd=SOURCE, check=True)
    if target != "wasm":
        bundle()
    if target == "test":
        subprocess.run(["node", HERE / "tests/wasm.cjs"], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
