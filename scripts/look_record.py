#!/usr/bin/python3
"""Behind `bk look mac --record`: how the app moves while it starts, or while --act does something to it, as one PNG with
every changed frame and its time.

It builds and starts the app as the dev loop does (dev_loop.py), once and in a folder of its own, because the code that
records and takes input is only in that build (bloodkit/dev). A `bk dev` that runs is left alone. The app gets an empty home
folder, stays behind the other windows, and has ended when this ends.
"""
import argparse, contextlib, io, json, os, re, shlex, shutil, signal, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bk_dev_ctl, dev_loop
from bk_dev_ctl import Failed, Usage

LONGEST = 30.0


class Take(dev_loop.Loop):
    FOLDER = "look-%s-%s"
    NAME = "bk look %s --record"

    def stop_app(self):
        self.device.stop()  # nothing goes on from here


def seconds(text):
    value = float(text)
    if not 0 < value <= LONGEST:
        raise ValueError
    return value


def parse(argv):
    p = bk_dev_ctl.Parser(prog="bk look mac", allow_abbrev=False)
    p.add_argument("--record", nargs="?", type=seconds, const=0.0, default=0.0, metavar="SECS")
    p.add_argument("--act", action="append", default=[], metavar="ACTION")
    p.add_argument("--mp4", nargs="?", const=True)
    p.add_argument("--scene", default="")
    p.add_argument("--out", default="")
    p.add_argument("--out-dir", default="")
    p.add_argument("--workspace", default="")
    p.add_argument("--app", default="")
    p.add_argument("--name", default="")
    p.add_argument("--bundle-id", default="")
    p.add_argument("--accent", default="")
    p.add_argument("--release", action="store_true")
    opts = p.parse_args(argv)
    acts = []
    for text in opts.act:
        try:
            words = shlex.split(text)
        except ValueError as e:
            p.error("--act %s: %s" % (text, e))
        acts.append(bk_dev_ctl.parser().parse_args(["act"] + words))
    opts.out = os.path.abspath(opts.out or os.path.join(opts.out_dir or os.path.join(dev_loop.ROOT, "build"), "look", "motion-mac.png"))
    if not opts.out.endswith(".png"):
        p.error("--out must name a .png file")
    if opts.mp4 is True:
        opts.mp4 = opts.out[:-4] + ".mp4"
    if opts.mp4 and not opts.mp4.endswith(".mp4"):
        p.error("--mp4 writes a .mp4 file")
    return opts, acts


def in_front():
    """The bundle id of the app in front."""
    asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    out = subprocess.run(["lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True).stdout if asn else ""
    found = re.search(r'=\s*"([^"]*)"', out)
    return found.group(1) if found else ""


def record(loop, opts, acts, notes):
    control = bk_dev_ctl.Control(loop.state)
    p = bk_dev_ctl.parser()
    name = loop.opts.name + (" · " + opts.scene if opts.scene else "")
    done = []
    try:
        if acts:
            control.ask("record", timeout=12.0, do="start", settle=True, mp4=bool(opts.mp4), **bk_dev_ctl.capture(os.environ))
        for i, act in enumerate(acts):
            if i:
                control.ask("record", timeout=8.0, do="settle")
            done.append(bk_dev_ctl.what(act, bk_dev_ctl.act(control, act, p)[0]))
        title = "%s · %s" % (name, ", ".join(bk_dev_ctl.title(a) for a in acts) or "start")
        summary = json.loads(control.ask("record", timeout=opts.record + 40.0, do="stop", secs=opts.record, title=title)[1])
        out = bk_dev_ctl.keep(control, opts.out, opts.mp4 and os.path.abspath(opts.mp4), summary, notes)
    finally:
        control.close()
    if opts.scene:
        out["scene"] = opts.scene
    if done:
        out["actions"] = done
    return out


def main():
    dev_loop.ROOT = os.path.realpath(os.environ.get("BK_WORKSPACE_ROOT") or dev_loop.ROOT)
    try:
        opts, acts = parse(sys.argv[1:])
    except Usage as e:
        sys.stderr.write(str(e))
        return 2
    if opts.workspace:
        dev_loop.ROOT = os.path.realpath(opts.workspace)

    def leave(sig, _frame):
        raise SystemExit(128 + sig)

    signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
    for sig in signals:
        signal.signal(sig, leave)
    home = tempfile.mkdtemp(prefix="bk_look.")
    said, notes, loop, before = io.StringIO(), [], None, in_front()
    try:
        bk_dev_ctl.capture(os.environ)  # says what is wrong before anything is built
        os.mkdir(os.path.join(home, "Library"))
        started = time.monotonic()
        with contextlib.redirect_stdout(said):
            loop = Take(argparse.Namespace(platform="mac", app=opts.app, name=opts.name, bundle_id=opts.bundle_id, accent=opts.accent,
                                           udid=None, background_audio=False, framework=[], resource=[], bloodkit=None, once=True,
                                           release=opts.release, reset_state=True, foreground=False, folder=os.getcwd()))
            loop.app_env = {"CFFIXED_USER_HOME": home}
            os.environ.pop("BK_LOOK_SCENE", None)
            if opts.scene:
                loop.app_env["BK_LOOK_SCENE"] = opts.scene
            if not acts:
                loop.app_env["BK_DEV_RECORD"] = "mp4" if opts.mp4 else "1"
            if loop.run() != 0:
                raise Failed("the app could not be built and started:\n" + said.getvalue().rstrip())
            print("Started %s in %.1f s" % (loop.opts.name, time.monotonic() - started), file=sys.stderr)
            try:
                out = record(loop, opts, acts, notes)
            except Failed as e:
                if loop.watch_app():
                    raise
                raise Failed("%s\n%s" % (e, said.getvalue().rstrip()))
            if in_front() == loop.opts.bundle_id != before:
                raise Failed("%s came to the front." % loop.opts.name)
        print(json.dumps(out, ensure_ascii=False, indent=1))
        for note in notes:
            print("bk look: note: " + note, file=sys.stderr)
        return 0
    except (Failed, dev_loop.Stop) as e:
        print("bk look: %s" % e, file=sys.stderr)
        return 1
    finally:
        for sig in signals:
            signal.signal(sig, signal.SIG_IGN)
        if loop:
            with contextlib.redirect_stdout(said):
                loop.close()
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
