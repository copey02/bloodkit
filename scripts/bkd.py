#!/usr/bin/python3 -B
"""Resident background daemon for bkclient.

Keeps workspace / git metadata and compiler version resident, invalidating
git metadata whenever .git/HEAD or .git/index changes.  `version`, `settings`,
`inspect`, `a11y`, `act`, `api`, `recipe` and `plan` are answered in-process;
other commands stream stdout/stderr and the exit code from the workspace's
bin/bk.  An in-process command sees the client's folder and environment.
"""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import io
import json
import os
import re
import select
import socket
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))

CONTROL = ("inspect", "a11y", "act")
# These print, so they take turns to own sys.stdout.
PRINTING = ("api", "recipe", "plan")
PRINT_LOCK = threading.Lock()


def workspace_root(cwd: str) -> str | None:
    p = Path(cwd)
    return next((str(d) for d in (p, *p.parents) if (d / "workspace.blood").exists()), None)


def exit_code(value) -> int:
    return value if isinstance(value, int) else 0 if value is None else 1


def run_control(argv: list[str], cwd: str, env: dict[str, str]) -> tuple[int, str, str] | None:
    """(code, stdout, stderr), or None when bin/bk has to answer."""
    root = workspace_root(cwd)
    import bk_dev_ctl
    # A recording writes files and has notes for stderr
    if root is None or (argv[0] == "act" and (argv[1] if argv[1:] else "") not in bk_dev_ctl.VERBS) or any(a.startswith("--record") for a in argv):
        return None
    words = argv[:2] if argv[0] == "act" else argv[:1]
    try:
        return 0, bk_dev_ctl.run(words + ["--root", root] + argv[len(words):], root, env), ""
    except bk_dev_ctl.Failed as e:
        return 1, "", f"bk: {e}\n"
    except bk_dev_ctl.Usage as e:
        return 2, "", str(e)


def run_printing(argv: list[str], cwd: str, env: dict[str, str]) -> tuple[int, str, str] | None:
    command, args = argv[0], argv[1:]
    if command == "api":
        root = workspace_root(cwd)
        # An app that takes BloodKit from Git keeps it where only bin/bk looks.
        kit = root and next((k for k in ("bloodkit", "vendor/bloodkit/bloodkit", "vendor/bloodkit")
                             if os.path.isfile(os.path.join(root, k, "package.blood"))), None)
        if not kit:
            return None
    out, err = io.StringIO(), io.StringIO()
    with PRINT_LOCK, contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        import trace_dx
        trace_dx.ENVIRON = env
        try:
            if command == "api":
                import bk_api
                path = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + env.get("PATH", "")
                code = bk_api.main(args, root, os.path.join(root, kit), dict(env, PATH=path))
            elif command == "recipe":
                import bk_recipe
                code = bk_recipe.main(args, cwd, env)
            else:
                import bk_plan
                here = os.getcwd()
                os.chdir(cwd)
                try:
                    code = bk_plan.main(args)
                finally:
                    os.chdir(here)
        except SystemExit as e:
            if isinstance(e.code, str):
                err.write(e.code + "\n")
            code = exit_code(e.code)
        finally:
            trace_dx.ENVIRON = None
    return exit_code(code), out.getvalue(), err.getvalue()


def answer_inprocess(conn: socket.socket, argv: list[str], cwd: str, env: dict[str, str]) -> bool:
    if argv[0] not in CONTROL + PRINTING or any(a in ("-h", "--help") for a in argv):
        return False
    result = (run_control if argv[0] in CONTROL else run_printing)(argv, cwd, env)
    if result is None:
        return False
    code, out, err = result
    if out:
        send_frame(conn, {"t": "o", "d": out})
    if err:
        send_frame(conn, {"t": "e", "d": err})
    send_frame(conn, {"t": "x", "c": code})
    return True


def send_frame(conn: socket.socket, obj: dict) -> None:
    body = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    conn.sendall(struct.pack(">I", len(body)) + body)


