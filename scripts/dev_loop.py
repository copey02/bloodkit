#!/usr/bin/python3
"""The dev loop behind scripts/dev.sh.

It looks at the sources a few times a second. When they differ from what it built last, it copies them to a
workspace of its own, builds there, and restarts the app. That is all it remembers, so the order of saves,
failures and restarts doesn't matter.

- The copy (build/.dev/<platform>-<package>/copy; blood skips folders with a dot) is what gets built. Nothing is ever written among the app's own
  sources, so build-mac.sh, build-ios.sh and `blood test` can run at any moment, and only the copy has the dev code
  (bloodkit/dev) in it.
- The app and this loop talk through files in build/.dev/<platform>-<package>/state, see bloodkit/dev/bloodkit_dev.m.
- When this process ends, however it ends, the lock is free (it is a flock) and the app quits by itself.
"""
import argparse, fcntl, glob, json, os, plistlib, re, signal, stat, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bk_dev_ctl
from bk_app import Stop, Workspace, app_settings, ignore_in_git, kit_folder, private_folder, read

# Resolved last, so that an app whose scripts/ is a link keeps its own root.
ROOT = os.path.realpath(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LOOK_EVERY = 0.08   # seconds between two looks at the sources, each of which takes about 5 ms
LOOK_IDLE = 0.15    # the same when nothing was saved for LOOK_LONG seconds
LOOK_LONG = 120.0
QUIET = 0.04        # a save is over when two looks this far apart find the same


def say(text):
    try:
        print("[dev] " + text, flush=True)
    except OSError:
        pass  # the terminal is gone; the signal that says so is on its way


class Folder:
    """A folder that the loop writes to, held open. Its files are reached through it and not by their paths, so a link that
    takes the place of the folder, or of one above it, is never followed: not while a build runs, and not at the end."""
    def __init__(self, path):
        self.path, self.fd = path, -1

    def take(self):
        """Opens the folder that is at the path now, by way of real folders only."""
        fd = os.open(ROOT, os.O_RDONLY | os.O_DIRECTORY)
        try:
            for part in os.path.relpath(self.path, ROOT).split(os.sep):
                above, fd = fd, os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                os.close(above)
        except OSError:
            os.close(fd)
            raise
        if self.fd >= 0:
            os.close(self.fd)
        self.fd = fd
        for f in os.listdir(fd):
            try:
                mode = os.stat(f, dir_fd=fd, follow_symlinks=False).st_mode
            except FileNotFoundError:
                continue  # The app may have renamed its temporary file to state.json.
            if stat.S_ISLNK(mode):
                self.remove(f)

    def open(self, name, mode):
        def opener(name, flags):
            return os.open(name, flags | os.O_NOFOLLOW | os.O_CLOEXEC, 0o644, dir_fd=self.fd)
        return open(name, mode, opener=opener)

    def read(self, name):
        try:
            with self.open(name, "rb") as f:
                return f.read().decode("utf-8", "replace")
        except OSError:
            return ""

    def write(self, name, text):
        """In one step: a reader sees the old text or the new one."""
        self.remove(name + ".new")
        with self.open(name + ".new", "xb") as f:
            f.write(text.encode("utf-8", "replace"))
        os.replace(name + ".new", name, src_dir_fd=self.fd, dst_dir_fd=self.fd)

    def remove(self, name):
        try:
            os.unlink(name, dir_fd=self.fd)
        except FileNotFoundError:
            pass

    def has(self, name):
        try:
            return stat.S_ISREG(os.stat(name, dir_fd=self.fd, follow_symlinks=False).st_mode)
        except OSError:
            return False


def running(pid):
    if pid <= 0:
        return False  # kill(0) asks for this process's own group, and always finds it
    try:
        os.kill(pid, 0)
        return True
    except (ProcessLookupError, PermissionError):
        return False


# --- What to build ---

def choose_app(opts, found):
    """The folder of the app, relative to ROOT. Fills in the settings that weren't given."""
    apps = [f for f, n in found.items() if n != "bloodkit"]
    settings = app_settings(ROOT, opts.platform)
    named = os.path.normpath(settings.get("app", "."))
    if opts.app:
        for base in (opts.folder, ROOT):
            app = os.path.relpath(os.path.join(base, opts.app), ROOT)
            if app in found:
                break
        else:
            raise Stop("%s is no package of this workspace. There are: %s" % (opts.app, ", ".join(apps)))
    elif named in found:
        app = named
    elif os.path.lexists(os.path.join(ROOT, "bk.json")):
        raise Stop('bk.json: "app" names %s, which is no package of this workspace. There are: %s' % (named, ", ".join(apps)))
    else:
        # An app has init_data. A package that is only shared by apps doesn't.
        app = next((f for f in apps if not f.startswith("examples/") and has_app_code(f)), None)
        if app is None:
            raise Stop("no app found. Name it with --app, one of: " + ", ".join(apps))
    if named != app:
        settings = {}
    pkg = found[app]
    opts.name = opts.name or settings.get("name") or "".join(w.capitalize() for w in pkg.split("_"))
    opts.bundle_id = opts.bundle_id or settings.get("bundle_id") or "dev.bloodkit." + pkg.replace("_", "-")
    opts.accent = opts.accent or settings.get("accent") or ""
    opts.display_name = settings.get("display_name") or opts.name
    opts.background_audio = opts.background_audio or settings.get("background_audio", False)
    opts.framework = settings.get("frameworks", []) + opts.framework
    # Not among the packages, so the build takes them from their own place.
    opts.icon = os.path.join(ROOT, settings.get("icon") or "assets/icon.svg")
    opts.entitlements = os.path.join(ROOT, settings["entitlements"]) if "entitlements" in settings else ""
    opts.resource = [os.path.join(ROOT, r) for r in settings.get("resources", [])] + [os.path.join(opts.folder, r) for r in opts.resource]
    return app


def has_app_code(folder):
    return any(re.search(r"\bfn\s+init_data\s*\(", read(f))
               for f in glob.glob(os.path.join(ROOT, folder, "src", "**", "*.blood"), recursive=True))


# --- The app on the Mac and in the simulator ---

class MacApp:
    where = "on this Mac"

    def __init__(self, opts):
        self.proc = None

    def start(self, bundle, opts, env, log, log_path):
        with open(os.path.join(bundle, "Contents", "Info.plist"), "rb") as f:
            binary = os.path.join(bundle, "Contents", "MacOS", plistlib.load(f)["CFBundleExecutable"])
        # In the background: the app must never come in front of the editor. --foreground opts out.
        background = "1" if not getattr(opts, "foreground", False) else "0"
        self.proc = subprocess.Popen([binary], env=dict(os.environ, BK_BACKGROUND=background, **env), start_new_session=True,
                                     stdin=subprocess.DEVNULL, stdout=log, stderr=log)

    def ended(self):
        """None while the app runs, else how it ended."""
        code = self.proc.poll()
        if code is None:
            return None
        return "crashed (%s)" % signal.Signals(-code).name if code < 0 else "quit" if code == 0 else "quit with code %d" % code

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(2)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        self.proc = None


def simulator_kind(device):
    return device.get("deviceTypeIdentifier") or device["name"]


def is_iphone(device):
    return "iPhone" in simulator_kind(device)


def list_ios_simulators(simctl_data):
    """Return available user devices in simctl order, with the rank used for automatic selection."""
    def version(text):
        return tuple(map(int, re.findall(r"[0-9]+", text)))

    devices = []
    for runtime, group in simctl_data["devices"].items():
        if not runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):
            continue
        for device in group:
            # BloodKit's test devices can also be named "Clone 1 of BKCheck ...".
            if device.get("isAvailable") is not True or re.search("BKCheck|BKAll", device["name"]):
                continue
            booted = device["state"] == "Booted"
            kind = simulator_kind(device)
            ordinary = is_iphone(device) and "Duo" not in kind and "Fold" not in kind
            rank = (booted, ordinary, version(runtime), version(kind), device["udid"])
            devices.append((booted, ordinary, rank, device))
    return devices


