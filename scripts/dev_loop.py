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
import argparse, ctypes, fcntl, filecmp, glob, json, os, plistlib, re, shlex, shutil, signal, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOOK_EVERY = 0.15   # seconds between two looks at the sources
SKIP_DIRS = {"build", "node_modules"}
SKIP_FILES = re.compile(r"^\.|~$|^#.*#$|\.(swp|swo|tmp|bak|orig|md)$|^bk_entry_gen\.blood$")
# In the copy, the real dev code takes the place of the empty files.
DEV_CODE = {"src/dev_hooks.blood": "dev/dev_hooks.blood.in", "mac/bloodkit_dev.m": "dev/bloodkit_dev.m"}


class Stop(Exception):
    """A reason not to start or to go on."""


def say(text):
    try:
        print("[dev] " + text, flush=True)
    except OSError:
        pass  # the terminal is gone; the signal that says so is on its way


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def write(path, text):
    """In one step: a reader sees the old text or the new one."""
    with open(path + ".new", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".new", path)


def remove(path):
    try:
        os.remove(path)
    except FileNotFoundError:
        pass


def running(pid):
    try:
        os.kill(pid, 0)
        return True
    except (ProcessLookupError, PermissionError):
        return False


# --- What to build ---

def package_name(folder):
    m = re.search(r'^\s*name:\s*"([^"]+)"', read(os.path.join(folder, "package.blood")), re.M)
    return m.group(1) if m else ""


def members():
    """The packages of the workspace: folder as written in workspace.blood -> name."""
    text = re.sub(r"//.*", "", read(os.path.join(ROOT, "workspace.blood")))
    m = re.search(r"members\s*:\s*\[(.*?)\]", text, re.S)
    if not m:
        raise Stop("no workspace.blood with members in " + ROOT)
    found = {}
    for item in re.findall(r'"([^"]+)"', m.group(1)):
        for folder in sorted(glob.glob(os.path.join(ROOT, item))):
            name = package_name(folder)
            if name:
                found[os.path.relpath(folder, ROOT)] = name
    return found


def run_script_args(platform):
    """The app, name, bundle id, accent and so on that scripts/run-mac.sh or run-ios.sh gives to the build."""
    text = read(os.path.join(ROOT, "scripts", "run-%s.sh" % platform)).replace("\\\n", " ")
    try:
        words = shlex.split(text, comments=True)
    except ValueError:
        return {}
    settings = {}
    args = iter(words)
    for flag in args:
        if flag in ("--app", "--name", "--display-name", "--bundle-id", "--accent", "--icon"):
            value = next(args, None)
            if value is None:
                break
            if flag in ("--app", "--icon"):
                value = re.sub(r"^\$(?:ROOT|\{ROOT\})/", "", value)
            settings[flag] = value
    return settings


def choose_app(opts, found):
    """The folder of the app, relative to ROOT. Fills in the name, bundle id and accent that weren't given."""
    apps = [f for f, n in found.items() if n != "bloodkit"]
    script = run_script_args(opts.platform)
    if opts.app:
        for base in (os.getcwd(), ROOT):
            app = os.path.relpath(os.path.join(base, opts.app), ROOT)
            if app in found:
                break
        else:
            raise Stop("%s is no package of this workspace. There are: %s" % (opts.app, ", ".join(apps)))
    elif script.get("--app") in found:
        app = script["--app"]
    else:
        # An app has init_data. A package that is only shared by apps doesn't.
        app = next((f for f in apps if not f.startswith("examples/") and has_app_code(f)), None)
        if app is None:
            raise Stop("no app found. Name it with --app, one of: " + ", ".join(apps))
    if script.get("--app") != app:
        script = {}
    pkg = found[app]
    opts.name = opts.name or script.get("--name") or "".join(w.capitalize() for w in pkg.split("_"))
    opts.bundle_id = opts.bundle_id or script.get("--bundle-id") or "dev.bloodkit." + pkg.replace("_", "-")
    opts.accent = opts.accent or script.get("--accent") or ""
    opts.display_name = script.get("--display-name") or opts.name
    # Not among the packages, so the build takes it from its own place.
    opts.icon = os.path.join(ROOT, script.get("--icon") or "assets/icon.svg")
    return app