def recv_exact(conn: socket.socket, n: int) -> bytes | None:
    chunks = []
    got = 0
    while got < n:
        try:
            b = conn.recv(n - got)
        except OSError:
            return None
        if not b:
            return None
        chunks.append(b)
        got += len(b)
    return b"".join(chunks)


class Workspace:
    def __init__(self, cwd: str):
        self.cwd = cwd
        self.root = self._find_root(cwd)
        self.lock = threading.Lock()
        self.meta: dict | None = None
        self.meta_stamp: tuple | None = None
        self.blood_version: str | None = None
        self.version_cache: str | None = None
        self.git_cache: dict[str, tuple[tuple, str]] = {}
        self.env = os.environ.copy()

    def _find_root(self, cwd: str) -> str:
        p = Path(cwd)
        for d in (p, *p.parents):
            if (d / "workspace.blood").exists() or (d / "bin" / "bk").exists():
                return str(d)
        return cwd

    def _kit(self, root: str) -> str | None:
        for rel in ("bloodkit", "vendor/bloodkit", "vendor/bloodkit/bloodkit"):
            p = os.path.join(root, rel)
            if os.path.isfile(os.path.join(p, "package.blood")):
                return p
        return None

    @staticmethod
    def _git_stamp(path: str) -> tuple:
        st: list[int] = []
        for rel in ("HEAD", "index"):
            try:
                s = os.stat(os.path.join(path, ".git", rel))
                st.extend([s.st_mtime_ns, s.st_size])
            except OSError:
                st.extend([0, 0])
        # symbolic HEAD points at refs/heads/<branch>: include that file too.
        try:
            head = Path(path, ".git", "HEAD").read_text().strip()
            if head.startswith("ref: "):
                ref = os.path.join(path, ".git", head[5:])
                try:
                    s = os.stat(ref)
                    st.extend([s.st_mtime_ns, s.st_size])
                except OSError:
                    st.extend([0, 0])
        except OSError:
            pass
        return tuple(st)

    def _git_describe(self, path: str) -> str:
        stamp = self._git_stamp(path)
        cached = self.git_cache.get(path)
        if cached and cached[0] == stamp:
            return cached[1]
        try:
            out = subprocess.check_output(
                ["git", "-C", path, "describe", "--always", "--dirty"],
                stderr=subprocess.DEVNULL, text=True, timeout=2,
            ).strip()
        except Exception:
            out = ""
        self.git_cache[path] = (stamp, out)
        return out

    def _read_stamp(self, root: str) -> tuple:
        parts: list[int] = []
        for rel in ("workspace.blood", "VERSION", "bk.json"):
            try:
                s = os.stat(os.path.join(root, rel))
                parts.extend([s.st_mtime_ns, s.st_size])
            except OSError:
                parts.extend([0, 0])
        kit = self._kit(root)
        parts.append(hash(kit))
        if kit:
            parts.append(self._git_stamp(kit) if os.path.isdir(os.path.join(kit, ".git")) else self._git_stamp(os.path.dirname(kit)))
            try:
                s = os.stat(os.path.join(kit, "VERSION"))
                parts.extend([s.st_mtime_ns, s.st_size])
            except OSError:
                parts.extend([0, 0])
        parts.append(self._git_stamp(root) if os.path.isdir(os.path.join(root, ".git")) else ())
        return tuple(str(x) for x in parts)

    def _installed_blood(self, root: str) -> str:
        if self.blood_version is not None:
            return self.blood_version
        env = dict(os.environ)
        env["PATH"] = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + env.get("PATH", "")
        env["BLOOD_TOOLCHAIN_AUTO"] = "0"
        try:
            out = subprocess.check_output(
                ["blood", "--version"], cwd=root, env=env,
                stderr=subprocess.STDOUT, text=True, timeout=5,
            ).strip()
        except Exception:
            out = ""
        self.blood_version = out or "none that runs, see 'bk doctor'"
        return self.blood_version

    def version_lines(self) -> str:
        if self.version_cache is not None:
            return self.version_cache
        root = self.root
        kit = self._kit(root)
        locked = ""
        lock_path = os.path.join(root, "package.lock")
        if os.path.isfile(lock_path):
            # Minimal lock parse: name = "bloodkit", commit = "..." only if present
            try:
                txt = Path(lock_path).read_text()
                m = re.search(r'name:\s*"bloodkit".*?commit:\s*"([0-9a-f]+)"', txt, re.S)
                if m:
                    locked = m.group(1)
            except OSError:
                pass
        rev = ""
        if locked:
            rev = locked[:12]
        elif kit:
            toplevel = os.path.dirname(kit)
            if os.path.isdir(os.path.join(toplevel, ".git")) and str(kit).startswith(toplevel + os.sep):
                rev = self._git_describe(toplevel)
            elif os.path.isdir(os.path.join(kit, ".git")):
                rev = self._git_describe(kit)
        stamp = None
        if kit:
            if kit == os.path.join(root, "bloodkit"):
                stamp = os.path.join(root, "VERSION")
            elif kit in (os.path.join(root, "vendor/bloodkit"), os.path.join(root, "vendor/bloodkit/bloodkit")):
                stamp = os.path.join(root, "vendor/bloodkit/VERSION")
        if not rev and stamp:
            try:
                rev = " ".join(Path(stamp).read_text().split())
            except OSError:
                pass
        if not rev:
            rev = "no git revision"
        kdisp = kit or "not in this workspace"
        pinned = ""
        try:
            m = re.search(r'toolchain:\s*"([^"]+)"', Path(root, "workspace.blood").read_text())
            if m:
                pinned = m.group(1)
        except OSError:
            pass
        lines = [
            f"BloodKit:         {rev} ({kdisp})",
            f"Blood, pinned:    {pinned}",
            f"Blood, installed: {self._installed_blood(root)}",
        ]
        self.version_cache = "\n".join(lines) + "\n"
        return self.version_cache

    def settings_argv(self) -> list[str] | None:
        root = self.root
        p = os.path.join(root, "bk.json")
        if not os.path.isdir(os.path.join(root, "bloodkit")) and os.path.isdir(os.path.join(root, "vendor")):
            pass
        if os.path.isfile(p):
            try:
                data = json.loads(Path(p).read_text())
                out = ["--app", os.path.join(root, data.get("app", "")),
                       "--name", data.get("name", ""),
                       "--bundle-id", data.get("bundle_id", "")]
                return out
            except Exception:
                return None
        return None

    def perhaps_refresh(self) -> None:
        with self.lock:
            stamp = self._read_stamp(self.root)
            if stamp != self.meta_stamp:
                self.meta_stamp = stamp
                self.meta = {"root": self.root, "kit": self._kit(self.root)}
                self.version_cache = None

    def legacy_bk(self) -> str | None:
        for rel in ("bin/bk", "scripts/bk"):
            p = os.path.join(self.root, rel)
            if os.path.isfile(p):
                return p
        return None


