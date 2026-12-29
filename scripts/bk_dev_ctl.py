#!/usr/bin/python3
"""bk inspect, bk a11y and bk act: looks into the app that `bk dev` runs, gives it input, and records what that moves.

The app answers through two files in the folder that it shares with the dev loop (BK_DEV_DIR). `req` is written in one
step, the app wakes up for it (bloodkit/dev/bloodkit_dev.m), and `res` comes back the same way. There is no socket and
no permission to ask for, and the app stays in the background.
"""
import argparse, fcntl, json, os, select, sys, time, uuid

NOFOLLOW = os.O_NOFOLLOW | os.O_CLOEXEC
VERBS = ("tap", "type", "scroll", "click", "drag")
DRAG_TIMEOUT = 12.0
CAPTURES = ("sck", "broker", "window")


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
        """`folder` is a path, or a descriptor of the folder."""
        try:
            self.fd = os.dup(folder) if isinstance(folder, int) else os.open(folder, os.O_RDONLY | os.O_DIRECTORY | NOFOLLOW)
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

    def move(self, name, path):
        """Takes a file of the app out of the folder."""
        data = self.read(name)
        if not data:
            raise Failed("the app wrote no " + name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        new = "%s.%d.new" % (path, os.getpid())
        with open(new, "wb") as f:
            f.write(data)
        os.replace(new, path)
        os.unlink(name, dir_fd=self.fd)

    def ask(self, op, timeout=3.0, queue=True, **more):
        """The first line of the answer as a dict, and the rest of it as text. Without `queue` only if nobody else asks now."""
        rid = uuid.uuid4().hex
        new = ".req-" + rid
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | (0 if queue else fcntl.LOCK_NB))
        except BlockingIOError:
            raise Failed("the app answers someone else")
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
    live = [n for n in names if n.startswith((platform + "-",) if platform else ("mac-", "ios-")) and (not app or n.partition("-")[2] == app) and is_running(os.path.join(base, n))]
    if not live:
        raise Failed("no app runs here. Start one with bk dev and wait until it says ready.")
    if len(live) > 1:
        raise Failed("several apps run: %s. Say which one with --platform and --app." % ", ".join(live))
    return os.path.join(base, live[0], "state")


NODE_KEYS = ("ref", "id", "role", "label", "value", "bounds", "frame", "enabled", "selected", "expanded", "pinned", "focused", "list")


def in_order(node):
    """The Mac's host has no order of its own for the keys."""
    return {k: node[k] for k in sorted(node, key=lambda k: NODE_KEYS.index(k) if k in NODE_KEYS else len(NODE_KEYS))}


def nodes_with(tree, name):
    return [dict(in_order(n), group=g["name"]) for g in tree["groups"] for n in g["nodes"] if name in (n["id"], n["ref"])]


def flat(tree):
    """`bk a11y --json`: the controls in a row. `frame` is x, y, width and height from the window's top left corner."""
    nodes = []
    for group in tree["groups"]:
        for n in group["nodes"]:
            n = dict(n, frame=n["bounds"])
            del n["bounds"]
            for key in ("value", "list"):
                if not n.get(key):
                    n.pop(key, None)
            nodes.append(dict(in_order(n), group=group["name"]))
    return {k: tree[k] for k in ("app", "page", "path", "sheet", "width", "height") if k in tree} | {"nodes": nodes}


def take_record(argv):
    """Takes --record OUT.png and --mp4 [OUT.mp4] out of the arguments of act, wherever they stand before a "--"."""
    rest, sheet, movie = [], None, None
    words = list(argv)
    while words:
        word = words.pop(0)
        if word == "--":
            rest += [word] + words
            break
        name, _, value = word.partition("=")
        if name == "--record":
            sheet = value or (words.pop(0) if words else "")
            if not sheet.endswith(".png"):
                raise Usage("bk act: error: --record needs the .png to write, as in bk act --record out.png click Save\n")
        elif name == "--mp4":
            movie = value or (words.pop(0) if words and words[0].endswith(".mp4") else True)
            if movie is not True and not movie.endswith(".mp4"):
                raise Usage("bk act: error: --mp4 writes a .mp4 file\n")
        else:
            rest.append(word)
    if movie and not sheet:
        raise Usage("bk act: error: --mp4 goes with --record OUT.png\n")
    return rest, sheet and os.path.abspath(sheet), os.path.abspath(movie) if isinstance(movie, str) else movie and os.path.abspath(sheet[:-4] + ".mp4")


