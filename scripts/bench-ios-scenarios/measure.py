#!/usr/bin/env python3
"""
Measures iPhone Simulator scenarios (BloodKit vs UIKit) using proc_pid_rusage v6:
  1. Cold launch to first frame
  2. Opening a page from a row
  3. Opening a sheet
  4. Typing 20 characters in a search field over 10,000 rows
  5. First rotation in a fresh process (portrait -> landscape)

Captures app instructions, backboardd instructions, total (app + backboardd),
and physical memory footprint (MiB) at each scenario, alternating UIKit and
BloodKit across N pairs per mode and reporting median and range.
"""
from __future__ import annotations

import argparse
import ctypes
import json
import os
from pathlib import Path
import re
import select
import statistics
import subprocess
import sys
import tempfile
import time


class rusage_info_v6(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_proc_start_abstime", ctypes.c_uint64),
        ("ri_proc_exit_abstime", ctypes.c_uint64),
        ("ri_child_user_time", ctypes.c_uint64),
        ("ri_child_system_time", ctypes.c_uint64),
        ("ri_child_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_child_interrupt_wkups", ctypes.c_uint64),
        ("ri_child_pageins", ctypes.c_uint64),
        ("ri_child_elapsed_abstime", ctypes.c_uint64),
        ("ri_diskio_bytesread", ctypes.c_uint64),
        ("ri_diskio_byteswritten", ctypes.c_uint64),
        ("ri_cpu_time_qos_default", ctypes.c_uint64),
        ("ri_cpu_time_qos_maintenance", ctypes.c_uint64),
        ("ri_cpu_time_qos_background", ctypes.c_uint64),
        ("ri_cpu_time_qos_utility", ctypes.c_uint64),
        ("ri_cpu_time_qos_legacy", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_initiated", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_interactive", ctypes.c_uint64),
        ("ri_billed_system_time", ctypes.c_uint64),
        ("ri_serviced_system_time", ctypes.c_uint64),
        ("ri_logical_writes", ctypes.c_uint64),
        ("ri_lifetime_max_phys_footprint", ctypes.c_uint64),
        ("ri_instructions", ctypes.c_uint64),
        ("ri_cycles", ctypes.c_uint64),
        ("ri_billed_energy", ctypes.c_uint64),
        ("ri_serviced_energy", ctypes.c_uint64),
        ("ri_interval_max_phys_footprint", ctypes.c_uint64),
        ("ri_runnable_time", ctypes.c_uint64),
        ("ri_flags", ctypes.c_uint64),
        ("ri_user_ptime", ctypes.c_uint64),
        ("ri_system_ptime", ctypes.c_uint64),
        ("ri_pinstructions", ctypes.c_uint64),
        ("ri_pcycles", ctypes.c_uint64),
        ("ri_energy_nj", ctypes.c_uint64),
        ("ri_penergy_nj", ctypes.c_uint64),
        ("ri_secure_time_in_system", ctypes.c_uint64),
        ("ri_secure_ptime_in_system", ctypes.c_uint64),
        ("ri_neural_footprint", ctypes.c_uint64),
        ("ri_lifetime_max_neural_footprint", ctypes.c_uint64),
        ("ri_interval_max_neural_footprint", ctypes.c_uint64),
        ("ri_reserved", ctypes.c_uint64 * 9),
    ]


_LIB = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
_LIB.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
_LIB.proc_pid_rusage.restype = ctypes.c_int


# proc_pid_rusage reports CPU time in Mach absolute ticks, including on Apple Silicon.
_timebase = (ctypes.c_uint32 * 2)()
if _LIB.mach_timebase_info(ctypes.byref(_timebase)) != 0 or not _timebase[1]:
    raise RuntimeError("mach_timebase_info failed")
_NUMER, _DENOM = _timebase


