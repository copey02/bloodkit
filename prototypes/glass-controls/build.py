#!/usr/bin/env python3
"""Stage the Glint prototype without changing BloodKit or its toolchain."""
from base64 import b64encode
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-controls"
SOURCE = OUT / "source"
RELAY = HERE.parent / "toast"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".glint"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": HERE.parent / "context-menu/core", "slider": HERE.parent / "slider/core",
               "segments": HERE.parent / "segments/core", "clearsegs": HERE.parent / "segmented-control/core",
               "core": HERE / "core", "example": HERE / "example"}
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


def renderer(web):
    # Reuse Relay's mip upload and Vantage's contrast band. Keep the extra
    # uniforms in one block, identical to the generated Metal instance.
    swap = CLEAR["swap"]
    shader = panel_optics((RELAY / "glass/optics.wgsl").read_text())
    shader += (HERE / "glass/drop.wgsl").read_text()
    fragment = (RELAY / "web/glass.wgsl").read_text()
    fragment = swap(fragment, "struct Material {", """struct Material {
  rail: vec4f,
  drop: vec4f,
  accent: vec4f,
  grade: vec4f,""")
    fragment = swap(fragment, "@fragment fn glass", (web / "drop.wgsl").read_text() + "\n@fragment fn glass")
    fragment = swap(fragment, "  let q = lensSurface(p,u.body", """  if (u.drop.x>0.0) { return droplet(p); }
  let q = lensSurface(p,u.body""")
    fragment = swap(fragment, "return rgb;", "return glintGrade(rgb,u.grade);")
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "h = 176", "h = Math.ceil((p.h+66)/32)*32")
    gpu = swap(gpu, "Float32Array(24)", "Float32Array(40)")
    gpu = swap(gpu, "uniforms.set([p.w/2", "uniforms.set([...p.rail,...p.drop,...p.accent,...p.grade,p.w/2")
    cpu = panel_optics((RELAY / "web/canvas.js").read_text(), True)
    cpu = swap(cpu, "scale,opaque,...glass]", "scale,opaque,...glass,...p.rail,...p.drop,...p.accent,...p.grade]")
    cpu = swap(cpu, "const {im,g}=surface", """if(p.drop[0]>0)return softwareDrop(surface,p,view,sample,scale,opaque);
      const palette=p.palette;
      const {im,g}=surface""")
    for c, name in enumerate("rgb"):
        cpu = swap(cpu, f"const c{name}=sample", f"const s{name}=sample")
    grade = "\n            ".join(
        f"const c{name}=unit(palette[{i}]*sr+palette[{i+1}]*sg+palette[{i+2}]*sb+palette[{i+4}]);"
        for i, name in zip((0, 5, 10), "rgb"))
    cpu = swap(cpu, "const lum=(cr", grade + "\n            const lum=(cr")
    return "const shader=" + json.dumps(shader + fragment) + ";\n" + gpu + cpu


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    wasm = b64(OUT / "glint.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += renderer(web)
    code += (VANTAGE / "web/ink.js").read_text()
    for name in ("bridge", "drop", "surface", "controls"):
        code += (web / (name + ".js")).read_text() + "\n"
    code += "const createGlint=glintEngine(bytes);\n"
    css = (web / "controls.css").read_text()
    (OUT / "Glint.mjs").write_text(code + "export { createGlint, mountGlint };\n")
    (OUT / "Glint.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    photos = {f.stem: "data:image/jpeg;base64," + b64(f) for f in sorted(ART.glob("*.jpg"))}
    demo = f"const photos={json.dumps(photos)};\n" + (web / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    for name, height in (("Controls.html", "100dvh"), ("Inline.html", "556px")):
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
    run("blood", "build", "glint_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "glint.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)


if __name__ == "__main__":
    main()
