#!/usr/bin/env python3
"""Behind `bk preview`: one picture of one scene of scripts/gallery, in under two seconds.

The gallery is built once, in a copy of its own under build/preview, and again only after BloodKit or the gallery has changed.
So a picture costs no more than the start of an app: it draws the scene, writes it down and ends. It stays behind the other
windows, takes no focus, and gets an empty home folder, English and UTC, so that every Mac draws the same picture. It needs no
permission. With --ios it is the iPhone host in place of the Mac's, on this Mac and without a simulator (Mac Catalyst).
"""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

ROOT = pathlib.Path(__file__).resolve().parents[1]
GALLERY = ROOT / "scripts" / "gallery"
SIZES = {"mac": (1000, 760), "ios": (402, 874)}
LIMIT_S = 30  # for one scene
TOLERANCE = 2  # of 255: the edge of the system's glass is rounded another way now and then, by 1
# The scenes read the time of day and dates only from fixed numbers. How they are written depends on these.
PINNED = ["-AppleLocale", "en_US", "-AppleLanguages", "(en-US)", "-AppleShowScrollBars", "WhenScrolling"]


class Stop(Exception):
    pass


def scenes():
    return json.loads((GALLERY / "scenes.json").read_text())["scenes"]


def find(name):
    for scene in scenes():
        if scene["id"] == name:
            return scene
    raise Stop("there is no scene '%s'. They are: %s." % (name, ", ".join(s["id"] for s in scenes())))


# --- The app ---

def sources(platform):
    """What the built gallery depends on. Its tests and the pictures it only reads are left out."""
    yield pathlib.Path(__file__).resolve()
    for name in ("build-mac.sh", "gen-entry.sh", "app-metadata.sh") if platform == "mac" else ("gen-entry.sh", "lib-catalyst.sh"):
        yield ROOT / "scripts" / name
    yield ROOT / "scripts" / "look" / "mac_harness.m"
    for folder in (GALLERY, ROOT / "bloodkit"):
        for at, folders, files in os.walk(folder):
            folders[:] = sorted(d for d in folders if not d.startswith(".") and d not in ("build", "__pycache__"))
            for name in sorted(files):
                if not name.startswith(".") and not name.endswith("tests.blood") and name not in ("bk_entry_gen.blood", "shaders_ios.metallib"):
                    yield pathlib.Path(at) / name


def stamp(platform, compiler):
    total = hashlib.sha256()
    for path in [pathlib.Path(compiler), *sources(platform)]:
        with contextlib.suppress(FileNotFoundError):  # an editor may be replacing it
            info = path.stat()
            total.update(("%s %d %d\n" % (path, info.st_size, info.st_mtime_ns)).encode())
    return total.hexdigest()


def run(what, command, log, **options):
    with open(log, "ab") as out:
        result = subprocess.run([str(c) for c in command], stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, **options)
    if result.returncode:
        sys.stderr.write(pathlib.Path(log).read_text(errors="replace")[-6000:])
        raise Stop("%s failed." % what)


def workspace(folder):
    """A workspace with nothing but BloodKit and the gallery, which is no package of BloodKit's own."""
    folder.mkdir(parents=True, exist_ok=True)
    skip = [a for name in ("build", ".blood", "__pycache__", "bk_entry_gen.blood", "/scripts/gallery") for a in ("--exclude", name)]
    for source in (ROOT / "bloodkit", ROOT / "scripts", GALLERY):
        subprocess.run(["rsync", "-a", "--delete", *skip, str(source), str(folder)], check=True)
    toolchain = next(line for line in (ROOT / "workspace.blood").read_text().splitlines() if "toolchain:" in line)
    (folder / "workspace.blood").write_text('Workspace {\n%s\n    members: ["bloodkit", "gallery"]\n}\n' % toolchain)
    return folder


def build(platform, home, compiler):
    log = home / "build.log"
    log.unlink(missing_ok=True)
    ws = workspace(home / "ws")
    env = dict(os.environ, BLOOD=compiler)
    if platform == "ios":
        run("the build", ["bash", "-euo", "pipefail", "-c", 'source "$1/scripts/lib-catalyst.sh"; build_catalyst "$1" gallery Gallery dev.bloodkit.gallery.ios "$2"',
                          "bash", ws, GALLERY / "catalyst_harness.m"], log, cwd=ws, env=env)
        return
    shutil.copyfile(GALLERY / "mac_entry.blood.in", ws / "gallery" / "src" / "entry.blood")
    harness = subprocess.Popen(["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", "-dynamiclib",
                                str(ROOT / "scripts" / "look" / "mac_harness.m"), str(GALLERY / "mac_capture.m"),
                                "-o", str(home / "harness.dylib"),
                                "-framework", "Cocoa", "-framework", "QuartzCore"])
    try:
        run("the build", [ws / "scripts" / "build-mac.sh", "--entry", "gallery.main", "--name", "Gallery", "--bundle-id",
                          "dev.bloodkit.gallery", "--dev", "--out-dir", home], log, cwd=ws, env=env)
    finally:
        if harness.wait():
            raise Stop("mac_harness.m doesn't compile.")


