"""Exercise the host protocol without a booted simulator."""
import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

import measure


SEARCH = 'DONE SEARCH_20 query="deliciosa - bed 11 #" count=200 first="Monstera Deliciosa - Bed 11 #11"'
MAIN = [
    ("PREP_PAGE", "OK PREP_PAGE"), ("OPEN_PAGE", "DONE OPEN_PAGE depth=2"), ("RESET_PAGE", "OK RESET_PAGE"),
    ("PREP_SHEET", "OK PREP_SHEET"), ("OPEN_SHEET", "DONE OPEN_SHEET"), ("RESET_SHEET", "OK RESET_SHEET"),
    ("PREP_SEARCH", "OK PREP_SEARCH"), ("SEARCH_20", "TYPED SEARCH_20"),
    ("VERIFY_SEARCH", SEARCH), ("RESET_SEARCH", "OK RESET_SEARCH"),
]
ROTATE = [("ROTATE", "DONE ROTATE 402x874->874x402"), ("RESET_ROTATE", "OK RESET_ROTATE")]
REPLIES = dict(MAIN + ROTATE + [("QUIT", "BYE")])


class Timebase(unittest.TestCase):
    def test_cpu_ticks_are_converted_once(self):
        ri = measure.rusage_info_v6(ri_user_time=24_000_000, ri_system_time=3, ri_instructions=123)
        with patch.object(measure, "rusage_info_v6", return_value=ri), \
                patch.object(measure._LIB, "proc_pid_rusage", return_value=0), \
                patch.multiple(measure, _NUMER=125, _DENOM=3):
            result = measure.rusage(42)
        self.assertEqual(result["user_ns"], 1_000_000_000)
        self.assertEqual(result["sys_ns"], 125)
        self.assertEqual(result["instructions"], 123)


class Sessions(unittest.TestCase):
    def sample(self, *, replies=None, reuse_pid=False, tiles="0", runs=1):
        replies = replies or {}
        launches = []
        commands = []
        trace = []
        responses = []
        reads = {}

        def launch(args, *, env, **kwargs):
            name = args[4]
            pid = 100 + len(launches)
            if reuse_pid and len(launches) == 2:
                pid = 100
            launches.append((env["SIMCTL_CHILD_BK_TILED_SCROLL"], name, pid))
            commands.append([])
            responses.append(f"FIRST_FRAME {pid}")
            proc = MagicMock()
            proc.__enter__.return_value = proc
            proc.returncode = 0
            proc.communicate.return_value = (f"{name}: {pid}\n", None)
            return proc

        def send(fd, command):
            commands[-1].append(command)
            trace.append(command)
            responses.append(replies.get(command, REPLIES[command]))

        def receive(*args, **kwargs):
            response = responses.pop(0)
            trace.append(response)
            return response

        def usage(pid):
            trace.append(pid)
            reads[pid] = reads.get(pid, 0) + 1
            return {"instructions": pid * reads[pid], "phys_footprint": 1048576, "resident_size": 2097152}

        with tempfile.TemporaryDirectory() as out, contextlib.ExitStack() as stack:
            argv = ["measure.py", "--udid", "fake", "--bk-id", "bk", "--uikit-id", "ui",
                    "--tiles", tiles, "--runs", str(runs), "--out", out]
            stack.enter_context(patch.object(sys, "argv", argv))
            stack.enter_context(patch.object(measure.subprocess, "Popen", side_effect=launch))
            stack.enter_context(patch.object(measure.time, "sleep"))
            stack.enter_context(patch.object(measure, "terminate_app"))
            stack.enter_context(patch.object(measure, "find_backboardd_pid", return_value=42))
            stack.enter_context(patch.object(measure, "rusage", side_effect=usage))
            stack.enter_context(patch.object(measure, "send_cmd", side_effect=send))
            stack.enter_context(patch.object(measure, "read_fifo_line", side_effect=receive))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            self.assertEqual(measure.main(), 0)
            data = json.loads((Path(out) / "results.json").read_text())
            report = (Path(out) / "summary.md").read_text()
        self.assertEqual(responses, [])
        return data, launches, commands, report, trace

    def test_two_phases_preserve_each_primary_sample(self):
        data, launches, commands, report, trace = self.sample(tiles="both", runs=2)
        self.assertEqual(len(launches), 16)
        self.assertEqual(data["rotation_protocol"], "fresh_process")
        self.assertIn("fresh process", report)
        for mode in ("0", "1"):
            result = data["modes"][mode]
            self.assertEqual(len(result["summary"]), 10)
            for pair in range(2):
                start = int(mode) * 8 + pair * 4
                for offset, (name, bid) in enumerate([("UIKit", "ui"), ("BloodKit", "bk")]):
                    i = start + offset
                    record = result["raw"][name][pair]
                    self.assertEqual(launches[i], (mode, bid, 100 + i))
                    self.assertEqual(launches[i + 2], (mode, bid, 102 + i))
                    self.assertEqual(commands[i], [cmd for cmd, _ in MAIN] + ["QUIT"])
                    self.assertEqual(commands[i + 2], ["ROTATE", "RESET_ROTATE", "QUIT"])
                    self.assertEqual(record["launch"]["app_instr"], 100 + i)
                    self.assertEqual(record["launch"]["pid"], 100 + i)
                    self.assertEqual(record["rotate"]["app_instr"], 102 + i)
                    self.assertEqual(record["rotate"]["pid"], 102 + i)
                    self.assertNotIn("first_frame_ms", record["rotate"])
                    self.assertEqual(record["search_20"]["detail"], SEARCH)
        # Both counter samples must surround just the timed command. Verification
        # and resets can touch hundreds of rows or schedule another transition.
        for i, command in enumerate(trace):
            if command in ("SEARCH_20", "ROTATE"):
                pid = trace[i - 2]
                after = "VERIFY_SEARCH" if command == "SEARCH_20" else "RESET_ROTATE"
                self.assertEqual(trace[i - 1:i + 5], [42, command, REPLIES[command], pid, 42, after])

    def test_invalid_session_fails_the_pair(self):
        for command, bad in [
            ("VERIFY_SEARCH", SEARCH.replace("count=200", "count=199")),
            ("VERIFY_SEARCH", "FAIL SEARCH_20 missing_overlap"),
            ("RESET_SEARCH", "FAIL RESET_SEARCH 874x402"),
            ("ROTATE", "FAIL ROTATE transition_timeout"),
            ("ROTATE", "DONE ROTATE 402x874->402x874"),
            ("RESET_ROTATE", "FAIL RESET_ROTATE portrait_timeout"),
            ("RESET_ROTATE", "OK RESET_SEARCH"),
        ]:
            with self.subTest(command=command, bad=bad), self.assertRaises(RuntimeError):
                self.sample(replies={command: bad})
        with self.assertRaisesRegex(RuntimeError, "PID"):
            self.sample(reuse_pid=True)


if __name__ == "__main__":
    unittest.main()