def rusage(pid: int) -> dict:
    ri = rusage_info_v6()
    rc = _LIB.proc_pid_rusage(pid, 6, ctypes.byref(ri))
    if rc != 0:
        raise RuntimeError(f"proc_pid_rusage({pid}) failed with rc={rc}")
    return {
        "instructions": int(ri.ri_instructions),
        "phys_footprint": int(ri.ri_phys_footprint),
        "resident_size": int(ri.ri_resident_size),
        "user_ns": ri.ri_user_time * _NUMER // _DENOM,
        "sys_ns": ri.ri_system_time * _NUMER // _DENOM,
    }


def find_backboardd_pid(udid: str) -> int:
    out = subprocess.check_output(
        ["xcrun", "simctl", "spawn", udid, "launchctl", "list"],
        text=True,
    )
    for line in out.splitlines():
        if line.endswith("com.apple.backboardd"):
            parts = line.split()
            if parts and parts[0].isdigit():
                return int(parts[0])
    raise RuntimeError(f"Could not locate com.apple.backboardd PID for simulator {udid}")


def terminate_app(udid: str, bundle_id: str) -> None:
    subprocess.run(
        ["xcrun", "simctl", "terminate", udid, bundle_id],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def read_fifo_line(fd: int, buf: bytearray, timeout_s: float = 30.0) -> str:
    deadline = time.monotonic() + timeout_s
    while True:
        nl = buf.find(b"\n")
        if nl != -1:
            line = buf[:nl].decode("utf-8", errors="replace").strip()
            del buf[: nl + 1]
            return line
        rem = deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("Timed out waiting for app driver response")
        r, _, _ = select.select([fd], [], [], rem)
        if not r:
            raise TimeoutError("Timed out waiting for app driver response")
        chunk = os.read(fd, 4096)
        if not chunk:
            raise EOFError("App FIFO closed unexpectedly")
        buf.extend(chunk)


def send_cmd(fd: int, cmd: str) -> None:
    os.write(fd, (cmd + "\n").encode("utf-8"))


SCENARIOS = [
    ("launch", "Cold launch to first frame"),
    ("open_page", "Open page from row"),
    ("open_sheet", "Open sheet"),
    ("search_20", "Search 20 characters"),
    ("rotate", "Rotate"),
]


def verify_search(response: str) -> None:
    match = re.fullmatch(r'DONE SEARCH_20 query="([^"]*)" count=([0-9]+) first="([^"]*)"', response)
    if not match or match.groups() != ("deliciosa - bed 11 #", "200", "Monstera Deliciosa - Bed 11 #11"):
        raise RuntimeError(f"Search verification failed: {response}")


def verify_rotation(response: str) -> None:
    match = re.fullmatch(r"DONE ROTATE ([1-9]\d*)x([1-9]\d*)->([1-9]\d*)x([1-9]\d*)", response)
    if match:
        w, h, new_w, new_h = map(int, match.groups())
        if h > w and new_w > new_h:
            return
    raise RuntimeError(f"Rotation verification failed: {response}")


def run_session(udid: str, bb_pid: int, bundle_id: str, label: str, run_idx: int,
                tiles: str, *, rotation_only: bool) -> dict:
    terminate_app(udid, bundle_id)
    time.sleep(0.6)

    with tempfile.TemporaryDirectory(prefix="bk_bench_fifo_") as td:
        in_fifo = os.path.join(td, "to_app.fifo")
        out_fifo = os.path.join(td, "from_app.fifo")
        os.mkfifo(in_fifo)
        os.mkfifo(out_fifo)

        # Open O_RDWR so neither side blocks during open()
        to_app_fd = os.open(in_fifo, os.O_RDWR)
        from_app_fd = os.open(out_fifo, os.O_RDWR)
        rbuf = bytearray()

        try:
            # Measure the complete request, including simctl and pre-main work.
            # The driver sends its PID so simctl exit cannot delay the sample.
            env = dict(os.environ, SIMCTL_CHILD_BK_TILED_SCROLL=tiles)
            cmd = ["xcrun", "simctl", "launch", udid, bundle_id,
                   "--bench-in", in_fifo, "--bench-out", out_fifo]
            bb0 = rusage(bb_pid)["instructions"]
            start = time.monotonic_ns()
            with subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, text=True) as launch:
                try:
                    line = read_fifo_line(from_app_fd, rbuf)
                    elapsed_ns = time.monotonic_ns() - start
                    match = re.fullmatch(r"FIRST_FRAME ([1-9][0-9]*)", line)
                    if not match:
                        raise RuntimeError(f"[{label} #{run_idx}] Launch failed: {line}")
                    app_pid = int(match[1])
                    app_ru = rusage(app_pid)
                    bb1 = rusage(bb_pid)["instructions"]
                    out, _ = launch.communicate(timeout=5)
                    if launch.returncode or out.strip() != f"{bundle_id}: {app_pid}":
                        raise RuntimeError(f"Unexpected simctl launch result: {out!r}")
                finally:
                    if launch.poll() is None:
                        launch.kill()

            rec = {} if rotation_only else {
                "launch": {
                    "pid": app_pid,
                    "app_instr": app_ru["instructions"],
                    "bb_instr": max(0, bb1 - bb0),
                    "total_instr": app_ru["instructions"] + max(0, bb1 - bb0),
                    "footprint_mb": app_ru["phys_footprint"] / 1048576.0,
                    "rss_mb": app_ru["resident_size"] / 1048576.0,
                    "first_frame_ms": elapsed_ns / 1e6,
                }
            }

            # Settle post-launch background simulator activity before interactive scenarios
            time.sleep(0.8)

            def measure_step(key: str, prep: str | None, go: str, reset: str | None) -> None:
                if prep:
                    send_cmd(to_app_fd, prep)
                    resp = read_fifo_line(from_app_fd, rbuf)
                    if resp != f"OK {prep}":
                        raise RuntimeError(f"[{label} #{run_idx}] {prep} failed: {resp}")
                    time.sleep(0.45)

                a0 = rusage(app_pid)
                b0 = rusage(bb_pid)
                send_cmd(to_app_fd, go)
                resp = read_fifo_line(from_app_fd, rbuf, timeout_s=30.0)
                a1 = rusage(app_pid)
                b1 = rusage(bb_pid)
                if go == "SEARCH_20":
                    if resp != "TYPED SEARCH_20":
                        raise RuntimeError(f"[{label} #{run_idx}] {go} failed: {resp}")
                    send_cmd(to_app_fd, "VERIFY_SEARCH")
                    resp = read_fifo_line(from_app_fd, rbuf)
                    verify_search(resp)
                elif go == "ROTATE":
                    verify_rotation(resp)
                elif not resp.startswith("DONE "):
                    raise RuntimeError(f"[{label} #{run_idx}] {go} failed: {resp}")

                da = max(0, a1["instructions"] - a0["instructions"])
                db = max(0, b1["instructions"] - b0["instructions"])
                rec[key] = {
                    "app_instr": da,
                    "bb_instr": db,
                    "total_instr": da + db,
                    "footprint_mb": a1["phys_footprint"] / 1048576.0,
                    "rss_mb": a1["resident_size"] / 1048576.0,
                    "detail": resp,
                }

                if reset:
                    send_cmd(to_app_fd, reset)
                    rresp = read_fifo_line(from_app_fd, rbuf)
                    if rresp != f"OK {reset}":
                        raise RuntimeError(f"[{label} #{run_idx}] {reset} failed: {rresp}")
                    time.sleep(0.55)

            if rotation_only:
                measure_step("rotate", None, "ROTATE", "RESET_ROTATE")
                rec["rotate"]["pid"] = app_pid
            else:
                measure_step("open_page", "PREP_PAGE", "OPEN_PAGE", "RESET_PAGE")
                measure_step("open_sheet", "PREP_SHEET", "OPEN_SHEET", "RESET_SHEET")
                measure_step("search_20", "PREP_SEARCH", "SEARCH_20", "RESET_SEARCH")

            send_cmd(to_app_fd, "QUIT")
            try:
                read_fifo_line(from_app_fd, rbuf, timeout_s=3.0)
            except Exception:
                pass
            return rec
        finally:
            os.close(to_app_fd)
            os.close(from_app_fd)
            terminate_app(udid, bundle_id)
            time.sleep(0.35)