def parser(root=None):
    common = Parser(add_help=False)
    common.add_argument("--root", default=root or os.getcwd(), help=argparse.SUPPRESS)
    common.add_argument("--platform", choices=["mac", "ios"], default="")
    common.add_argument("--app", default="", help="the name of the app's package, if several run")
    p = Parser(prog="bk", allow_abbrev=False)
    ops = p.add_subparsers(dest="op", required=True)
    inspect = ops.add_parser("inspect", parents=[common])
    inspect.add_argument("target", nargs="?", default="")
    a11y = ops.add_parser("a11y", parents=[common])
    a11y.add_argument("--json", action="store_true", help="the controls as JSON, with their frames")
    verbs = ops.add_parser("act").add_subparsers(dest="verb", required=True)
    for verb in VERBS:
        v = verbs.add_parser(verb, parents=[common])
        v.add_argument("target", help="a ref (@e4), an id, or a label that only one control has")
        if verb == "click":
            v.add_argument("--right", action="store_true", help="the right button. Prints what the menu has")
            v.add_argument("--double", action="store_true")
        if verb == "drag":
            v.add_argument("to")
            at = v.add_mutually_exclusive_group()
            at.add_argument("--before", action="store_true", help="let go at the upper edge of the target, and not in its middle")
            at.add_argument("--after", action="store_true", help="let go at its lower edge")
        v.add_argument("--show", action="store_true", help="print the outline of what is on screen then")
        if verb == "type":
            v.add_argument("text")
            v.add_argument("--submit", action="store_true", help="and press Return")
        if verb == "scroll":
            to = v.add_mutually_exclusive_group(required=True)
            to.add_argument("row", nargs="?", type=int, help="the row to put at the top, from 0")
            to.add_argument("--by", type=float, help="points to go down, or up if below 0")
    return p


def run(argv, root=None, env=os.environ, notes=None):
    """What the command prints. Failed and Usage say what went wrong, and `notes` gets what else there is to say."""
    sheet = movie = None
    if argv[:1] == ["act"]:
        argv, sheet, movie = take_record(argv)
    p = parser(root)
    opts = p.parse_args(argv)

    if sheet and opts.platform == "ios":
        raise Failed("--record is for the Mac's windows. For a simulator use xcrun simctl io booted recordVideo")
    control = Control(find_state(opts.root, opts.platform, opts.app, env))
    try:
        if sheet:
            return recorded(control, opts, p, sheet, movie, [] if notes is None else notes, env)
        return answer(control, opts, p)
    finally:
        control.close()


def act(control, opts, p):
    """Does it. Gives the head of the answer and, with --show, the outline then."""
    more = {"verb": opts.verb, "target": opts.target, "show": opts.show}
    if opts.verb == "type":
        more.update(text=opts.text, submit=opts.submit)
    if opts.verb == "scroll":
        if opts.row is not None and opts.row < 0:
            p.error("a row counts from 0. To go up, use --by")
        more.update(row=-1 if opts.row is None else opts.row, by=opts.by or 0.0)
    if opts.verb == "click":
        more.update(right=opts.right, double=opts.double)
    if opts.verb == "drag":
        more.update(to=opts.to, at="before" if opts.before else "after" if opts.after else "")
    return control.ask("act", timeout=DRAG_TIMEOUT if opts.verb == "drag" else 3.0, **more)


