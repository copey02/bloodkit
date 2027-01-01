#!/usr/bin/env python3
"""Stage the Solstice prototype without changing BloodKit or its toolchain."""
from base64 import b64encode
from pathlib import Path
import argparse
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-date-picker"
SOURCE = OUT / "source"
GLINT = HERE.parent / "glass-controls"
PANELS = runpy.run_path(str(GLINT / "build.py"))
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".solstice"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": HERE.parent / "context-menu/core", "slider": HERE.parent / "slider/core",
               "segments": HERE.parent / "segments/core", "clearsegs": HERE.parent / "segmented-control/core",
               "glint": GLINT / "core", "datepick": HERE.parent / "date-picker/core",
               "core": HERE / "core"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
        shutil.copy2(HERE / "workspace.blood.in", folder / "workspace.blood")
    for name, source in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(source, dest, ignore=shutil.ignore_patterns(".blood", "target", "build"))


def b64(file):
    return b64encode(file.read_bytes()).decode("ascii")


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    wasm = b64(OUT / "solstice.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += PANELS["renderer"](GLINT / "web")
    ink = (PANELS["VANTAGE"] / "web/ink.js").read_text()
    ink = swap(ink, '    let text=item.text;', '    g.beginPath();g.rect(b.x,b.y-6,b.w,b.h+12);g.clip();\n    let text=item.text;')
    code += swap(ink, "'-apple-system,BlinkMacSystemFont,", "'-apple-system,BlinkMacSystemFont,system-ui,")
    for name in ("drop", "surface"):
        code += (GLINT / f"web/{name}.js").read_text() + "\n"
    for name in ("bridge", "picker"):
        code += (web / f"{name}.js").read_text() + "\n"
    code += "const createSolstice=solsticeEngine(bytes);\n"
    css = (GLINT / "web/controls.css").read_text() + (web / "picker.css").read_text()
    (OUT / "Solstice.mjs").write_text(code + "export { createSolstice, mountSolstice };\n")
    (OUT / "Solstice.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    demo = 'const coast="data:image/jpeg;base64,' + b64(ART / "Coast.jpg") + '";\n'
    page = swap(page, "/*SCRIPT*/", code + demo + (web / "demo.js").read_text())
    for name, height in (("Solstice.html", "100dvh"), ("Inline.html", "556px")):
        output = swap(page, "HOST_HEIGHT", height)
        (OUT / name).write_text(output)
        print(OUT / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "stage", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target, PANELS["panel_optics"])
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
        run("blood", "test", "datepick")
    run("blood", "build", "solstice_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "solstice.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)


if __name__ == "__main__":
    main()