def highest_ranked_device(candidates):
    return max(candidates, key=lambda item: item[0])[1]


def select_ios_simulator(simctl_data, udid="", allow_boot=False):
    """Return the chosen device and the number of booted matches. Only run may boot a device."""
    candidates = []
    booted_count = 0
    for booted, ordinary, rank, device in list_ios_simulators(simctl_data):
        if udid:
            if device["udid"].lower() != udid.lower():
                continue
            if not booted and not allow_boot:
                raise Stop("iOS simulator %s is not booted. Start it first or use bk run ios." % device["udid"])
            return device, int(booted)
        if booted or (allow_boot and ordinary):
            candidates.append((rank, device))
            booted_count += int(booted)

    if udid:
        raise Stop("No available iOS simulator with UDID " + udid)
    if not candidates:
        if allow_boot:
            raise Stop("No booted iOS simulator or available ordinary iPhone. Run bk doctor.")
        raise Stop("No booted iOS simulator. Start one with xcrun simctl boot <UDID> or see bk doctor.")
    return highest_ranked_device(candidates), booted_count


def choose_ios_simulator(udid, allow_boot=False):
    try:
        out = subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"],
                             capture_output=True, text=True, check=True)
        return select_ios_simulator(json.loads(out.stdout), udid, allow_boot)
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError, AttributeError):
        raise Stop("Cannot read simulator devices. Run bk doctor.")


