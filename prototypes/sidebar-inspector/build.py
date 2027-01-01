#!/usr/bin/env python3
"""Stage the Vantage prototype without changing BloodKit or its toolchain."""
from base64 import b64encode
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/sidebar-inspector"
SOURCE = OUT / "source"
RELAY = HERE.parent / "toast"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".vantage"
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


def panel_optics(source, software=False):
    # A one-line glass control can protect just the center of its height.
    # Here the first and last rows also need readable ink. Preserve the
    # specular rim by fading the correction over a fixed inset in points.
    code = CLEAR["label_band"](source, software)
    if software:
        return CLEAR["swap"](code, "1-ease((Math.abs(y)/Math.max(hh,.1)-.78)/.17)", "ease((hh-Math.abs(y)-2)/10)")
    return CLEAR["swap"](code, "(1.0-smoothstep(0.78,0.95,abs(p.y)/max(body.y,0.1)))",
                         "smoothstep(2.0,12.0,body.y-abs(p.y))")


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    shader = panel_optics((RELAY / "glass/optics.wgsl").read_text()) + (RELAY / "web/glass.wgsl").read_text()
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "h = 176", "h = Math.ceil((p.h+66)/32)*32")
    cpu = panel_optics((RELAY / "web/canvas.js").read_text(), True)
    wasm = b64(OUT / "vantage.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\nconst shader=\x60{shader}\x60;\n'
    code += gpu + cpu
    for name in ("bridge", "surface", "ink", "sidebar"):
        code += (web / (name + ".js")).read_text() + "\n"
    code += "const createSidebar=sidebarEngine(bytes);\n"
    css = (web / "sidebar.css").read_text()
    (OUT / "Vantage.mjs").write_text(code + "export { createSidebar, mountSidebar };\n")
    (OUT / "Vantage.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    photos = sorted(ART.glob("*.jpg")) + [HERE.parent / "media-transport/art/Pacific.jpg"]
    images = {f.stem: "data:image/jpeg;base64," + b64(f) for f in photos}
    demo = f"const photos={json.dumps(images)};\n" + (web / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    for name, height in (("Sidebar.html", "100dvh"), ("Inline.html", "540px")):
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
    run("blood", "build", "vantage_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "vantage.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)


if __name__ == "__main__":
    main()