def run_pair(udid: str, bb_pid: int, apps: dict[str, str], run_idx: int, tiles: str) -> dict:
    # Walking the virtual list to count matches must not warm the process
    # measured for rotation. Keep the same app order in both phases.
    records = {}
    for name, bid in apps.items():
        print(f"  {name}, launch through search", flush=True)
        records[name] = run_session(udid, bb_pid, bid, name, run_idx, tiles, rotation_only=False)
    for name, bid in apps.items():
        print(f"  {name}, rotation", flush=True)
        rotation = run_session(udid, bb_pid, bid, name, run_idx, tiles, rotation_only=True)["rotate"]
        if rotation["pid"] == records[name]["launch"]["pid"]:
            raise RuntimeError(f"{name} rotation reused the search PID")
        records[name]["rotate"] = rotation
    return records


METRICS = ["first_frame_ms", "app_instr", "bb_instr", "total_instr", "footprint_mb"]


def summarize(results):
    rows = []
    for key, title in SCENARIOS:
        for name, runs in results.items():
            row = {"scenario": title, "app": name}
            for metric in METRICS:
                if metric in runs[0][key]:
                    values = [run[key][metric] for run in runs]
                    row[metric] = [statistics.median(values), min(values), max(values)]
            rows.append(row)
    return rows


