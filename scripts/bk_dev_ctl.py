#!/usr/bin/python3
"""bk inspect, bk a11y and bk act: looks into the app that `bk dev` runs, and gives it input.

The app answers through two files in the folder that it shares with the dev loop (BK_DEV_DIR). `req` is written in one
step, the app wakes up for it (bloodkit/dev/bloodkit_dev.m), and `res` comes back the same way. There is no socket and
no permission to ask for, and the app stays in the background.
"""
import argparse, fcntl, json, os, select, sys, time, uuid

NOFOLLOW = os.O_NOFOLLOW | os.O_CLOEXEC


class Failed(Exception):
    """What went wrong, for the person or agent who asked."""


class Usage(Exception):
    """A wrong call, with what argparse would have printed."""


class Parser(argparse.ArgumentParser):
    # bkd runs this in its own process, so nothing here may write to stderr or exit.
    def error(self, message):
        raise Usage("%s%s: error: %s\n" % (self.format_usage(), self.prog, message))


class Control:
    """The state folder of one running app, held open like the app itself holds it."""

    def __init__(self, folder):
        try:
            self.fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | NOFOLLOW)
        except OSError as e:
            raise Failed("cannot open %s: %s" % (folder, e.strerror))
        # One question at a time, whoever asks
        self.lock = os.open("ctl.lock", os.O_RDWR | os.O_CREAT | NOFOLLOW, 0o600, dir_fd=self.fd)
        self.queue = select.kqueue()
        self.queue.control([select.kevent(self.fd, select.KQ_FILTER_VNODE, select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                                          select.KQ_NOTE_WRITE)], 0)

    def close(self):
        self.queue.close()
        os.close(self.lock)
        os.close(self.fd)

    def read(self, name):
        try:
            with os.fdopen(os.open(name, os.O_RDONLY | NOFOLLOW, dir_fd=self.fd), "rb") as f:
                return f.read()
        except FileNotFoundError:
            return b""

    def ask(self, op, timeout=3.0, **more):
        """The first line of the answer as a dict, and the rest of it as text."""
        rid = uuid.uuid4().hex
        new = ".req-" + rid
        fcntl.flock(self.lock, fcntl.LOCK_EX)
        try:
            with os.fdopen(os.open(new, os.O_WRONLY | os.O_CREAT | os.O_EXCL | NOFOLLOW, 0o600, dir_fd=self.fd), "wb") as f:
                f.write(json.dumps(dict(more, id=rid, op=op)).encode())
            os.replace(new, "req", src_dir_fd=self.fd, dst_dir_fd=self.fd)
            give_up = time.monotonic() + timeout
            while True:
                head, _, body = self.read("res").partition(b"\n")
                if head:
                    head = json.loads(head)
                    if head["id"] == rid:
                        break
                left = give_up - time.monotonic()
                if left <= 0:
                    raise Failed("the app did not answer in %g s. Is it still running, and did this bk dev build it?" % timeout)
                self.queue.control(None, 8, left)
        finally:
            fcntl.flock(self.lock, fcntl.LOCK_UN)
        if not head["ok"]:
            raise Failed(head["error"])
        return head, body.decode("utf-8", "replace")


def is_running(folder):
    try:
        with open(os.path.join(folder, "lock"), encoding="ascii", errors="replace") as f:
            os.kill(int(f.read()), 0)
        return os.path.exists(os.path.join(folder, "state", "ready"))
    except (OSError, ValueError):
        return False


def find_state(root, platform, app, env=os.environ):
    if env.get("BK_DEV_DIR"):
        return os.path.join(root, env["BK_DEV_DIR"])
    base = os.path.join(root, "build", ".dev")
    names = sorted(os.listdir(base)) if os.path.isdir(base) else []
    live = [n for n in names if n.startswith(platform) and (not app or n.partition("-")[2] == app) and is_running(os.path.join(base, n))]
    if not live:
        raise Failed("no app runs here. Start one with bk dev and wait until it says ready.")
    if len(live) > 1:
        raise Failed("several apps run: %s. Say which one with --platform and --app." % ", ".join(live))
    return os.path.join(base, live[0], "state")


def nodes_with(tree, name):
    return [dict(n, group=g["name"]) for g in tree["groups"] for n in g["nodes"] if name in (n["id"], n["ref"])]


def run(argv, root=None, env=os.environ):
    """What the command prints. Failed and Usage say what went wrong."""
    common = Parser(add_help=False)
    common.add_argument("--root", default=root or os.getcwd(), help=argparse.SUPPRESS)
    common.add_argument("--platform", choices=["mac", "ios"], default="")
    common.add_argument("--app", default="", help="the name of the app's package, if several run")
    p = Parser(prog="bk", allow_abbrev=False)
    ops = p.add_subparsers(dest="op", required=True)
    inspect = ops.add_parser("inspect", parents=[common])
    inspect.add_argument("target", nargs="?", default="")
    ops.add_parser("a11y", parents=[common])
    verbs = ops.add_parser("act").add_subparsers(dest="verb", required=True)
    for verb in ("tap", "type", "scroll"):
        v = verbs.add_parser(verb, parents=[common])
        v.add_argument("target")
        v.add_argument("--show", action="store_true", help="print the outline of what is on screen then")
        if verb == "type":
            v.add_argument("text")
            v.add_argument("--submit", action="store_true", help="and press Return")
        if verb == "scroll":
            to = v.add_mutually_exclusive_group(required=True)
            to.add_argument("row", nargs="?", type=int, help="the row to put at the top, from 0")
            to.add_argument("--by", type=float, help="points to go down, or up if below 0")
    opts = p.parse_args(argv)

    control = Control(find_state(opts.root, opts.platform, opts.app, env))
    try:
        return answer(control, opts, p)
    finally:
        control.close()


def answer(control, opts, p):
    if opts.op == "act":
        more = {"verb": opts.verb, "target": opts.target, "show": opts.show}
        if opts.verb == "type":
            more.update(text=opts.text, submit=opts.submit)
        if opts.verb == "scroll":
            if opts.row is not None and opts.row < 0:
                p.error("a row counts from 0. To go up, use --by")
            more.update(row=-1 if opts.row is None else opts.row, by=opts.by or 0.0)
        return control.ask("act", **more)[1]
    body = control.ask(opts.op)[1]
    if opts.op == "inspect":
        tree = json.loads(body)
        if opts.target:
            tree = nodes_with(tree, opts.target)
            if not tree:
                raise Failed('nothing on screen has the id or ref "%s"' % opts.target)
        body = json.dumps(tree, ensure_ascii=False, indent=1) + "\n"
    return body


def main(argv=None):
    try:
        sys.stdout.write(run(sys.argv[1:] if argv is None else argv))
    except Failed as e:
        print("bk: %s" % e, file=sys.stderr)
        return 1
    except Usage as e:
        sys.stderr.write(str(e))
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