class SimulatorApp:
    def __init__(self, opts):
        self.udid, self.where = self.choose(opts.udid)
        self.bundle_id, self.pid = "", 0

    @staticmethod
    def choose(udid):
        device, count = choose_ios_simulator(udid)
        if count > 1:
            say("%d simulators are running. Another one: --udid <UDID>" % count)
        return device["udid"], "in the simulator %s (%s)" % (device["name"], device["udid"])

    def simctl(self, *args, **more):
        out = subprocess.run(["xcrun", "simctl"] + list(args), capture_output=True, text=True, **more)
        if out.returncode != 0:
            raise Stop("simctl %s failed: %s" % (args[0], (out.stderr or out.stdout).strip()))
        return out.stdout

    def start(self, bundle, opts, env, log, log_path):
        self.bundle_id = opts.bundle_id
        self.simctl("install", self.udid, bundle)
        env = {"SIMCTL_CHILD_" + k: v for k, v in env.items()}
        out = self.simctl("launch", "--terminate-running-process", "--stdout=" + log_path, "--stderr=" + log_path,
                          self.udid, self.bundle_id, env=dict(os.environ, **env))
        m = re.search(r": (\d+)", out)
        if not m or int(m.group(1)) <= 0:
            raise Stop("simctl started %s but named no process: %s" % (self.bundle_id, out.strip() or "it said nothing"))
        self.pid = int(m.group(1))

    def ended(self):
        return None if running(self.pid) else "ended"

    def stop(self):
        if self.pid:
            self.pid = 0
            subprocess.run(["xcrun", "simctl", "terminate", self.udid, self.bundle_id], capture_output=True)


# --- The loop ---