def app(platform):
    """The built app, which is built now if there is none or something has changed. Says whether it was."""
    home = ROOT / "build" / "preview" / platform
    home.mkdir(parents=True, exist_ok=True)
    path = os.environ.get("BLOOD") or shutil.which("blood", path="%s/.blood/bin:%s" % (pathlib.Path.home(), os.environ.get("PATH", "")))
    if not path:
        raise Stop("the blood compiler was not found. 'bk doctor' says how to install it.")
    compiler = os.path.realpath(path)
    bundle = home / "Gallery.app" if platform == "mac" else home / "ws" / "Gallery.app"
    kept = home / "stamp"
    with open(home / "lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)  # two previews at once build it one time
        now = stamp(platform, compiler)
        if bundle.is_dir() and kept.is_file() and kept.read_text() == now:
            return bundle, home, False
        print("bk preview: building the gallery, which takes a while the first time…", file=sys.stderr, flush=True)
        kept.unlink(missing_ok=True)
        build(platform, home, path)
        kept.write_text(now)  # what was there before the build: a file that was saved during it makes another one
    return bundle, home, True


# --- A picture ---

def shoot(platform, bundle, home, scene, looks, size, folder, text="default"):
    """Starts the scene once and writes <scene>-<look>.png into `folder` for each look."""
    if platform == "ios" and scene.get("mac_only"):
        raise Stop("the scene '%s' is only on the Mac." % scene["id"])
    poses = []
    for look in looks:
        pose = "%s-%s:%s:%dx%d" % (scene["id"], look, look, *size)
        poses.append(pose + "@" + scene["surface"] if platform == "mac" else pose + ":" + text)
    with tempfile.TemporaryDirectory(prefix="bk_preview.") as tmp:
        user = pathlib.Path(tmp) / "home"
        (user / "Library").mkdir(parents=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith(("BK_LOOK_", "BK_DEV_", "DYLD_"))}
        env.update(CFFIXED_USER_HOME=str(user), TZ="UTC", LANG="en_US.UTF-8", BK_BACKGROUND="1", BK_LOOK_FORCE_DRAW="1",
                   BK_LOOK_SCENE=scene["id"], BK_LOOK_DIR=str(folder), BK_LOOK_POSES=" ".join(poses),
                   GALLERY_PICTURES=str(ROOT / "examples" / "records" / "covers"))
        if platform == "mac":
            env["DYLD_INSERT_LIBRARIES"] = str(home / "harness.dylib")
        log = pathlib.Path(tmp) / "log"
        with open(log, "wb") as out:
            proc = subprocess.Popen([str(bundle / "Contents" / "MacOS" / "Gallery"), *PINNED], env=env, stdin=subprocess.DEVNULL,
                                    stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
            try:
                code = proc.wait(LIMIT_S)
            except subprocess.TimeoutExpired:
                raise Stop("%s did not finish in %d seconds." % (scene["id"], LIMIT_S)) from None
            finally:
                if proc.poll() is None:
                    os.killpg(proc.pid, signal.SIGKILL)
                    proc.wait()
        said = [line for line in log.read_text(errors="replace").splitlines() if line.startswith("bk look: ")]
        if code:
            raise Stop("%s: %s" % (scene["id"], said[-1][len("bk look: "):] if said else "the app ended with exit code %d." % code))
        for line in said:
            print(line.replace("bk look:", "bk preview:", 1), file=sys.stderr)
    return [pathlib.Path(folder) / (pose.split(":")[0] + ".png") for pose in poses]


def contact_sheet(home):
    tool, source = home / "contact-sheet", ROOT / "scripts" / "contact-sheet.m"
    if not tool.is_file() or source.stat().st_mtime > tool.stat().st_mtime:
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", str(source), "-o", str(tool),
                        "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "CoreText", "-framework", "ImageIO"], check=True)
    return str(tool)


def compare(tool, pictures, base, diffs):
    """Keeps the pictures that `base` doesn't have yet, and compares the others with it. True if one has changed."""
    base.mkdir(parents=True, exist_ok=True)
    diffs.mkdir(parents=True, exist_ok=True)
    changed = compared = 0
    for picture in pictures:
        if not (base / picture.name).is_file():
            shutil.copyfile(picture, base / picture.name)
            print("%s: kept in %s" % (picture.name, base))
            continue
        done = subprocess.run([tool, "--diff", str(base / picture.name), str(picture), str(diffs / picture.name), "--tolerance", str(TOLERANCE)], capture_output=True, text=True)
        if done.returncode > 1:
            raise Stop("cannot compare %s. %s" % (picture.name, done.stderr.strip()))
        compared += 1
        if done.returncode == 1:
            changed += 1
            print("%s: %s, see %s" % (picture.name, done.stdout.strip(), diffs / picture.name))
    if compared:
        print("%d of %d pictures changed" % (changed, compared))
    return changed > 0


def size_of(text):
    try:
        width, height = (int(n) for n in text.lower().split("x"))
        if 200 <= width <= 4000 and 200 <= height <= 4000:
            return width, height
    except ValueError:
        pass
    raise argparse.ArgumentTypeError("'%s' is no size such as 1000x760" % text)


def main():
    parser = argparse.ArgumentParser(prog="bk preview", add_help=False)
    parser.add_argument("scene", nargs="?")
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--dark", action="store_true")
    parser.add_argument("--light", action="store_true")
    parser.add_argument("--ios", action="store_true")
    parser.add_argument("--large-text", action="store_true")
    parser.add_argument("--size", type=size_of)
    parser.add_argument("--out")
    parser.add_argument("--baseline")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if not (GALLERY / "scenes.json").is_file():
        raise Stop("the gallery is in the BloodKit repository. Run './bin/bk preview' there.")
    if args.list:
        table = scenes()
        if args.json:
            print(json.dumps(table))
        else:
            for scene in table:
                print("%-10s %s" % (scene["id"], scene["shows"]))
        return 0
    if bool(args.scene) == args.all:
        parser.error("name one scene, or --all. 'bk preview --list' says which there are")
    if args.large_text and not args.ios:
        parser.error("--large-text is for --ios: the Mac has no text size")
    if args.out and not args.out.endswith(".png"):
        parser.error("--out must name a .png file")
    platform = "ios" if args.ios else "mac"
    chosen = [s for s in scenes() if not (args.ios and s.get("mac_only"))] if args.all else [find(args.scene)]
    if args.all:
        looks = [name for name in ("light", "dark") if getattr(args, name)] or ["light", "dark"]
    else:
        looks = ["dark" if args.dark else "light"]
        if args.dark and args.light:
            parser.error("one picture is light or dark. --all takes both")
    started = time.monotonic()
    bundle, home, built = app(platform)
    ready = time.monotonic()
    size = args.size or SIZES[platform]
    text = "largest" if args.large_text else "default"

    with tempfile.TemporaryDirectory(prefix=".shots.", dir=home) as tmp:
        def capture(scene):
            return shoot(platform, bundle, home, scene, looks, size, tmp, text)

        if args.all:
            # AppKit draws the glass in a covered child window differently. Finish
            # the main windows first, then shoot each sheet or popover on its own.
            with ThreadPoolExecutor(max_workers=4) as pool:
                jobs = {s["id"]: pool.submit(capture, s) for s in chosen if platform != "mac" or s["surface"] == "main"}
            taken = []
            for scene in chosen:  # preserve the contact sheet order
                job = jobs.get(scene["id"])
                taken.extend(job.result() if job else capture(scene))
        else:
            taken = capture(chosen[0])
        shots = home / "shots"
        shots.mkdir(exist_ok=True)
        kept = []
        for picture in taken:
            os.replace(picture, shots / picture.name)
            kept.append(shots / picture.name)
    out = pathlib.Path(args.out).expanduser().absolute() if args.out else kept[0]
    if args.all:
        out = pathlib.Path(args.out).expanduser().absolute() if args.out else home / "gallery.png"
        out.parent.mkdir(parents=True, exist_ok=True)
        labels = [part for p in kept for part in (p.stem.replace("-", " · "), str(p))]
        subprocess.run([contact_sheet(home), str(out), "Gallery · iPhone" if args.ios else "Gallery", "4", *labels], check=True)
    elif out != kept[0]:
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(kept[0], out)
    took = time.monotonic() - ready
    changed = compare(contact_sheet(home), kept, pathlib.Path(args.baseline).expanduser().absolute(), home / "diff") if args.baseline else False
    if args.json:
        print(json.dumps({"picture": str(out), "pictures": [str(p) for p in kept], "seconds": round(took, 3), "built": built, "changed": changed}))
    else:
        print("%s (%.2f s%s)" % (out, took, ", after %.0f s for the build" % (ready - started) if built else ""))
    return 1 if changed else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Stop as error:
        print("bk preview: %s" % error, file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.exit(130)