def stream_command(conn: socket.socket, cwd: str, argv: list[str], env: dict[str, str], fallback_bk: str | None) -> None:
    cmd = argv
    if fallback_bk:
        cmd = ["/bin/bash", fallback_bk] + argv
    else:
        cmd = argv
    try:
        p = subprocess.Popen(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except Exception as e:
        send_frame(conn, {"t": "e", "d": f"bk: {e}\n"})
        send_frame(conn, {"t": "x", "c": 127})
        return
    lock = threading.Lock()

    def pump(pipe, kind):
        while True:
            chunk = pipe.read(32768)
            if not chunk:
                break
            try:
                text = chunk.decode("utf-8", "replace")
            except Exception:
                text = ""
            with lock:
                send_frame(conn, {"t": kind, "d": text})

    t1 = threading.Thread(target=pump, args=(p.stdout, "o"), daemon=True)
    t2 = threading.Thread(target=pump, args=(p.stderr, "e"), daemon=True)
    t1.start(); t2.start()
    p.wait()
    t1.join(); t2.join()
    with lock:
        send_frame(conn, {"t": "x", "c": p.returncode})


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sock", required=True)
    ap.add_argument("--cwd", default=os.getcwd())
    ap.add_argument("--idle", type=int, default=1800)
    args = ap.parse_args()
    sock_path = args.sock
    if len(sock_path.encode()) >= 104:
        print("bkd: socket path too long", file=sys.stderr)
        return 2
    # Hold the lock until the socket is removed. A racing client retries connect.
    lock = os.open(sock_path + ".lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(lock)
        return 0
    pid = Path(sock_path + ".pid")
    # If another daemon already answers, leave it alone.
    probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        probe.connect(sock_path)
        probe.close()
        return 0
    except OSError:
        probe.close()
    try:
        os.unlink(sock_path)
    except FileNotFoundError:
        pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    old_umask = os.umask(0o077)
    try:
        srv.bind(sock_path)
        os.chmod(sock_path, 0o600)
    finally:
        os.umask(old_umask)
    pid.unlink(missing_ok=True)
    with pid.open("x") as f:
        print(os.getpid(), file=f)
    srv.listen(64)
    ws = Workspace(args.cwd)

    def handle_request(conn: socket.socket, req: dict) -> None:
        try:
            argv = req.get("argv") or []
            cwd = req.get("cwd") or args.cwd
            env = dict(ws.env)
            env.update(req.get("env") or {})
            if not argv:
                send_frame(conn, {"t": "e", "d": "bkclient: no command\n"})
                send_frame(conn, {"t": "x", "c": 2})
                return
            cmd = argv[0]
            # The client's environment alone, so BK_DEV_DIR and friends mean what they meant there.
            if answer_inprocess(conn, argv, cwd, req.get("env") or env):
                return
            ws.perhaps_refresh()
            if cmd == "__quit__":
                try:
                    os.unlink(sock_path)
                except OSError:
                    pass
                send_frame(conn, {"t": "x", "c": 0})
                try:
                    conn.close()
                except OSError:
                    pass
                pid.unlink(missing_ok=True)
                os._exit(0)
            if cmd == "version":
                text = ws.version_lines()
                send_frame(conn, {"t": "o", "d": text})
                send_frame(conn, {"t": "x", "c": 0})
                return
            if cmd == "settings":
                a = ws.settings_argv()
                if a is not None:
                    send_frame(conn, {"t": "o", "d": " ".join(a) + "\n"})
                    send_frame(conn, {"t": "x", "c": 0})
                    return
            fallback = ws.legacy_bk()
            stream_command(conn, cwd, argv, env, fallback)
        except Exception as e:  # noqa: BLE001
            try:
                send_frame(conn, {"t": "e", "d": f"bkd: {e}\n"})
                send_frame(conn, {"t": "x", "c": 125})
            except OSError:
                pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def serve(conn: socket.socket) -> None:
        try:
            hdr = recv_exact(conn, 4)
            if not hdr:
                return
            n = struct.unpack(">I", hdr)[0]
            if n > 16 * 1024 * 1024:
                return
            body = recv_exact(conn, n)
            if not body:
                return
            req = json.loads(body.decode("utf-8"))
        except Exception:
            try:
                conn.close()
            except OSError:
                pass
            return
        handle_request(conn, req)

    srv.settimeout(1.0)
    last = time.monotonic()
    try:
        while True:
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                if time.monotonic() - last > args.idle:
                    break
                continue
            last = time.monotonic()
            # Answer the hot version/settings path inline (no thread start per call);
            # spawn a worker only for commands that stream a child process.
            try:
                conn.settimeout(10)
                hdr = recv_exact(conn, 4)
                if not hdr:
                    conn.close()
                    continue
                n = struct.unpack(">I", hdr)[0]
                if n > 16 * 1024 * 1024:
                    conn.close()
                    continue
                body = recv_exact(conn, n)
                if not body:
                    conn.close()
                    continue
                req = json.loads(body.decode("utf-8"))
            except Exception:
                try:
                    conn.close()
                except OSError:
                    pass
                continue
            argv = req.get("argv") or []
            if argv and argv[0] in ("version", "settings", "__quit__"):
                handle_request(conn, req)
            else:
                threading.Thread(target=handle_request, args=(conn, req), daemon=True).start()
    finally:
        srv.close()
        pid.unlink(missing_ok=True)
        try:
            os.unlink(sock_path)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