def has_app_code(folder):
    return any(re.search(r"\bfn\s+init_data\s*\(", read(f))
               for f in glob.glob(os.path.join(ROOT, folder, "src", "**", "*.blood"), recursive=True))


# --- The copy of the sources ---

def look(found):
    """Every file the build uses: path in the copy -> (path of the source, what changes when it is saved)."""
    seen = {}

    def add(rel, src):
        try:
            st = os.stat(src)
        except OSError:
            return  # deleted just now
        seen[rel] = (src, (st.st_mtime_ns, st.st_size, st.st_ino))

    for folder in list(found) + [os.path.relpath(os.path.join(ROOT, "scripts"), ROOT)]:
        top = os.path.join(ROOT, folder)
        for at, dirs, files in os.walk(top):
            # A package can lie inside another one's folder, and is listed itself.
            # `build` next to package.blood is output, but src/build is a folder like any other.
            dirs[:] = [d for d in dirs if d[0] != "." and not (at == top and d in SKIP_DIRS) and os.path.relpath(os.path.join(at, d), ROOT) not in found]
            for f in files:
                if not SKIP_FILES.search(f):
                    add(os.path.relpath(os.path.join(at, f), ROOT), os.path.join(at, f))
        if found.get(folder) == "bloodkit":
            for empty, real in DEV_CODE.items():
                add(os.path.join(folder, empty), os.path.join(top, real))
    for f in os.listdir(ROOT):
        if f == "workspace.blood" or f.endswith(".lock"):
            add(f, os.path.join(ROOT, f))
    return seen


libc = ctypes.CDLL(None)


def update_copy(seen, copy, done):
    """Makes the copy the same as `seen`. `done` remembers what was copied. What isn't in it, at the start or after an
    interrupted copy, is compared with the file that is there."""
    now = time.time_ns()
    for at, dirs, files in os.walk(copy):
        dirs[:] = [d for d in dirs if d[0] != "." and not (at == copy and d == "build")]
        for f in files:
            rel = os.path.relpath(os.path.join(at, f), copy)
            if f[0] != "." and rel not in seen:
                done.pop(rel, None)
                os.remove(os.path.join(at, f))
    for rel, (src, stamp) in seen.items():
        if done.get(rel) == stamp:
            continue
        dst = os.path.join(copy, rel)
        there = os.path.isfile(dst)
        if not (there and filecmp.cmp(src, dst, shallow=False)):
            done.pop(rel, None)
            if os.path.isdir(dst):
                shutil.rmtree(dst)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            remove(dst)
            # A clone shares its blocks with the source, so the copy takes no space.
            if libc.clonefile(os.fsencode(src), os.fsencode(dst), 0) != 0:
                shutil.copy2(src, dst)
            if there:
                os.utime(dst, ns=(now, now))  # newer than what was compiled from it, whatever its date in the source
        done[rel] = stamp


# --- The app on the Mac and in the simulator ---