def table(tiles, summary):
    lines = [
        f"## Tiles {'on' if tiles == '1' else 'off'}",
        "",
        "| Scenario | App | Launch ms | App M | backboardd M | Total M | Footprint MiB |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for row in summary:
        cells = [row["scenario"], row["app"]]
        for metric in METRICS:
            if metric not in row:
                cells.append("—")
                continue
            scale = 1e6 if metric.endswith("_instr") else 1
            median, low, high = [v / scale for v in row[metric]]
            cells.append(f"{median:.1f} ({low:.1f}–{high:.1f})")
        lines.append("| " + " | ".join(cells) + " |")
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--udid", required=True)
    ap.add_argument("--bk-id", required=True)
    ap.add_argument("--uikit-id", required=True)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--tiles", choices=["0", "1", "both"], required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    if args.runs < 1:
        ap.error("--runs must be positive")

    bb_pid = find_backboardd_pid(args.udid)
    print(f"Simulator {args.udid} (backboardd PID={bb_pid})", flush=True)
    report = ["# iOS Simulator scenarios",
              "Rotation runs in a fresh process. Only the first launch contributes to launch metrics.",
              f"{args.runs} UIKit/BloodKit pairs per mode. Median (min–max). M = million instructions."]
    apps = {"UIKit": args.uikit_id, "BloodKit": args.bk_id}
    modes = {}
    for tiles in ("01" if args.tiles == "both" else args.tiles):
        results = {name: [] for name in apps}
        for r in range(1, args.runs + 1):
            print(f"Tiles {tiles}, pair {r}/{args.runs}", flush=True)
            for name, rec in run_pair(args.udid, bb_pid, apps, r, tiles).items():
                results[name].append(rec)
                for key, _ in SCENARIOS:
                    print(f"  {name} {key}: {json.dumps(rec[key])}", flush=True)
        summary = summarize(results)
        modes[tiles] = {"summary": summary, "raw": results}
        report.append(table(tiles, summary))
        print(report[-1], flush=True)

    data = {"udid": args.udid, "runs": args.runs, "rotation_protocol": "fresh_process", "modes": modes}
    (args.out / "results.json").write_text(json.dumps(data, indent=2) + "\n")
    (args.out / "summary.md").write_text("\n\n".join(report) + "\n")
    print(f"Raw results and summary saved in {args.out}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