class Loop:
    FOLDER = "%s-%s"        # in build/.dev, for the platform and the package
    NAME = "dev.sh %s"
    app_env = {}            # what else the app finds in its environment

    def __init__(self, opts):
        self.given = opts       # as typed; the rest comes from the run script, which may change
        self.opts = opts = argparse.Namespace(**vars(opts))
        self.workspace = Workspace(ROOT, kit_folder(opts.bloodkit) if opts.bloodkit else "", dev=True)
        self.app_dir = choose_app(opts, self.workspace.members)
        if not os.path.exists(os.path.join(self.workspace.kit_source, "dev", "dev_hooks.blood.in")):
            raise Stop("this workspace's BloodKit has no dev code (bloodkit/dev). Update it.")
        self.dir = os.path.join(ROOT, "build", ".dev", self.FOLDER % (opts.platform, self.workspace.members[self.app_dir]))
        self.copy = os.path.join(self.dir, "copy")
        self.state = os.path.join(self.dir, "state")
        self.files, self.state_files = Folder(self.dir), Folder(self.state)
        self.keep_inside()
        self.build = None       # the running build
        self.app = None         # the running app
        self.copied = {}
        self.log_read = 0
        self.lock()
        ignore_in_git(os.path.dirname(self.dir))
        self.end_old_build()
        self.state_files.remove("error.txt")
        if opts.reset_state:
            self.state_files.remove("state.json")
            self.state_files.remove("refs.json")
        self.device = MacApp(opts) if opts.platform == "mac" else SimulatorApp(opts)

    def keep_inside(self):
        """What the loop writes stays in its own folders. Looked at around each build: they can become links at any time."""
        for name in ("copy", "state"):
            private_folder(ROOT, "build", ".dev", os.path.basename(self.dir), name)
        self.files.take()
        self.state_files.take()

    def is_inside(self):
        try:
            self.keep_inside()
            return True
        except (Stop, OSError) as e:
            say("error: %s" % e)  # nothing can be written for the app to show
            return False

    def look(self):
        """Every file the build uses, and those outside of the packages that its settings name."""
        o = self.opts
        return self.workspace.look([os.path.join(ROOT, "bk.json"), o.icon] + ([o.entitlements] if o.entitlements else []) + o.resource)

    def lock(self):
        self.lock_file = self.files.open("lock", "a+")
        try:
            fcntl.flock(self.lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Stop("%s already runs for this app (process %s). Stop it with Ctrl+C in its terminal."
                       % (self.NAME % self.opts.platform, self.files.read("lock").strip() or "unknown"))
        self.lock_file.truncate(0)
        self.lock_file.write("%d\n" % os.getpid())
        self.lock_file.flush()

    def end_old_build(self):
        """A build outlives a loop that was killed the hard way, and two builds in one folder disturb each other."""
        pid = self.files.read("build.pid").strip()
        if pid.isdigit():
            ps = subprocess.run(["ps", "-axo", "pgid=,command="], capture_output=True, text=True).stdout
            if any(l.split(None, 1)[0] == pid and self.copy in l for l in ps.splitlines() if l.strip()):
                end_group(int(pid))
        self.files.remove("build.pid")

    def run(self):
        built, saved = None, time.monotonic()
        while True:
            seen = self.look()
            if stamps(seen) != built:
                seen, saved = self.wait_for_quiet(seen), time.monotonic()
                built = stamps(seen)
                done = self.make(seen)
                if done is None:
                    built = None
                elif self.opts.once:
                    return 0 if done else 1
            self.watch_app()
            time.sleep(LOOK_EVERY if time.monotonic() - saved < LOOK_LONG else LOOK_IDLE)

    def wait_for_quiet(self, seen):
        """An editor's save takes several steps, and so does a git checkout. Wait until a look finds nothing new."""
        while True:
            time.sleep(QUIET)
            again = self.look()
            if stamps(again) == stamps(seen):
                return again
            seen = again

    def make(self, seen):
        """Builds what was seen and starts it. False if that failed, None if the sources changed on the way."""
        started = time.monotonic()
        if not self.is_inside():
            return False
        try:
            changed = self.workspace.refresh()
            if self.app_dir not in self.workspace.members:
                raise Stop("workspace.blood no longer names a package in %s" % self.app_dir)
            if changed:
                self.copied = {}  # another BloodKit can be in the same place
                return None  # look again, at the right folders
            now = argparse.Namespace(**vars(self.given))
            if choose_app(now, self.workspace.members) == self.app_dir:
                watched, self.opts = vars(self.opts), now
                if any(watched[key] != getattr(now, key) for key in ("icon", "entitlements", "resource")):
                    return None  # and here at the right files
            self.workspace.update_copy(seen, self.copy, self.copied)
        except FileNotFoundError:
            return None  # went away while it was copied
        except (Stop, OSError) as e:
            self.show_error("error: %s" % e)
            return False
        ok, out = self.run_build()
        if not self.is_inside():
            return False
        if stamps(self.look()) != stamps(seen):
            return None  # saved again during the build: that one counts
        if not ok:
            self.show_error(out)
            return False
        took = time.monotonic() - started
        try:
            self.stop_app()
            self.state_files.remove("ready")
            self.state_files.remove("error.txt")
            self.log_read = 0
            env = {"BK_DEV_DIR": self.state, "BK_DEV_PID": str(os.getpid()), **self.app_env}
            if os.environ.get("BK_DEV_WARN"):
                env["BK_DEV_WARN"] = os.environ["BK_DEV_WARN"]
            self.files.remove("app.log")
            self.keep_inside()  # the simulator and the app take paths
            with self.files.open("app.log", "xb") as log:
                self.device.start(self.bundle(), self.opts, env, log, os.path.join(self.dir, "app.log"))
            self.app = self.device
        except (Stop, OSError) as e:
            say("could not start the app: %s" % e)
            return False
        return self.wait_for_frame(started, took, seen)

    def stop_app(self):
        """Ends the app. Before that it writes down what was typed last, unless it hangs."""
        if self.app and self.state_files.has("ready"):
            try:
                control = bk_dev_ctl.Control(self.state_files.fd)
                try:
                    control.ask("flush", timeout=0.5, queue=False)
                finally:
                    control.close()
            except (bk_dev_ctl.Failed, OSError, ValueError, KeyError):
                pass
        self.device.stop()
        self.app = None

    def bundle(self):
        out = os.path.join(self.copy, "build")
        return os.path.join(out, self.opts.name + ".app") if self.opts.platform == "mac" else os.path.join(out, "ios-sim", self.opts.name + ".app")

    def run_build(self):
        o = self.opts
        cmd = [os.path.join(self.copy, "scripts", "build-%s.sh" % o.platform), "--app", os.path.join(self.copy, self.app_dir),
               "--name", o.name, "--bundle-id", o.bundle_id]
        cmd += ["--dev-release" if o.release else "--dev"]
        cmd += ["--accent", o.accent] if o.accent else []
        if o.platform == "ios":
            cmd += ["--sim", "--display-name", o.display_name, "--icon", o.icon, "--bloodkit-dir", os.path.join(self.copy, self.workspace.kit)]
            cmd += ["--entitlements", o.entitlements] if o.entitlements else []
            for name in o.framework:
                cmd += ["--framework", name]
            for path in o.resource:
                cmd += ["--resource", path]
            if o.background_audio:
                cmd.append("--background-audio")
        self.files.remove("build.log")
        with self.files.open("build.log", "x+b") as out:
            self.build = subprocess.Popen(["/bin/bash"] + cmd, cwd=self.copy, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
            self.files.write("build.pid", "%d\n" % self.build.pid)
            while self.build.poll() is None:
                self.watch_app()
                time.sleep(0.02)
            ok = self.build.returncode == 0
            self.build = None
            self.files.remove("build.pid")
            out.seek(0)
            return ok, out.read().decode("utf-8", "replace")

    def show_error(self, out):
        out = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", out).replace(self.copy + "/", "")
        lines = [l.rstrip() for l in out.splitlines() if l.strip() and not re.match(r"\[\d/\d\] ", l)]
        place = re.search(r"[\w./-]+\.\w+:\d+:\d+", "\n".join(lines))
        if self.app:
            self.state_files.write("error.txt", "\n".join(([place.group(0)] if place else ["The build failed"]) + lines[:22]) + "\n")
        say("BUILD FAILED. " + ("The app goes on running and shows the error." if self.app else "Nothing to start yet: fix it and save."))
        for l in lines:
            print("  " + l)

    def wait_for_frame(self, started, took, seen):
        """True when it is there, False if it never comes, None if the sources changed first: an app that hangs in
        its first frame is repaired by a save, which must not wait for the end of this."""
        look_at = time.monotonic() + LOOK_EVERY
        give_up = time.monotonic() + 20  # from here: to install and start it can take a simulator longer than that
        while time.monotonic() < give_up:
            if time.monotonic() > look_at:
                look_at = time.monotonic() + LOOK_EVERY
                if stamps(self.look()) != stamps(seen):
                    return None
            if self.state_files.has("ready"):
                say("ready in %.1f s (build %.1f s) %s" % (time.monotonic() - started, took, self.device.where))
                self.watch_app()
                return True
            if not self.watch_app():
                if self.state_files.has("state.json"):
                    say("If it is the kept state that upsets it: start again with --reset-state.")
                return False
            time.sleep(0.01)
        say("the app started but has drawn nothing for 20 s")
        return False

    def watch_app(self):
        """Passes on what the app prints, and says so when it ends."""
        if not self.app:
            return False
        ended = self.app.ended()
        try:
            with self.files.open("app.log", "rb") as f:
                f.seek(self.log_read)
                text = f.read()
            self.log_read += len(text)
            sys.stdout.write(text.decode("utf-8", "replace"))
            sys.stdout.flush()
        except OSError:
            pass
        if ended:
            say("the app %s. The next save starts it again." % ended)
            self.app = None
        return not ended

    def close(self):
        if self.build:
            end_group(self.build.pid)
        self.stop_app()
        self.files.remove("build.pid")
        self.state_files.remove("error.txt")


def stamps(seen):
    return {rel: stamp for rel, (_, stamp) in seen.items()}


def end_group(pid):
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(pid, sig)
        except (ProcessLookupError, PermissionError):
            return
        time.sleep(0.2)


def main():
    p = argparse.ArgumentParser(prog="dev.sh", allow_abbrev=False, description="Builds the app, starts it in the background and does it again on every save.")
    p.add_argument("platform", choices=["mac", "ios"])
    p.add_argument("--app", default="", help="the folder of the app's package")
    p.add_argument("--name", default="", help="the app's name")
    p.add_argument("--bundle-id", default="")
    p.add_argument("--accent", default="", help="RRGGBB[,DARK_RRGGBB]")
    p.add_argument("--udid", help="the simulator to use")
    p.add_argument("--background-audio", action="store_true", help="declare the audio background mode on iOS")
    p.add_argument("--framework", action="append", default=[], help="another Apple framework to link on iOS; can repeat")
    p.add_argument("--resource", action="append", default=[], help="a file or folder for the iOS bundle; can repeat")
    p.add_argument("--bloodkit", help="the folder of a BloodKit clone to build with, in place of the app's own")
    p.add_argument("--workspace", default="", help="the app's workspace, when this script is not in it")
    p.add_argument("--once", action="store_true", help="build and start once, wait for the first frame, then stop: for checks")
    p.add_argument("--release", action="store_true", help="optimise as a release does; slower to build")
    p.add_argument("--reset-state", action="store_true", help="forget the page, selection and so on")
    p.add_argument("--background", action="store_true", help="mac: launch without stealing focus (BK_BACKGROUND=1; the default)")
    p.add_argument("--foreground", action="store_true", help="mac: let the app come to the front (BK_BACKGROUND=0)")
    opts = p.parse_args()
    if opts.udid == "":
        p.error("--udid requires a simulator UDID")
    if opts.bloodkit == "":
        p.error("--bloodkit needs the folder of a BloodKit clone")
    for flag in ("background_audio", "framework", "resource"):
        if getattr(opts, flag) and opts.platform != "ios":
            p.error("--%s is only for ios" % flag.replace("_", "-"))
    if (opts.background or opts.foreground) and opts.platform != "mac":
        p.error("--background and --foreground are only for mac")
    if opts.background and opts.foreground:
        p.error("--background and --foreground cannot be combined")
    global ROOT
    if opts.workspace:
        ROOT = os.path.realpath(opts.workspace)
    opts.folder = os.getcwd()

    def leave(sig, _frame):
        raise SystemExit(128 + sig)

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, leave)
    loop = None
    try:
        loop = Loop(opts)
        say("%s %s. Save a file to reload, Ctrl+C to stop." % (loop.opts.name, loop.device.where))
        return loop.run()
    except Stop as e:
        say("error: %s" % e)
        return 1
    finally:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)  # a second Ctrl+C must not cut the tidying short
        if loop:
            loop.close()


if __name__ == "__main__":
    sys.exit(main())