class MacApp:
    where = "on this Mac"

    def __init__(self, opts):
        self.proc = None

    def start(self, bundle, opts, env, log):
        with open(os.path.join(bundle, "Contents", "Info.plist"), "rb") as f:
            binary = os.path.join(bundle, "Contents", "MacOS", plistlib.load(f)["CFBundleExecutable"])
        # In the background: the app must never come in front of the editor.
        self.proc = subprocess.Popen([binary], env=dict(os.environ, BK_BACKGROUND="1", **env), start_new_session=True,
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

    def start(self, bundle, opts, env, log):
        self.bundle_id = opts.bundle_id
        self.simctl("install", self.udid, bundle)
        env = {"SIMCTL_CHILD_" + k: v for k, v in env.items()}
        out = self.simctl("launch", "--terminate-running-process", "--stdout=" + log.name, "--stderr=" + log.name,
                          self.udid, self.bundle_id, env=dict(os.environ, **env))
        m = re.search(r": (\d+)", out)
        self.pid = int(m.group(1)) if m else 0

    def ended(self):
        return None if running(self.pid) else "ended"

    def stop(self):
        if self.pid:
            self.pid = 0
            subprocess.run(["xcrun", "simctl", "terminate", self.udid, self.bundle_id], capture_output=True)


# --- The loop ---

class Loop:
    def __init__(self, opts):
        self.given = opts       # as typed; the rest comes from the run script, which may change
        self.opts = opts = argparse.Namespace(**vars(opts))
        self.members = members()
        self.app_dir = choose_app(opts, self.members)
        kit = next((f for f, n in self.members.items() if n == "bloodkit"), "")
        if not os.path.exists(os.path.join(ROOT, kit, "dev", "dev_hooks.blood.in")):
            raise Stop("this workspace's BloodKit has no dev code (bloodkit/dev). Update it.")
        self.dir = os.path.join(ROOT, "build", ".dev", "%s-%s" % (opts.platform, self.members[self.app_dir]))
        self.copy = os.path.join(self.dir, "copy")
        self.state = os.path.join(self.dir, "state")
        self.log_path = os.path.join(self.dir, "app.log")
        self.build_pid = os.path.join(self.dir, "build.pid")
        self.build = None       # the running build
        self.app = None         # the running app
        self.copied = {}
        self.log_read = 0
        os.makedirs(self.state, exist_ok=True)
        self.lock()
        write(os.path.join(ROOT, "build", ".dev", ".gitignore"), "*\n")
        self.end_old_build()
        remove(self.file("error.txt"))
        if opts.reset_state:
            remove(self.file("state.json"))
        self.device = MacApp(opts) if opts.platform == "mac" else SimulatorApp(opts)

    def file(self, name):
        return os.path.join(self.state, name)

    def lock(self):
        self.lock_file = open(os.path.join(self.dir, "lock"), "a+")
        try:
            fcntl.flock(self.lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Stop("dev.sh %s already runs for this app (process %s). Stop it with Ctrl+C in its terminal."
                       % (self.opts.platform, read(self.lock_file.name).strip() or "unknown"))
        self.lock_file.truncate(0)
        self.lock_file.write("%d\n" % os.getpid())
        self.lock_file.flush()

    def end_old_build(self):
        """A build outlives a loop that was killed the hard way, and two builds in one folder disturb each other."""
        pid = read(self.build_pid).strip()
        if pid.isdigit():
            ps = subprocess.run(["ps", "-axo", "pgid=,command="], capture_output=True, text=True).stdout
            if any(l.split(None, 1)[0] == pid and self.copy in l for l in ps.splitlines() if l.strip()):
                end_group(int(pid))
        remove(self.build_pid)

    def run(self):
        built = None
        while True:
            seen = look(self.members)
            if stamps(seen) != built:
                seen = self.wait_for_quiet(seen)
                built = stamps(seen)
                done = self.make(seen)
                if done is None:
                    built = None
                elif self.opts.once:
                    return 0 if done else 1
            self.watch_app()
            time.sleep(LOOK_EVERY)

    def wait_for_quiet(self, seen):
        """An editor's save takes several steps, and so does a git checkout. Wait until a look finds nothing new."""
        while True:
            time.sleep(0.08)
            again = look(self.members)
            if stamps(again) == stamps(seen):
                return again
            seen = again

    def make(self, seen):
        """Builds what was seen and starts it. False if that failed, None if the sources changed on the way."""
        started = time.monotonic()
        try:
            packages = members()
            if self.app_dir not in packages:
                raise Stop("workspace.blood no longer names a package in %s" % self.app_dir)
            if packages != self.members:
                self.members = packages
                return None  # look again, at the right folders
            now = argparse.Namespace(**vars(self.given))
            if choose_app(now, packages) == self.app_dir:
                self.opts = now
            update_copy(seen, self.copy, self.copied)
        except FileNotFoundError:
            return None  # went away while it was copied
        except (Stop, OSError) as e:
            self.show_error("error: %s" % e)
            return False
        ok, out = self.run_build()
        if stamps(look(self.members)) != stamps(seen):
            return None  # saved again during the build: that one counts
        if not ok:
            self.show_error(out)
            return False
        took = time.monotonic() - started
        try:
            self.device.stop()
            self.app = None
            remove(self.file("ready"))
            remove(self.file("error.txt"))
            self.log_read = 0
            env = {"BK_DEV_DIR": self.state, "BK_DEV_PID": str(os.getpid())}
            if os.environ.get("BK_DEV_WARN"):
                env["BK_DEV_WARN"] = os.environ["BK_DEV_WARN"]
            with open(self.log_path, "wb") as log:
                self.device.start(self.bundle(), self.opts, env, log)
            self.app = self.device
        except (Stop, OSError) as e:
            say("could not start the app: %s" % e)
            return False
        return self.wait_for_frame(started, took, seen)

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
            kit = next(f for f, n in self.members.items() if n == "bloodkit")
            cmd += ["--sim", "--display-name", o.display_name, "--icon", o.icon, "--bloodkit-dir", os.path.join(self.copy, kit)]
            if o.background_audio:
                cmd.append("--background-audio")
        out_path = os.path.join(self.dir, "build.log")
        with open(out_path, "wb") as out:
            self.build = subprocess.Popen(["/bin/bash"] + cmd, cwd=self.copy, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
        write(self.build_pid, "%d\n" % self.build.pid)
        while self.build.poll() is None:
            self.watch_app()
            time.sleep(0.05)
        ok = self.build.returncode == 0
        self.build = None
        remove(self.build_pid)
        return ok, read(out_path)

    def show_error(self, out):
        out = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", out).replace(self.copy + "/", "")
        lines = [l.rstrip() for l in out.splitlines() if l.strip() and not re.match(r"\[\d/\d\] ", l)]
        place = re.search(r"[\w./-]+\.\w+:\d+:\d+", "\n".join(lines))
        if self.app:
            write(self.file("error.txt"), "\n".join(([place.group(0)] if place else ["The build failed"]) + lines[:22]) + "\n")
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
                if stamps(look(self.members)) != stamps(seen):
                    return None
            if os.path.exists(self.file("ready")):
                say("ready in %.1f s (build %.1f s) %s" % (time.monotonic() - started, took, self.device.where))
                self.watch_app()
                return True
            if not self.watch_app():
                if os.path.exists(self.file("state.json")):
                    say("If it is the kept state that upsets it: start again with --reset-state.")
                return False
            time.sleep(0.02)
        say("the app started but has drawn nothing for 20 s")
        return False

    def watch_app(self):
        """Passes on what the app prints, and says so when it ends."""
        if not self.app:
            return False
        ended = self.app.ended()
        try:
            with open(self.log_path, "rb") as f:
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
        self.device.stop()
        remove(self.build_pid)
        remove(self.file("error.txt"))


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
    p = argparse.ArgumentParser(prog="dev.sh", description="Builds the app, starts it in the background and does it again on every save.")
    p.add_argument("platform", choices=["mac", "ios"])
    p.add_argument("--app", default="", help="the folder of the app's package")
    p.add_argument("--name", default="", help="the app's name")
    p.add_argument("--bundle-id", default="")
    p.add_argument("--accent", default="", help="RRGGBB[,DARK_RRGGBB]")
    p.add_argument("--udid", help="the simulator to use")
    p.add_argument("--background-audio", action="store_true", help="declare the audio background mode on iOS")
    p.add_argument("--once", action="store_true", help="build and start once, wait for the first frame, then stop: for checks")
    p.add_argument("--release", action="store_true", help="optimise as a release does; slower to build")
    p.add_argument("--reset-state", action="store_true", help="forget the page, selection and so on")
    opts = p.parse_args()
    if opts.udid == "":
        p.error("--udid requires a simulator UDID")
    if opts.background_audio and opts.platform != "ios":
        p.error("--background-audio is only for ios")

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