def said(verb, head):
    """One line for what the mouse did. `hit` is the class of the view that got it."""
    def name(node):
        return "%s %s %s" % (node["role"], json.dumps(node["label"] or node["id"], ensure_ascii=False), node["ref"])
    if "target" not in head or verb not in ("click", "drag"):
        return ""
    line = ("dragged %s to %s" % (name(head["target"]), name(head["to"])) if "to" in head
            else "clicked %s at %s" % (name(head["target"]), ",".join("%g" % v for v in head["at"])))
    menu = "".join("\n- " + item for item in head.get("menu", []))
    return "%s, on %s%s\n" % (line, head["hit"], "\nmenu:" + menu if menu else "")


def title(opts):
    return " ".join([opts.verb, opts.target] + ([opts.to] if opts.verb == "drag" else []))


def what(opts, head):
    """What was done, for the JSON. `hit` is the class of the view that got the click."""
    return {"verb": opts.verb, **{k: head[k] for k in ("target", "to", "at", "hit", "menu") if k in head}}


def capture(env):
    """How to record, for the app: BK_RECORD_CAPTURE allows one way alone, and BK_VISUAL_BROKER=0 takes the broker out."""
    way = env.get("BK_RECORD_CAPTURE", "")
    if way and way not in CAPTURES:
        raise Failed("BK_RECORD_CAPTURE is sck, broker or window, not " + way)
    return {"capture": way, "broker": env.get("BK_VISUAL_BROKER", "")}


def recorded(control, opts, p, sheet, movie, notes, env):
    """`bk act --record`: the changed frames of an action as one PNG, and what is to be known of it as JSON."""
    control.ask("record", timeout=12.0, do="start", title=title(opts), mp4=bool(movie), **capture(env))
    done = False
    try:
        head, outline = act(control, opts, p)
        summary = json.loads(control.ask("record", timeout=40.0, do="stop")[1])
        done = True
    finally:
        if not done:
            try:
                control.ask("record", do="cancel")
            except Failed:
                pass  # what went wrong first is what there is to say
    out = keep(control, sheet, movie, summary, notes)
    out["action"] = what(opts, head)
    if opts.show:
        out["outline"] = outline
    return json.dumps(out, ensure_ascii=False, indent=1) + "\n"


def keep(control, sheet, movie, summary, notes):
    """Moves what the app recorded to where it was asked for."""
    out = {"sheet_path": sheet}
    control.move("record.png", sheet)
    if movie:
        control.move("record.mp4", movie)
        out["mp4_path"] = movie
    for key in ("capture_mode", "frames_captured", "frames_changed", "frames_shown", "duration_ms", "last_change_ms", "note"):
        if key in summary:
            out[key] = summary[key]
    if "note" in out:
        notes.append(out["note"])
    return out


def answer(control, opts, p):
    if opts.op == "act":
        head, outline = act(control, opts, p)
        return said(opts.verb, head) + outline
    if opts.op == "a11y" and opts.json:
        return json.dumps(flat(json.loads(control.ask("inspect")[1])), ensure_ascii=False, indent=1) + "\n"
    body = control.ask(opts.op)[1]
    if opts.op == "inspect":
        tree = json.loads(body)
        if opts.target:
            tree = nodes_with(tree, opts.target)
            if not tree:
                raise Failed('nothing on screen has the id or ref "%s"' % opts.target)
        else:
            for group in tree["groups"]:
                group["nodes"] = [in_order(n) for n in group["nodes"]]
        body = json.dumps(tree, ensure_ascii=False, indent=1) + "\n"
    return body


def main(argv=None):
    argv, root, notes = sys.argv[1:] if argv is None else argv, None, []
    if argv[:1] == ["--root"]:
        root, argv = argv[1], argv[2:]
    try:
        sys.stdout.write(run(argv, root, notes=notes))
        for note in notes:
            print("bk: note: " + note, file=sys.stderr)
    except Failed as e:
        print("bk: %s" % e, file=sys.stderr)
        return 1
    except Usage as e:
        sys.stderr.write(str(e))
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
