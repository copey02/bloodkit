#!/usr/bin/env python3
"""Stage the Quill prototype without changing BloodKit or its toolchain."""
from base64 import b64encode
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-inputs"
SOURCE = OUT / "source"
RELAY = HERE.parent / "toast"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".quill"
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
    shared = (HERE / "glass/focus.wgsl").read_text()
    shader = (RELAY / "web/glass.wgsl").read_text()
    shader = swap(shader, "struct Material {", "struct Material {\n  focus: vec4f,")
    shader = swap(shader, "  return mix(shadow,",
                  "  rgb = quillRim(rgb,max(0.0,-q.x),u.focus,u.screen.z);\n  return mix(shadow,")
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "h = 176", "h = Math.ceil((p.h+66)/32)*32")
    gpu = swap(gpu, "(.5-height*dy/2)", "image.naturalHeight>image.naturalWidth?0:(.5-height*dy/2)")
    gpu = swap(gpu, "Float32Array(24)", "Float32Array(28)")
    gpu = swap(gpu, "uniforms.set([p.w/2", "uniforms.set([...p.focus,p.w/2")
    cpu = panel_optics((RELAY / "web/canvas.js").read_text(), True)
    cpu = swap(cpu, "scale,opaque,...glass]", "scale,opaque,...glass,...p.focus]")
    cpu = swap(cpu, "          out[offset]=255*", """          if(a>0&&p.focus[3]>0){
            const line=unit(.5+(1.85-d)*scale),light=.26*Math.exp(-d*.32);
            const t=p.focus[3]*unit(.86*line+light);
            red+=(p.focus[0]-red)*t; green+=(p.focus[1]-green)*t; blue+=(p.focus[2]-blue)*t;
          }
          out[offset]=255*""")
    return "const shader=" + json.dumps(optics + shared + shader) + ";\n" + gpu + cpu


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    wasm = b64(OUT / "quill.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += renderer()
    ink = (VANTAGE / "web/ink.js").read_text()
    code += ink
    for name in ("bridge", "surface", "inputs"):
        code += (web / (name + ".js")).read_text() + "\n"
    code += "const createQuill=quillEngine(bytes);\n"
    css = (web / "inputs.css").read_text()
    (OUT / "Quill.mjs").write_text(code + "export { createQuill, mountQuill };\n")
    (OUT / "Quill.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    photos = {f.stem: "data:image/jpeg;base64," + b64(f) for f in sorted(ART.glob("*.jpg"))}
    demo = f"const photos={json.dumps(photos)};\n" + (web / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    for name, height in (("Inputs.html", "100dvh"), ("Inline.html", "556px")):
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
    run("blood", "build", "quill_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "quill.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)


if __name__ == "__main__":
    main()
