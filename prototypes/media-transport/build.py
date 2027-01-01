#!/usr/bin/env python3
"""Stage Cadence in an isolated Blood workspace and build the player previews."""
from base64 import b64encode
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/media-transport"
SOURCE = OUT / "source"
NATIVE = OUT / "native"
FOLIO = HERE.parent / "context-menu"
RELAY = HERE.parent / "toast"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"


def run(*cmd, cwd=SOURCE):
    subprocess.run(cmd, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".cadence"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": FOLIO / "core", "core": HERE / "core"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
        shutil.copy2(HERE / "workspace.blood.in", folder / "workspace.blood")
    for name, src in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(src, dest, ignore=shutil.ignore_patterns(".blood", "target", "build"))


def b64(file):
    return b64encode(file.read_bytes()).decode("ascii")


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    shader = CLEAR["label_band"]((RELAY / "glass/optics.wgsl").read_text()) + (RELAY / "web/glass.wgsl").read_text()
    gpu = (RELAY / "web/glass.js").read_text()
    gpu = swap(gpu, "h = 176", "h = Math.ceil((p.h+66)/32)*32")
    cpu = CLEAR["label_band"]((RELAY / "web/canvas.js").read_text(), True)
    wasm = b64(OUT / "cadence.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\nconst shader=\x60{shader}\x60;\n'
    code += gpu + cpu
    for name in ("bridge", "surface", "ink", "transport"):
        code += (web / (name + ".js")).read_text() + "\n"
    code += "const createTransport=transportEngine(bytes);\n"
    css = (web / "transport.css").read_text()
    (OUT / "Cadence.mjs").write_text(code + "export { createTransport, mountTransport };\n")
    (OUT / "Cadence.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    track = (ART / "Pacific.json").read_text()
    sources = json.dumps([b64(ART / name) for name in ("Original.mp3", "Air.mp3")])
    demo = f"const album={track};\nconst mixes={sources};\n" + (web / "demo.js").read_text()
    page = swap(page, "/*SCRIPT*/", code + demo)
    page = swap(page, "ARTWORK", b64(ART / "Pacific.jpg"))
    page = swap(page, "PORTRAIT", b64(ART / "Overlook.jpg"))
    for name, flag in (("Player.html", "false"), ("Inline.html", "true")):
        output = swap(page, "EMBED_FLAG", flag)
        if flag == "true":
            output = swap(output, "100dvh", "510px")
        (OUT / name).write_text(output)
        print(OUT / name)


def wasm():
    run("blood", "build", "transport_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "cadence.wasm")


def test_audio():
    with tempfile.TemporaryDirectory(dir=OUT) as folder:
        binary = Path(folder) / "test-audio"
        run("xcrun", "clang", "-mmacosx-version-min=14.0", "-fobjc-arc", "-O2", "-Wall", "-Wextra",
            "-Werror", "-framework", "AVFAudio", "-framework", "Foundation", HERE / "tests/audio.m", "-o", binary)
        run("env", "BK_CADENCE_OFFLINE=1", binary, ART)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "stage", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target)
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
    wasm()
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)
        if sys.platform == "darwin":
            test_audio()


if __name__ == "__main__":
    main()
