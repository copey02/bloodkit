#!/usr/bin/python3 -B
"""Ephemeral parallel simulator lane allocator for `bk look ios`.

Claims a device atomically under ~/Library/Caches/bloodkit/lanes/<udid>.claim
(O_CREAT|O_EXCL) with PID start-time liveness, and picks the best unclaimed
simulator for a BK_LANE_ID.  Also exposes claim/list/release subcommands.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path


def claim_dir(args) -> Path:
    if args.lanes_dir:
        return Path(args.lanes_dir)
    root = os.environ.get("BK_LANE_CLAIM_DIR")
    if root:
        return Path(root)
    return Path(os.environ.get("HOME", "/tmp")) / "Library/Caches/bloodkit/lanes"


def proc_started(pid: int) -> str:
    try:
        proc = subprocess.run(
            ["/bin/ps", "-o", "lstart=", "-p", str(pid)],
            capture_output=True, text=True, timeout=2,
        )
        return proc.stdout.strip()
    except Exception:
        return ""


def pid_alive(pid: int, started: str) -> bool:
    if pid <= 0:
        return False
    if started:
        now = proc_started(pid)
        if not now:
            try:
                os.kill(pid, 0)
                return True
            except OSError:
                return False
        return now == started
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True
    except OSError:
        return False


def read_claim(path: Path) -> dict:
    out: dict[str, str] = {}
    try:
        for line in path.read_text().splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                out[k] = v
    except OSError:
        pass
    return out


def claim_live(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    data = read_claim(path)
    try:
        pid = int(data.get("pid", "0"))
    except ValueError:
        return False
    if pid == os.getpid():
        return False
    return pid_alive(pid, data.get("started", ""))


def stale_remove(path: Path) -> None:
    try:
        path.unlink()
    except OSError:
        pass


def acquire(path: Path, udid: str, lane: str, pid: int, started: str) -> bool:
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path.parent, 0o700)
    except OSError:
        pass
    for _ in range(3):
        if path.is_symlink():
            return False
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            data = read_claim(path)
            if data.get("pid") == str(pid):
                return True
            try:
                old_pid = int(data.get("pid", "0"))
            except ValueError:
                old_pid = 0
            if old_pid > 0 and pid_alive(old_pid, data.get("started", "")):
                return False
            stale_remove(path)
            continue
        try:
            os.write(fd, f"lane={lane}\npid={pid}\nstarted={started}\n".encode())
        finally:
            os.close(fd)
        return True
    return False


def release(path: Path, pid: int) -> None:
    if path.is_symlink():
        return
    data = read_claim(path)
    if data.get("pid") == str(pid):
        stale_remove(path)


def load_devices(scripts: str):
    sys.path.insert(0, scripts)
    import dev_loop  # type: ignore
    out = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "-j"],
        capture_output=True, text=True, check=True,
    )
    data = json.loads(out.stdout)
    return dev_loop, data


def pick_phone(dev_loop, data, explicit: str, lane: str, cd: Path, pid: int, my_started: str):
    devices = dev_loop.list_ios_simulators(data)
    if explicit:
        try:
            return dev_loop.select_ios_simulator(data, explicit, allow_boot=True)[0]
        except dev_loop.Stop as e:
            raise SystemExit("bk look: %s" % e)
    choices = []
    for booted, ordinary, rank, d in devices:
        kind = dev_loop.simulator_kind(d)
        if "Duo" in kind or "Fold" in kind:
            continue
        if not dev_loop.is_iphone(d):
            continue
        choices.append((booted, ordinary, rank, d))
    # Highest-ranked free device; if a lane already claimed the top one, take the next.
    for _, _, _, d in sorted(choices, key=lambda item: item[2], reverse=True):
        if not lane or not claim_live(cd / f"{d['udid']}.claim"):
            return d
    # Every candidate is claimed by someone else: fall back to the top ranked one.
    if choices:
        return max(choices, key=lambda item: item[2])[3]
    raise SystemExit("bk look: No booted iOS simulator or available ordinary iPhone. Run bk doctor.")


def pick_duo(dev_loop, data, explicit: str, lane: str, cd: Path):
    if explicit:
        try:
            return dev_loop.select_ios_simulator(data, explicit, allow_boot=True)[0]
        except dev_loop.Stop as e:
            raise SystemExit("bk look: %s" % e)
    duos = []
    for booted, ordinary, rank, d in dev_loop.list_ios_simulators(data):
        if "Duo" in dev_loop.simulator_kind(d):
            duos.append((rank, d))
    if not duos:
        return None
    for rank, d in sorted(duos, key=lambda item: item[0], reverse=True):
        if not lane or not claim_live(cd / f"{d['udid']}.claim"):
            return d
    return None


def cmd_choose(args) -> int:
    try:
        dev_loop, data = load_devices(args.scripts)
    except Exception:
        print("bk look: cannot read simulator devices. Run bk doctor.", file=sys.stderr)
        return 1
    cd = claim_dir(args)
    my_started = proc_started(args.pid)
    for attempt in range(12):
        chosen = []
        phone = pick_phone(dev_loop, data, args.phone, args.lane, cd, args.pid, my_started)
        if phone is not None:
            chosen.append(phone)
        duo = pick_duo(dev_loop, data, args.duo, args.lane, cd)
        if duo:
            chosen.append(duo)
        seen = set()
        unique = []
        for d in chosen:
            if d["udid"] not in seen:
                seen.add(d["udid"])
                unique.append(d)
        claimed = []
        ok = True
        if args.lane:
            for d in unique:
                udid = d["udid"]
                if not acquire(cd / f"{udid}.claim", udid, args.lane, args.pid, my_started):
                    ok = False
                    break
                claimed.append(udid)
        if ok:
            for d in unique:
                print(d["udid"], re.sub(r"[\x00-\x1f\x7f]", " ", d["name"]), sep="\t")
            return 0
        for udid in claimed:
            release(cd / f"{udid}.claim", args.pid)
        time.sleep(0.01 * (attempt + 1))
    print("bk look: no simulator lane was free", file=sys.stderr)
    return 1


def cmd_claim(args) -> int:
    cd = claim_dir(args)
    path = cd / f"{args.udid}.claim"
    return 0 if acquire(path, args.udid, args.lane, args.pid, proc_started(args.pid)) else 1


def cmd_release(args) -> int:
    cd = claim_dir(args)
    release(cd / f"{args.udid}.claim", args.pid)
    return 0


def cmd_list(args) -> int:
    cd = claim_dir(args)
    if cd.is_dir():
        for p in sorted(cd.glob("*.claim")):
            data = read_claim(p)
            try:
                pid = int(data.get("pid", "0"))
            except ValueError:
                pid = 0
            started = data.get("started", "")
            live = pid_alive(pid, started)
            print(f"{p.stem}\t{data.get('lane', '')}\t{pid}\t{'live' if live else 'stale'}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("choose")
    p.add_argument("--scripts", required=True)
    p.add_argument("--phone", default="")
    p.add_argument("--duo", default="")
    p.add_argument("--lane", default="")
    p.add_argument("--pid", type=int, default=os.getpid())
    p.add_argument("--lanes-dir", default="")
    p.set_defaults(func=cmd_choose)
    p = sub.add_parser("claim")
    p.add_argument("udid")
    p.add_argument("--lane", default="")
    p.add_argument("--pid", type=int, default=os.getpid())
    p.add_argument("--lanes-dir", default="")
    p.set_defaults(func=cmd_claim)
    p = sub.add_parser("release")
    p.add_argument("udid")
    p.add_argument("--pid", type=int, default=os.getpid())
    p.add_argument("--lanes-dir", default="")
    p.set_defaults(func=cmd_release)
    p = sub.add_parser("list")
    p.add_argument("--lanes-dir", default="")
    p.set_defaults(func=cmd_list)
    args = ap.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
