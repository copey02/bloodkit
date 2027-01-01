#!/usr/bin/env python3
"""Stage the Cairn prototype without changing BloodKit or its toolchain."""
from base64 import b64encode
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-table"
SOURCE = OUT / "source"
RELAY = HERE.parent / "toast"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".cairn"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": HERE.parent / "context-menu/core", "core": HERE / "core", "example": HERE / "example"}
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


VANTAGE = HERE.parent / "sidebar-inspector"
panel_optics = runpy.run_path(str(VANTAGE / "build.py"))["panel_optics"]


def renderer():
    swap = CLEAR["swap"]
    optics = panel_optics((RELAY / "glass/optics.wgsl").read_text())
    shader = (RELAY / "web/glass.wgsl").read_text()
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "h = 176", "h = Math.ceil((p.h+66)/32)*32")
    gpu = gpu[:gpu.index("  let texture, group, generation")] + (HERE / "web/upload.js").read_text() + \
        gpu[gpu.index("    draw(canvas, p, view, glass, scale, opaque)"):]
    gpu = swap(gpu, "generation++;texture?.destroy();", "for(const item of surfaces.values())item.texture.destroy();")
    # The capture is already in screen coordinates. No second cover crop.
    gpu = gpu[:gpu.index("// Match object-fit:")] + """function photoCrop({width,height}) {
  return [0,0,1/width,1/height];
}

""" + gpu[gpu.index("// Share a device"):]
    cpu = panel_optics((RELAY / "web/canvas.js").read_text(), True)
    return "const shader=" + json.dumps(optics + shader) + ";\n" + gpu + cpu


def ink():
    swap = CLEAR["swap"]
    source = (VANTAGE / "web/ink.js").read_text()
    source = swap(source, "return (frame,view,scale)=>", "return (frame,view,scale,atlas)=>")
    source = swap(source, 'if(name==="heart.fill")g.fill(icons.get("heart"));',
                  'if(name.endsWith(".fill"))g.fill(icons.get(name.slice(0,-5))||icons.get("folder"));')
    source = swap(source, "'-apple-system,BlinkMacSystemFont,", "'-apple-system,BlinkMacSystemFont,system-ui,")
    marker = '      if(item.kind==="icon"||item.kind==="text"){'
    return swap(source, marker, (HERE / "web/tiles.js").read_text().rstrip() + " " + marker.lstrip())


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    wasm = b64(OUT / "cairn.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += renderer()
    code += ink()
    for name in ("bridge", "surface", "access", "table"):
        code += (web / (name + ".js")).read_text() + "\n"
    code += "const createCairn=cairnEngine(bytes);\n"
    css = (web / "table.css").read_text()
    (OUT / "Cairn.mjs").write_text(code + "export { createCairn, mountCairn };\n")
    (OUT / "Cairn.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    photos = {f.stem: "data:image/jpeg;base64," + b64(f) for f in sorted(ART.glob("*.jpg"))}
    demo = f"const photos={json.dumps(photos)};\n" + (web / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    for name, height in (("Table.html", "100dvh"), ("Inline.html", "556px")):
        output = swap(page, "HOST_HEIGHT", height)
        (OUT / name).write_text(output)
        print(OUT / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "stage", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target, panel_optics)
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
        run("blood", "test", "example")
    run("blood", "build", "cairn_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "cairn.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)


if __name__ == "__main__":
    main()
