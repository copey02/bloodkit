#!/usr/bin/env python3
"""Keeps `bk preview` and the gallery it shows: every scene of the table below draws something, on the Mac and through the iPhone
host, two runs give the same pictures, one changed pixel is found, and a picture takes under two seconds once the gallery is
built. Opens windows behind the others, takes no focus, and needs no simulator and no permission.

  python3 scripts/test-look-gallery.py
"""
import importlib.util
import json
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parents[1]
BK = str(ROOT / "bin" / "bk")
SCENES = "buttons header sections controls cards table form inspector chat player popover sheet notice empty".split()
MAC_ONLY = {"popover"}
SECONDS = 2.0  # what a picture may take

spec = importlib.util.spec_from_file_location("bk_preview", ROOT / "scripts" / "bk_preview.py")
bk_preview = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bk_preview)

failed = []


def check(ok, what, found=""):
    print("%s %s%s" % ("ok   " if ok else "FAIL ", what, "" if ok or not found else ": %s" % str(found).strip()[-1500:]), flush=True)
    if not ok:
        failed.append(what)


def bk(*args):
    done = subprocess.run([BK, "preview", *map(str, args)], cwd=ROOT, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    return done.returncode, done.stdout, done.stdout + done.stderr


def png(path, width, height, colour, spots=()):
    """A picture of one colour, with single pixels in others."""
    rows = [bytearray(bytes(colour) * width) for _ in range(height)]
    for x, y, other in spots:
        rows[y][x * 3:x * 3 + 3] = bytes(other)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + bytes(row) for row in rows))) + chunk(b"IEND", b""))
    return path


def table():
    code, out, said = bk("--list", "--json")
    listed = json.loads(out) if code == 0 else []
    check([s["id"] for s in listed] == SCENES, "bk preview --list has the %d scenes" % len(SCENES), said)
    check({s["id"] for s in listed if s.get("mac_only")} == MAC_ONLY, "only the popover is for the Mac alone")
    check(all(s["shows"] and s["surface"] in ("main", "sheet", "popover") for s in listed), "each says what it shows and where")
    drawn = set(re.findall(r'win\.scene == "(\w+)"', (ROOT / "scripts/gallery/src/draw.blood").read_text()))
    entry = (ROOT / "scripts/gallery/mac_entry.blood.in").read_text()
    check(drawn == set(SCENES) - MAC_ONLY and all('"%s"' % s in entry for s in MAC_ONLY), "the gallery draws these and no others", drawn ^ set(SCENES))
    for args, words in ((("nope",), "there is no scene 'nope'"), ((), "name one scene"), (("header", "--large-text"), "--large-text is for --ios"),
                        (("popover", "--ios"), "only on the Mac"), (("header", "--size", "9x9"), "no size"), (("header", "--out", "a.jpg"), "a .png file")):
        code, _, said = bk(*args)
        check(code == 2 and words in said, "bk preview %s is refused" % " ".join(args), said)


def diffs(tool):
    """contact-sheet --diff, by which a baseline is compared."""
    with tempfile.TemporaryDirectory(prefix="bk_gallery.") as tmp:
        tmp = pathlib.Path(tmp)
        grey = (200, 200, 200)
        before = png(tmp / "before.png", 40, 30, grey)
        one = png(tmp / "one.png", 40, 30, grey, [(5, 3, (0, 0, 0))])
        near = png(tmp / "near.png", 40, 30, grey, [(5, 3, (202, 200, 200))])
        two = png(tmp / "two.png", 40, 30, grey, [(5, 3, (0, 0, 0)), (39, 29, (0, 0, 0))])
        for what, after, more, code, words in (
                ("the same picture", before, [], 0, "changed=0 of 1200"),
                ("one other pixel", one, [], 1, "changed=1 of 1200"),
                ("a pixel within the tolerance", near, ["--tolerance", "2"], 0, "changed=0"),
                ("a pixel above it", near, ["--tolerance", "1"], 1, "changed=1"),
                ("one that is ignored", one, ["--ignore-rect", "5,3,1,1"], 0, "changed=0"),
                ("one beside what is ignored", one, ["--ignore-rect", "6,3,4,4"], 1, "changed=1"),
                ("two, one of them ignored", two, ["--ignore-rect", "0,0,40,4"], 1, "changed=1"),
                ("two, each ignored", two, ["--ignore-rect", "0,0,40,4", "--tolerance", "0", "--ignore-rect", "39,29,1,1"], 0, "changed=0"),
                ("a rectangle with three numbers", one, ["--ignore-rect", "1,2,3"], 2, "X,Y,W,H"),
                ("a rectangle without a width", one, ["--ignore-rect", "1,2,0,3"], 2, "above 0"),
                ("a rectangle outside", one, ["--ignore-rect", "40,0,5,5"], 2, "contact-sheet:")):
            done = subprocess.run([tool, "--diff", before, after, tmp / "out.png", *more], capture_output=True, text=True)
            check(done.returncode == code and words in done.stdout + done.stderr, "contact-sheet --diff: %s" % what, "%d %s%s" % (done.returncode, done.stdout, done.stderr))


