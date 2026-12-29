"""Structured environment probes. Human and JSON output use the same results."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys

import bk_host_cache as host
import bk_warmup
import dev_loop
from diagnostics import diagnostic


def output(*args):
    try:
        return bk_warmup.command(*args, timeout=12).strip()
    except (ValueError, OSError, subprocess.SubprocessError):
        return ""


def writable(folder):
    while not folder.exists():
        folder = folder.parent
    return folder.is_dir() and os.access(folder, os.W_OK | os.X_OK)


def daemon(root):
    key = 2166136261
    for byte in os.fsencode(root):
        key = ((key ^ byte) * 16777619) & 0xffffffff
    path = os.getenv("BKD_SOCK", f"/tmp/bkd-{os.getuid()}-{key:08x}.sock")
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(0.2)
        try:
            client.connect(path)
            return True
        except OSError:
            return False


def stale_lock():
    folder = Path(os.getenv("BK_HEAVY_LOCK_DIR", "/tmp/bloodkit-heavy.lock"))
    try:
        pid = (folder / "pid").read_text().strip()
        if not pid.isdigit():
            return True
        now = subprocess.run(["ps", "-o", "lstart=", "-p", pid], text=True, capture_output=True,
                             timeout=2, env=dict(os.environ, LC_ALL="C", TZ="UTC")).stdout.strip()
        return not now or (folder / "started").read_text().strip() != now
    except (OSError, subprocess.TimeoutExpired):
        return False


def main():
    parser = argparse.ArgumentParser(prog="bk doctor")
    for flag in ("--json", "--fix", "--offline"):
        parser.add_argument(flag, action="store_true")
    args = parser.parse_args()
    root = Path.cwd()
    kit = bk_warmup.kit_dir(root)
    checks = []
    if os.environ.get("BK_DOCTOR_DEVELOPER_DIR"):
        os.environ["DEVELOPER_DIR"] = os.environ["BK_DOCTOR_DEVELOPER_DIR"]
    os.environ["BLOOD_TOOLCHAIN_AUTO"] = "0"
    shell = shutil.which("blood")
    os.environ["PATH"] = str(Path.home() / ".blood/bin") + ":/opt/homebrew/bin:" + os.environ["PATH"]
    compiler = shell or shutil.which("blood") or "blood"
    workspace = root / "workspace.blood"
    pin = re.search(r'toolchain:\s*"([^"]+)"', workspace.read_text() if workspace.exists() else "")
    pin = pin[1] if pin else ""
    sdks = ("macosx", "iphonesimulator", "iphoneos")
    probes = dict(blood=[compiler, "--version"], xcode=["xcodebuild", "-version"],
                  metal=["xcrun", "metal", "--version"], sims=["xcrun", "simctl", "list", "devices", "available", "-j"],
                  runtimes=["xcrun", "simctl", "list", "runtimes", "available"],
                  signing=["security", "find-identity", "-v", "-p", "codesigning"])
    for sdk in sdks:
        probes[sdk] = ["xcrun", "--sdk", sdk, "--show-sdk-version"]
    with ThreadPoolExecutor(12) as pool:
        results = {name: pool.submit(output, *cmd) for name, cmd in probes.items()}
        shaders = pool.submit(subprocess.run, ["bash", "scripts/compile-metallib.sh", "--check", "--bloodkit-dir", kit],
                              capture_output=True, timeout=15)
        license_check = pool.submit(subprocess.run, ["xcodebuild", "-checkFirstLaunchStatus"], capture_output=True, timeout=15)
        data = {name: future.result() for name, future in results.items()}

    def add(key, good, message, fix="", warn=False, fixed=False):
        status = ("fixed" if fixed else "pass") if good else ("warn" if warn else "fail")
        checks.append(dict(id=key, status=status, message=message, fix=fix if not good else None))

    if not shell and compiler != "blood":
        add("toolchain.blood_path", False, "blood is not on your shell PATH", 'export PATH="$HOME/.blood/bin:$PATH"', True)
    matches = lambda text: bool(re.match(r"^blood\s+" + (re.escape(pin) if pin else r"\d+\.\d+\.\d+") + r"\b", text))
    fixed = False
    if args.fix and not args.offline and pin and not matches(data["blood"]) and re.fullmatch(r"\d+\.\d+\.\d+", pin):
        try:
            bk_warmup.command(compiler, "toolchain", "install", pin, timeout=120)
            data["blood"] = output(compiler, "--version")
            fixed = True
        except (ValueError, OSError, subprocess.SubprocessError):
            pass
    add("toolchain.blood_pin", matches(data["blood"]),
        (f"blood {pin} matches workspace toolchain {pin}" if pin else "blood (no toolchain pinned)") if matches(data["blood"])
        else f"blood compiler missing or does not match {pin}", f"blood toolchain install {pin}", fixed=fixed)
    good = bool(data["xcode"])
    add("xcode.selected", good, data["xcode"].replace("\n", " ") or "Xcode does not run",
        "Run: unset DEVELOPER_DIR" if "DEVELOPER_DIR" in os.environ else "Select Xcode in Settings > Locations")
    if good:
        def passed(future):
            try:
                return future.result().returncode == 0
            except (OSError, subprocess.TimeoutExpired):
                return False
        add("xcode.license", passed(license_check), "Xcode first-launch setup", "Complete first launch in Xcode")
        for sdk in sdks:
            add("sdk." + sdk, bool(data[sdk]), f"SDK {sdk} {data[sdk]}", "Install the platform SDK in Xcode")
        record = kit / "shaders/metal-version.txt"
        want = record.read_text().strip() if record.is_file() else ""
        add("xcode.metal_version", bool(want and "metalfe-" + want in data["metal"]), f"Metal compiler pin {want}",
            "Install matching Xcode MetalToolchain", True)
        add("shaders.record", passed(shaders), "Compiled shader record", "Check the vendored shaders with compile-metallib.sh --check")
        add("sim.runtime", bool(re.search("^iOS ", data["runtimes"], re.M)), "iOS Simulator runtime", "Install an iOS runtime")
        try:
            phones = []
            for booted, _, rank, device in dev_loop.list_ios_simulators(json.loads(data["sims"])):
                if booted:
                    add("sim.device." + device["udid"], True, f"Booted Simulator: {device['name']} ({device['udid']})")
                if dev_loop.is_iphone(device):
                    phones.append((rank, device))
            if not phones:
                add("sim.ready", False, "No available iPhone Simulator device found", "Create an iPhone in Xcode")
            else:
                d = dev_loop.highest_ranked_device(phones)
                ready = d["state"] == "Booted"
                add("sim.ready", ready, "iPhone booted" if ready else
                    f"No iPhone Simulator currently booted (available: {d['name']} ({d['udid']}) ({d['state']}))",
                    f"Run: xcrun simctl boot {d['udid']} && open -a Simulator", True)
        except (ValueError, KeyError, TypeError, AttributeError):
            add("sim.ready", False, "Cannot read iOS Simulator devices", "Run: xcrun simctl list devices available -j", True)
    add("signing.development", bool(re.search("Apple Development|iPhone Developer", data["signing"])),
        "Apple Development signing identity", "Add a signing identity in Xcode for physical devices", True)
    add("workspace.kit", workspace.is_file() and (kit / "package.blood").is_file(),
        f"workspace.blood and the BloodKit package ({kit.relative_to(root)})", "Restore workspace.blood and BloodKit")
    blood_cache = Path(os.environ.get("BLOOD_CACHE_DIR") or Path.home() / ".blood")
    for key, folder, var in (("cache.root", host.CACHE_ROOT, "BK_HOST_CACHE_ROOT"),
                             ("cache.blood_dir", blood_cache, "BLOOD_CACHE_DIR")):
        add(key, writable(folder), f"Writable cache {folder}", f"Set {var} to a writable folder")
    add("lock.stale", not stale_lock(), "Heavy test lock owner", "Check the stale heavy test lock before retrying", True)
    warm = None
    if args.fix and all(c["status"] != "fail" for c in checks):
        warm = bk_warmup.warm(root)
        add("warmup", warm["ok"], "Prepare hosts, daemon and simulator", "Run bk warmup --json for details")
        sim_warmed = any(s.get("id") == "sim.ready" and s.get("ok") for s in warm.get("steps", []))
        for c in checks:
            if c["id"] == "sim.ready" and sim_warmed:
                c.update(status="fixed" if c["status"] == "warn" else "pass", message="iPhone ready", fix=None)
    for sdk, target in host.TARGETS.items():
        key = output(sys.executable, "-B", "scripts/bk_host_cache.py", "archive", "--platform",
                     "mac" if sdk == "macosx" else "ios", "--kit", kit, "--sdk", sdk, "--target", target) if good else ""
        add("cache.host." + sdk, bool(key and Path(key).is_file()), "Host cache " + sdk, "Run bk warmup", True)
    add("daemon.bkd", daemon(root), "Resident bkd", "Run bk warmup", True)
    failures = sum(c["status"] == "fail" for c in checks)
    warnings = sum(c["status"] == "warn" for c in checks)
    if args.json:
        print(json.dumps(dict(command="doctor", schema_version=1, checks=checks, ok=not failures, exit_code=int(bool(failures)),
                              warmup=warm, stages=[dict(name=c["id"], ok=c["status"] != "fail") for c in checks],
                              diagnostics=[diagnostic("doctor", c["id"], c["message"], fix=c["fix"],
                                           severity="error" if c["status"] == "fail" else "warning")
                                           for c in checks if c["fix"]])))
    else:
        print("BloodKit Doctor\nWorkspace:", root)
        for c in checks:
            print(" ", {"warn": "!", "fail": "✗"}.get(c["status"], "✓"), c["message"])
            if c["fix"]:
                print("    Fix:", c["fix"])
        print(f"Summary: {len(checks)-failures-warnings} passed, {warnings} warnings, {failures} failed")
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
