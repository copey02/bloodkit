"""Prepare both native hosts, the local daemon and a responsive iPhone."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time

import bk_host_cache as host
import dev_loop

SCRIPTS = Path(__file__).resolve().parent
LOCK = Path.home() / "Library/Caches/bloodkit/locks/warmup.lock"


def kit_dir(root):
    return next((root / d for d in ("bloodkit", "vendor/bloodkit", "vendor/bloodkit/bloodkit")
                 if (root / d / "package.blood").is_file()), root / "bloodkit")


def command(*cmd, timeout=60, **kw):
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, **kw)
    if proc.returncode:
        raise ValueError(proc.stderr.strip()[-600:] or f"{cmd[0]} exited {proc.returncode}")
    return proc.stdout


def prepare(kit, sdk):
    platform = "mac" if sdk == "macosx" else "ios"
    out = command(sys.executable, "-B", SCRIPTS / "bk_host_cache.py", "prepare", "--kit", kit,
                  "--platform", platform, "--sdk", sdk, "--target", host.TARGETS[sdk], timeout=300)
    fields = {}
    for line in out.splitlines():
        if line.startswith("BK_HOST_"):
            name, value = line.split("=", 1)
            fields[name] = shlex.split(value)[0]
    return dict(cache=fields["BK_HOST_RESULT"], key=fields["BK_HOST_KEY"], archive=fields["BK_HOST_ARCHIVE"])


def client():
    src = SCRIPTS / "bkclient.c"
    directory = host.CACHE_ROOT / "bin"
    directory.mkdir(parents=True, exist_ok=True)
    dest = directory / "bkclient"
    stamp = directory / "bkclient.sha256"
    sha = hashlib.sha256(src.read_bytes()).hexdigest()
    hit = os.access(dest, os.X_OK) and stamp.is_file() and stamp.read_text() == sha
    if not hit:
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            output = Path(tmp) / "bkclient"
            command("cc", "-O2", src, "-o", output)
            os.replace(output, dest)
        stamp.write_text(sha)
    return dict(path=str(dest), cache="hit" if hit else "built")


def probe(root):
    out = command(host.CACHE_ROOT / "bin/bkclient", "version", timeout=5, cwd=root,
                  env=dict(os.environ, BK_BKD_SCRIPT=str(SCRIPTS / "bkd.py"), BK_CLIENT_TIMEOUT_MS="4000"))
    if "BloodKit:" not in out:
        raise ValueError("bkd returned no version")
    return {}


def simulator():
    budget = float(os.getenv("BK_SIM_BOOT_TIMEOUT", "90"))
    deadline = time.monotonic() + budget

    def simctl(*args):
        return command("xcrun", "simctl", *args, timeout=max(0.01, deadline - time.monotonic()))

    devices = dev_loop.list_ios_simulators(json.loads(simctl("list", "devices", "available", "-j")))
    phone = dev_loop.highest_ranked_device([(rank, d) for _, _, rank, d in devices if dev_loop.is_iphone(d)])
    udid = phone["udid"]
    if phone["state"] != "Booted":
        simctl("boot", udid)
    while time.monotonic() < deadline:
        try:
            command("xcrun", "simctl", "spawn", udid, "launchctl", "print", "system",
                    timeout=min(15.0, max(0.01, deadline - time.monotonic())))
            return dict(udid=udid, name=phone["name"], ready=True)
        except (ValueError, subprocess.TimeoutExpired):
            time.sleep(0.25)
    raise ValueError("simulator readiness exceeded BK_SIM_BOOT_TIMEOUT")


def timed(name, fn, *args):
    start = time.monotonic()
    try:
        step = dict(ok=True, **fn(*args))
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        step = dict(ok=False, error=str(exc))
    return dict(id=name, ms=round(1000 * (time.monotonic() - start)), **step)


def warm(root, no_sim=None):
    if no_sim is None:
        no_sim = os.getenv("BK_WARMUP_NO_SIM", "").lower() in ("1", "true", "yes")
    start = time.monotonic()
    report = dict(schema_version=1, command="warmup", steps=[])
    try:
        LOCK.parent.mkdir(parents=True, exist_ok=True)
        with LOCK.open("a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            lock.seek(0)
            lock.truncate()
            print(os.getpid(), file=lock, flush=True)
            with ThreadPoolExecutor(max_workers=4) as pool:
                jobs = [pool.submit(timed, "host." + sdk, prepare, kit_dir(root), sdk) for sdk in host.TARGETS]
                if not no_sim:
                    jobs.append(pool.submit(timed, "sim.ready", simulator))
                steps = [timed("bkclient", client)]
                if steps[0]["ok"]:
                    steps.append(timed("daemon.bkd", probe, root))
                report["steps"] = [job.result() for job in jobs] + steps
        status = int(not all(s["ok"] for s in report["steps"]))
    except BlockingIOError:
        status = 75
        report["busy"] = True
    except OSError as exc:
        status = 1
        report["error"] = str(exc)
    report.update(ok=status == 0, exit_code=status, ms=round(1000 * (time.monotonic() - start)))
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(prog="bk warmup")
    parser.add_argument("--no-sim", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    result = warm(Path.cwd(), no_sim=args.no_sim or None)
    print(json.dumps(result, indent=None if args.json else 2))
    sys.exit(result["exit_code"])