def tests():
    ws = bk_preview.workspace(ROOT / "build" / "preview" / "test" / "ws")
    blood = shutil.which("blood", path="%s/.blood/bin:/opt/homebrew/bin" % pathlib.Path.home()) or "blood"
    done = subprocess.run([blood, "test", "gallery"], cwd=ws, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    check(done.returncode == 0, "the gallery's own tests", done.stdout + done.stderr)


def pictures(platform, base):
    """All of them two times: the first run fills the baseline, and the second is the same."""
    more = ["--ios"] if platform == "ios" else []
    scenes = [s for s in SCENES if platform == "mac" or s not in MAC_ONLY]
    names = {"%s-%s.png" % (s, look) for s in scenes for look in ("light", "dark")}
    kept = base / platform
    code, _, said = bk("--all", *more, "--baseline", kept)
    check(code == 0 and {p.name for p in kept.glob("*.png")} == names, "%s: %d pictures" % (platform, len(names)), said)
    if code:
        return
    tool = str(ROOT / "build" / "preview" / platform / "contact-sheet")
    empty = [p.name for p in sorted(kept.glob("*.png")) if subprocess.run([tool, "--unlit", p]).returncode != 1]
    check(not empty, "%s: something is drawn in each" % platform, empty)
    alike = [s for s in scenes if (kept / (s + "-light.png")).read_bytes() == (kept / (s + "-dark.png")).read_bytes()]
    check(not alike, "%s: light and dark are different" % platform, alike)
    code, _, said = bk("--all", *more, "--baseline", kept)
    check(code == 0 and "0 of %d pictures changed" % len(names) in said, "%s: the second run is the same" % platform, said)


def not_in_front(done, seen):
    while not done.wait(0.3):
        front = subprocess.run("lsappinfo info -only bundleid \"$(lsappinfo front)\"", shell=True, capture_output=True, text=True).stdout
        if "dev.bloodkit.gallery" in front:
            seen.append(front)


def main():
    began = time.monotonic()
    table()
    done, seen = threading.Event(), []
    watch = threading.Thread(target=not_in_front, args=(done, seen))
    watch.start()
    with tempfile.TemporaryDirectory(prefix="bk_gallery.") as tmp:
        base = pathlib.Path(tmp)
        try:
            with ThreadPoolExecutor() as pool:  # each builds in a workspace of its own
                for work in [pool.submit(tests), pool.submit(pictures, "mac", base), pool.submit(pictures, "ios", base)]:
                    work.result()
            tool = str(ROOT / "build" / "preview" / "mac" / "contact-sheet")
            diffs(tool)

            # A scene that looks another way than its baseline
            shutil.copyfile(base / "mac" / "empty-dark.png", base / "mac" / "header-dark.png")
            code, out, said = bk("header", "--dark", "--baseline", base / "mac", "--json")
            check(code == 1 and json.loads(out.splitlines()[-1])["changed"] and (ROOT / "build/preview/mac/diff/header-dark.png").is_file(),
                  "a changed scene ends with exit code 1", said)

            for args in (["header", "--dark"], ["chat", "--ios"], ["sheet"], ["popover"]):
                took = []
                while len(took) < 5 and min(took, default=9) >= SECONDS:  # more tries only on a Mac that is busy
                    start = time.monotonic()
                    code, _, said = bk(*args, "--out", base / "one.png")
                    took.append(time.monotonic() - start)
                check(code == 0 and min(took) < SECONDS, "bk preview %s took %.2f s" % (" ".join(args), min(took)), said)
        finally:
            done.set()
            watch.join()
    check(not seen, "the gallery never came to the front", seen)
    print("%s: %s (%.0f s)" % ("FAIL" if failed else "PASS", ", ".join(failed) if failed else "the gallery and bk preview", time.monotonic() - began))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
