#!/usr/bin/python3
"""Unified, lock-aware `bk verify` runner: cheap tiers first, ok-only cache, small JSON verdict."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))
import bk_app
import verify_plan

LOCKS_ORDER = ("verify", "heavy", "blood", "entry_gen", "out_dir", "sim_udid")
AUDIT_FIX = {
    "craft-toolbar-budget": "Move the less-used buttons to p.toolbar_menu, or out of the player bar.",
    "craft-toolbar-primary": "Keep one .Primary, declared last, for the page's main action. Adding and deleting are .Plain.",
    "craft-toolbar-symbols-title": "Use an outline symbol, and a page title that isn't the app's name.",
    "craft-sidebar-density": "Keep to 8 places, 3 headings and 20 letters, without the app's name.",
    "craft-inspector-scope": "Leave the main action to the page's toolbar and don't repeat a heading.",
    "craft-empty-cta": "Give p.empty_state a button that adds the first one.",
    "craft-empty-copy": "Name what is missing in 2 to 5 words, then say how to change that in one sentence.",
    "craft-blank": "Show content, p.empty_state or a loading row.",
    "craft-grouped-buttons": "Put the action in the page's toolbar, or make it a row with s.button.",
    "craft-button-contrast": "Choose a darker colour for the button: s.prominent_button_tinted.",
    "craft-depth-cues": "Keep one border or one shadow around a surface, and no card in a card.",
    "craft-concentric-radii": "Make the inner radius the outer one minus the space between them.",
    "craft-inspector-void": "Show what is selected, or p.empty_state_plain that says nothing is.",
    "craft-ascii-ellipsis": "Write “…” instead of three full stops.",
    "craft-tabular-values": "Draw a time that changes with cv.mono_text.",
    "craft-hit-target": "Make what is clicked at least 32 x 32 pt on a Mac.",
    "pseudo-truncated": "Allow expanded localized text to wrap.",
    "hc-border": "Increase border contrast in high contrast mode.",
    "dwc-color-only": "Add a symbol or text alongside color.",
    "rtl-unmirrored": "Draw the canvas left to right. BloodKit mirrors it.",
    "rtl-bidi": "Isolate mixed-direction text.",
    "unreachable-menu": "Check clipping and overlapping controls at the center of the menu region.",
    "ax-trait": "Set the accessibility trait for the control.",
    "label-duplicate": "Give each control a distinct accessibility label.",
    "label": "Give the control or view a non-empty accessibility label (VoiceOver name).",
    "touch-target": "Make the hit area at least 44 x 44 pt.",
    "clipped": "Let text wrap or grow its row so it fits the narrowest profile.",
    "overflow": "Let text wrap or grow its row instead of overflowing its bounds.",
    "overlap": "Separate the overlapping controls into distinct rows or columns.",
    "contrast": "Raise contrast to at least 4.5:1 (3:1 for large text or symbols).",
}
STAGE_EXIT = {"lint": 1, "type": 3, "vm": 1, "audit": 1, "visual": 1, "live": 1, "heavy": 1}


def find_root():
    env = os.environ.get("BK_VERIFY_WORKSPACE")
    at = Path(env or os.getcwd()).resolve()
    for candidate in [at, *at.parents]:
        if (candidate / "workspace.blood").exists():
            return candidate
    return at


def env_for_tools():
    env = dict(os.environ)
    path = env.get("PATH", "")
    extra = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin"
    env["PATH"] = extra + (":" + path if path else "")
    env.setdefault("BLOOD_NO_VERDICT_CACHE", env.get("BLOOD_NO_VERDICT_CACHE", ""))
    env["BK_TRACE_DX_CHILD"] = "1"  # this process records the run once, with everything its children found
    return env


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path):
    try:
        return sha256(Path(path).read_bytes())
    except OSError:
        return "missing"


def collect_stage_inputs(root, app_dir, stage, mode):
    parts = [stage, mode, file_digest(root / "workspace.blood")]
    app_root = root / app_dir if app_dir and app_dir != "." else root
    pkg = app_root / "package.blood"
    if pkg.is_file():
        parts.append(file_digest(pkg))
    if app_root.is_dir():
        for p in sorted(app_root.rglob("*.blood")):
            if any(part in ("build", ".build", ".blood") for part in p.parts):
                continue
            try:
                parts.append(str(p.relative_to(root)) + ":" + sha256(p.read_bytes()))
            except OSError:
                pass
    # BloodKit itself: an app may edit its vendored copy, and a stale pass would hide what that broke.
    for folder in ("vendor/bloodkit", "bloodkit"):
        for base, dirs, names in os.walk(root / folder):
            dirs[:] = sorted(d for d in dirs if d not in ("build", ".build", ".blood"))
            for name in sorted(names):
                if name == "VERSION" or name.endswith((".blood", ".m", ".h", ".inc", ".metal", ".in")):
                    p = Path(base, name)
                    parts.append(str(p.relative_to(root)) + ":" + file_digest(p))
    for extra in ("bk.json", "ui_spec.json", f"{app_dir or '.'}/ui_spec.json"):
        p = root / extra
        if p.is_file():
            parts.append(extra + ":" + file_digest(p))
    blood = None
    for base in env_for_tools()["PATH"].split(os.pathsep):
        candidate = Path(base) / "blood"
        if candidate.is_file() and os.access(candidate, os.X_OK):
            blood = candidate
            break
    if blood:
        try:
            st = blood.stat()
            parts.append(f"blood:{blood}:{st.st_size}:{st.st_mtime_ns}")
        except OSError:
            pass
    for tool in ("bk_lint.py", "diagnostics.py", "bk_diag.py", "store_audit.py", "bk_plan.py", "audit.sh", "look-mac.sh", "bk_dev_ctl.py"):
        p = root / "scripts" / tool
        if not p.is_file():
            p = SCRIPTS / tool
        if p.is_file():
            try:
                st = p.stat()
                parts.append(f"tool:{tool}:{st.st_size}:{st.st_mtime_ns}")
            except OSError:
                pass
    if stage in ("audit", "visual"):
        report = root / "build" / ".verify" / ("visual-baseline" if stage == "visual" else "audit")
        if report.exists():
            parts.append(str(report))
    return sha256("|".join(parts).encode())


class Locks:
    def __init__(self, root):
        self.dir = root / "build" / ".verify" / "locks"
        self.dir.mkdir(parents=True, exist_ok=True)
        self.held = []

    def acquire(self, name, timeout_s):
        path = self.dir / (name + ".lock")
        fd = os.open(str(path), os.O_CREAT | os.O_RDWR, 0o644)
        deadline = time.monotonic() + max(0.0, timeout_s)
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                os.ftruncate(fd, 0)
                os.write(fd, f"{os.getpid()} {name}\n".encode())
                self.held.append((name, fd))
                return None
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    owner = ""
                    try:
                        os.lseek(fd, 0, 0)
                        owner = os.read(fd, 200).decode("utf-8", "replace").strip()
                    except OSError:
                        pass
                    os.close(fd)
                    return owner or "another process"
                time.sleep(0.05)

    def release_all(self):
        while self.held:
            _, fd = self.held.pop()
            try:
                fcntl.flock(fd, fcntl.LOCK_UN)
            except OSError:
                pass
            os.close(fd)


def run_command(cmd, cwd, timeout, env, log_path):
    log_path.parent.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    with open(log_path, "wb") as log:
        try:
            proc = subprocess.Popen(cmd, cwd=str(cwd), env=env, stdout=log, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, start_new_session=True)
        except FileNotFoundError as exc:
            log.write((str(exc) + "\n").encode())
            return 127, "", (time.monotonic() - started) * 1000.0, False
        try:
            proc.wait(timeout=max(0.001, timeout / 1000))
            timed_out = False
        except subprocess.TimeoutExpired:
            timed_out = True
            for sig in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(proc.pid, sig)
                except (ProcessLookupError, PermissionError):
                    pass
                try:
                    proc.wait(timeout=0.5)
                    break
                except subprocess.TimeoutExpired:
                    continue
        out = log_path.read_text(errors="replace")
        return (None if timed_out else proc.returncode), out, (time.monotonic() - started) * 1000.0, timed_out


WORKSPACE = None  # set by main


def relative(text):
    """`text` without the workspace's own path, which is nobody's business and wastes the verdict's bytes."""
    root = WORKSPACE or find_root()
    for prefix in sorted({str(root), os.path.realpath(root), os.path.abspath(root)}, key=len, reverse=True):
        text = text.replace(prefix + os.sep, "").replace(prefix, ".")
    home = os.path.expanduser("~")
    return text.replace(home + os.sep, "~" + os.sep) if len(home) > 1 else text


def make_finding(stage, rule, message, file=None, line=None, column=None, fix="", severity="error", extra=None):
    file_text = relative(str(file)) if file else ""
    message, fix = relative(message or ""), relative(fix or "")
    at = f"{file_text}:{line}:{column}" if file_text and line else (file_text or stage)
    msg = (message or "").strip().replace("\n", " ")
    finding = {
        "id": hashlib.sha1(f"{stage}|{rule}|{file_text}|{line}|{msg}".encode()).hexdigest()[:8],
        "stage": stage, "sev": severity, "rule": rule,
        "msg": msg[:140], "at": at, "fix": (fix or "")[:120],
    }
    if extra:
        finding["data"] = extra
    return finding


def decode_json_log(text, needle=None):
    decoder = json.JSONDecoder()
    for match in re.finditer(r"\{", text):
        try:
            obj, _ = decoder.raw_decode(text, match.start())
            if needle is None or needle in obj:
                return obj
        except ValueError:
            continue
    return None


def parse_lint(out):
    findings = []
    obj = decode_json_log(out, "diagnostics")
    if not obj:
        return None, findings
    for d in obj.get("diagnostics", []):
        sev = d.get("severity", "error")
        if sev not in ("error", "warning"):
            continue
        findings.append(make_finding("lint", d.get("code", "lint"), d.get("message", ""),
                                     d.get("file"), d.get("line"), d.get("column"),
                                     d.get("fix") or "", sev))
    return obj, findings


def parse_type(out, root):
    findings = []
    obj = decode_json_log(out, "diagnostics")
    if not obj:
        return None, findings
    try:
        import diagnostics as diag
        items = list(diag.blood(obj, "blood.check"))
    except Exception:
        items = []
    try:
        import bk_diag
        bk_diag.enrich_all(items, root=root)
    except Exception:
        pass
    for d in items:
        # Edits and suggestions go to the full report only; the verdict drops "data".
        extra = {k: d[k] for k in ("edits", "suggestions", "receiver", "related", "hint") if d.get(k)}
        findings.append(make_finding("type", d.get("code", "type"), d.get("message", ""),
                                     d.get("file"), d.get("line"), d.get("column"),
                                     d.get("fix") or "", d.get("severity", "error"), extra or None))
    if not obj.get("ok", False) and not findings:
        for raw in obj.get("diagnostics", []):
            text = str(raw)
            loc = re.search(r"([^\s:()]+\.blood):(\d+):(\d+)", text)
            code_match = re.search(r"rejected (\w+):\s*(.*)", text)
            findings.append(make_finding("type", code_match.group(1) if code_match else "type",
                                         code_match.group(2) if code_match else text,
                                         loc.group(1) if loc else None,
                                         int(loc.group(2)) if loc else None,
                                         int(loc.group(3)) if loc else None))
    return obj, findings


def _lexical_lint_findings(root, target):
    import bk_lint as bl
    app_root = root / target if target not in ("", ".") else root
    if not (app_root / "src").is_dir():
        return []
    symbols = None
    cache_path = None
    key = "none"
    try:
        import tempfile
        st = bl.CATALOG.stat() if bl.CATALOG.exists() else None
        key = f"{st.st_mtime_ns}:{st.st_size}" if st else "none"
        cache_path = Path(tempfile.gettempdir()) / f"bk_symbols_{os.getuid()}.json"
        if cache_path.is_file():
            cached = json.loads(cache_path.read_text())
            if cached.get("key") == key and isinstance(cached.get("symbols"), dict):
                symbols = cached["symbols"]
    except Exception:
        symbols = None
    if symbols is None:
        symbols = bl.catalog()
        if cache_path is not None and symbols:
            try:
                tmp_cache = cache_path.with_suffix(".tmp")
                tmp_cache.write_text(json.dumps({"key": key, "symbols": symbols}, separators=(",", ":")))
                os.replace(tmp_cache, cache_path)
            except OSError:
                pass
    files = {p: p.read_text() for p in sorted((app_root / "src").rglob("*.blood"))}
    parsed = {p: bl.tokenize(s) for p, s in files.items()}
    uses = set()
    for t, _, pairs in parsed.values():
        for j, v in enumerate(t):
            if j and t[j - 1] == ".":
                after = pairs.get(j + 1, j) + 1 if t[j + 1:j + 2] == ["("] else j + 1
                if t[after:after + 1] != ["=>"]:
                    uses.add(v)
    out = []
    funcs = bl.functions(parsed)
    for path, source in files.items():
        for d in bl.scan(path, source, parsed[path], uses, symbols, funcs):
            sev = d.get("severity", "error")
            if sev not in ("error", "warning"):
                continue
            out.append(make_finding("lint", d.get("code", "lint"), d.get("message", ""),
                                    d.get("file"), d.get("line"), d.get("column"),
                                    d.get("fix") or "", sev))
    return out


def _store_findings(root, app_dir, strict):
    """`bk audit --store` on the sources: offline, and a few milliseconds."""
    import store_audit
    if not (root / app_dir / "src").is_dir():
        return []
    result = store_audit.run(argparse.Namespace(
        root=str(root), app=app_dir, bundle=None, platform="ios" if "ios" in bk_app.platforms(root) else "mac",
        icon=None, privacy_manifest=None))
    return [make_finding("lint", f["rule"], f["detail"], f["path"], f["line"], 1 if f["line"] else None, f["fix"],
                         f["severity"])
            for f in result["findings"] if f["severity"] == "error" or strict and f["severity"] == "warning"]


def _plan_findings(root, app_dir, strict):
    for path in (root / app_dir / "ui_spec.json", root / "ui_spec.json"):
        if path.is_file():
            import bk_plan
            _, items = bk_plan.analyse(str(path), strict=strict)
            return [make_finding("lint", d["code"], d["message"], path, d["line"], d["column"], d["fix"])
                    for d in items if d["severity"] == "error"]
    return []


def stage_lint(root, plan, args, env, deadline, logs):
    started = time.monotonic()
    app_dir = plan["selected"].get("app") or "."
    target = app_dir
    import bk_lint
    try:
        lexical = _lexical_lint_findings(root, target)
        for gate in (_store_findings, _plan_findings):
            lexical += gate(root, target, args.strict)
    except Exception as exc:
        return "error", 0, [make_finding("lint", "lint/internal", str(exc))], None

    def blocks(finding):
        return finding["sev"] == "error" or ((args.strict or not args.allow_warnings)
                and finding["sev"] == "warning" and finding["rule"] not in bk_lint.ADVISORY)

    blocking_lex = [f for f in lexical if blocks(f)]
    if blocking_lex:
        return "fail", (time.monotonic() - started) * 1000.0, blocking_lex, None
    cmd = ["blood", "lint", "--json", target]
    rc, out, elapsed, timed_out = run_command(cmd, root, remaining(deadline), env, logs / "lint.log")
    if timed_out:
        return "timeout", elapsed, [], "run --stage lint --budget-ms 2000"
    import diagnostics as diag
    findings = []
    try:
        obj = json.loads(out)
        items = list(diag.blood(obj, "blood.lint"))
        if rc != 0 and not items:
            items = [diag.diagnostic("blood.lint", "failed", out.strip()[-500:] or "blood lint failed")]
    except (ValueError, TypeError, KeyError, AttributeError):
        return "error", elapsed, [make_finding("lint", "lint/invalid-output", out[-300:])], None
    for d in items:
        sev = d.get("severity", "error")
        if sev not in ("error", "warning"):
            continue
        findings.append(make_finding("lint", d.get("code", "lint"), d.get("message", ""),
                                     d.get("file"), d.get("line"), d.get("column"),
                                     d.get("fix") or "", sev))
    findings.extend(lexical)
    blocking = [f for f in findings if blocks(f)]
    if blocking:
        return "fail", (time.monotonic() - started) * 1000.0, blocking, None
    if rc not in (0, 1) and not findings:
        return "error", elapsed, [make_finding("lint", "lint/crashed", f"blood lint exited {rc}", fix="Run ./bin/bk lint")], None
    return "pass", (time.monotonic() - started) * 1000.0, [], None


def stage_type(root, plan, args, env, deadline, logs):
    findings, note = [], None
    changed = set(plan.get("changed", []))
    for rel in sorted(changed):
        p = root / rel
        if rel.endswith(".py") and p.is_file():
            try:
                compile(p.read_text(), str(rel), "exec")
            except SyntaxError as exc:
                findings.append(make_finding("type", "static/syntax", str(exc), rel, exc.lineno, exc.offset))
        elif rel.endswith(".sh") and p.is_file():
            rc, out, elapsed, timed_out = run_command(["/bin/bash", "-n", str(p)], root, remaining(deadline), env, logs / "static.log")
            if timed_out:
                return "timeout", elapsed, [], "run --stage type"
            if rc != 0:
                findings.append(make_finding("type", "static/shell", out.strip() or "bash -n failed", rel))
    native_changed = any(rel.startswith(("bloodkit/mac/", "bloodkit/ios/")) or rel.endswith((".m", ".h", ".inc"))
                         for rel in changed)
    kit = root / "bloodkit" if (root / "bloodkit" / "package.blood").is_file() else root / "vendor" / "bloodkit"
    if native_changed and kit.is_dir() and (kit / "mac" / "bloodkit_appkit.m").is_file():
        only = bk_app.platforms(root)
        for sdk, minver, argv in (("macosx", "-mmacosx-version-min=14.0", ["mac/bloodkit_appkit.m"]),
                                  ("iphonesimulator", "-mios-simulator-version-min=17.4", ["ios/bloodkit_uikit.m"]),
                                  ("iphoneos", "-miphoneos-version-min=17.4", ["ios/bloodkit_uikit.m"])):
            if ("macos" if sdk == "macosx" else "ios") not in only:
                note = (note + ", " if note else "native code skipped by platforms in bk.json: ") + sdk
                continue
            cmd = ["xcrun", "--sdk", sdk, "clang", "-arch", "arm64", minver, "-std=c23", "-fobjc-arc", "-O2",
                   "-Wall", "-Wextra", "-Werror", "-Wno-c23-extensions", f"-I{kit / 'mac'}", "-fsyntax-only"]
            for f in [*argv, "mac/bloodkit_metal.m", "mac/bloodkit_audio.m", "mac/bloodkit_net.m",
                      "mac/bloodkit_path.m", "mac/bloodkit_dev.m", "dev/bloodkit_dev.m"]:
                p = kit / f
                if p.is_file():
                    cmd.append(str(p))
            rc, out, elapsed, timed_out = run_command(cmd, root, remaining(deadline), env, logs / f"clang-{sdk}.log")
            if timed_out:
                return "timeout", elapsed, [], "run --stage type"
            if rc != 0:
                findings.append(make_finding("type", "clang", out.strip()[:1000] or "clang failed", str(kit), fix="Fix the native compile error"))
    if findings:
        return "fail", sum(0.0 for _ in findings), findings, None
    app_dir = plan["selected"].get("app") or "."
    cmd = ["blood", "check", "--all-errors", "--json"]
    if app_dir and app_dir != ".":
        cmd.append(app_dir)
    rc, out, elapsed, timed_out = run_command(cmd, root, remaining(deadline), env, logs / "type.log")
    if timed_out:
        return "timeout", elapsed, [], "run --stage type --budget-ms 30000"
    obj, findings = parse_type(out, root)
    if obj is None:
        return "error", elapsed, [make_finding("type", "type/invalid-output", out[-300:], fix="Run ./bin/bk doctor")], None
    if rc == 0 and obj.get("ok") is True and not findings:
        return "pass", elapsed, [], note
    if not findings:
        findings.append(make_finding("type", "type/failed", "blood check refused the workspace"))
    if remaining(deadline) > 100 and obj.get("diagnostics"):
        # One extra compiler invocation. Keep the original error even if the stub fails.
        import bk_diag, shutil, tempfile
        first = next(iter(bk_diag._parse_check_json(json.dumps(obj))), {})
        rel = first.get("file")
        if rel and first.get("line") and (root / rel).is_file():
            try:
                rel = (root / rel).resolve().relative_to(root)
                with tempfile.TemporaryDirectory(prefix="bk_verify_") as tmp:
                    shutil.copytree(root, tmp, dirs_exist_ok=True, symlinks=True,
                                    ignore=shutil.ignore_patterns(".git", "build", ".build", ".blood", "node_modules"))
                    if (Path(tmp) / rel).is_file() and bk_diag._stub_statement(tmp, rel, first["line"]):
                        _, raw, ms, _ = run_command(cmd, Path(tmp), min(5000, remaining(deadline)), env, logs / "sweep.log")
                        elapsed += ms
                        _, extra = parse_type(raw, Path(tmp))
                        findings.extend(f for f in extra if f["id"] != findings[0]["id"])
            except (OSError, ValueError):
                pass  # shadow diagnostics are supplemental
    for f in findings:
        data = f.get("data", {})
        if not f["fix"]:
            f["fix"] = data.get("hint") or str(next(iter(data.get("suggestions", [])), ""))[:120]
    findings.sort(key=lambda f: not f["fix"])
    return "fail", elapsed, findings, None


def stage_vm(root, plan, args, env, deadline, logs):
    packages = plan["selected"].get("packages") or [plan["selected"].get("app") or "."]
    findings, elapsed = [], 0
    for index, target in enumerate(packages):
        cmd = ["blood", "test"] + ([target] if target != "." else []) + ["--engine", "vm", "--json"]
        rc, out, ms, timed_out = run_command(cmd, root, remaining(deadline), env, logs / f"vm-{index}.log")
        elapsed += ms
        if timed_out:
            return "timeout", elapsed, [], "run --stage vm --budget-ms 60000"
        obj = decode_json_log(out) or {}
        if rc == 0 and obj.get("ok") is True and obj.get("refused", 0) == 0:
            continue
        detail = next((c.get("refusal") or (c.get("observation") or {}).get("detail")
                       for c in obj.get("choices", []) if c.get("refusal") or (c.get("observation") or {}).get("detail")), None)
        findings.append(make_finding("vm", "vm/failed", f"{target}: {detail or out[-300:] or 'no test result'}",
                                     fix=f"Run blood test {target} --engine vm --json"))
    return "fail" if findings else "pass", elapsed, findings, None


def stage_ios(root, plan, args, env, deadline, logs):
    if "ios" not in bk_app.platforms(root):
        return "skipped", 0.0, [], "platforms in bk.json"
    cmd = [str(root / "bin/bk"), "build", "ios", "--app", plan["selected"]["app"]]
    rc, out, ms, timeout = run_command(cmd, root, remaining(deadline), env, logs / "ios-sim.log")
    if timeout:
        return "timeout", ms, [], None
    if rc:
        return "fail", ms, [make_finding("ios-sim", "build/ios", out.strip()[-300:])], None
    return "pass", ms, [], None


def stage_audit(root, plan, args, env, deadline, logs):
    app_dir = plan["selected"].get("app") or "."
    script = root / "scripts" / "audit.sh"
    if not script.is_file():
        script = SCRIPTS / "audit.sh"
    if not script.is_file():
        return "skipped", 0.0, [], None
    env = dict(env, BK_AUDIT_ROOT=str(root))
    cmd = ["/bin/bash", str(script), "--app", app_dir, "--beauty", "--json"]
    rc, out, elapsed, timed_out = run_command(cmd, root, remaining(deadline), env, logs / "audit.log")
    if timed_out:
        return "timeout", elapsed, [], "run --stage audit --budget-ms 60000"
    obj = decode_json_log(out, "findings")
    if not obj or not obj.get("frames") or not (obj.get("controls") or obj.get("texts")) or not isinstance(obj.get("findings"), list):
        return "error", elapsed, [make_finding("audit", "audit/could-not-run", (out.strip().splitlines() or ["audit failed"])[-1], fix="Run ./bin/bk doctor")], None
    findings = []
    seen = set()
    for f in obj.get("findings", []):
        rule = f.get("rule", "fault")
        sev = f.get("severity", "error")
        if sev != "error" and not (args.strict and sev == "warning"):
            continue
        ident = (rule, f.get("page"), f.get("id"), f.get("axis"), f.get("source"))
        if ident in seen:
            continue
        seen.add(ident)
        detail = f.get("detail") or f.get("message") or rule
        msg = f"{detail} ({f.get('page', 'page')})"
        findings.append(make_finding("audit", "audit/" + rule, msg,
                                     "audit:" + str(f.get("page", "")), None, None,
                                     AUDIT_FIX.get(rule, "Fix the layout or accessibility fault."),
                                     severity="error" if sev == "error" else "warning",
                                     extra={"profile": f.get("profile"), "rect": [f.get("x"), f.get("y"), f.get("w"), f.get("h")]}))
    if findings:
        return "fail", elapsed, findings, None
    if rc != 0:
        return "error", elapsed, [make_finding("audit", "audit/could-not-run", (out.strip().splitlines() or ["audit failed"])[-1], fix="Run ./bin/bk doctor")], None
    return "pass", elapsed, [], None


def stage_visual(root, plan, args, env, deadline, logs):
    script = root / "scripts" / "look-mac.sh"
    if not script.is_file():
        return "skipped", 0.0, [], None
    app_dir = plan["selected"].get("app") or "."
    baseline = root / "build" / ".verify" / "visual-baseline"
    cmd = [str(root / "bin/bk"), "look", "mac", "--app", app_dir, "--baseline", str(baseline)]
    rc, out, elapsed, timed_out = run_command(cmd, root, remaining(deadline), env, logs / "visual.log")
    if timed_out:
        return "timeout", elapsed, [], "run --stage visual --budget-ms 120000"
    if rc == 0:
        return "pass", elapsed, [], None
    if rc == 1:
        msg = "; ".join(line.strip() for line in out.splitlines() if "changed=" in line)[:140] or "visual pixels changed"
        return "fail", elapsed, [make_finding("visual", "visual/pixel-diff", msg, "look:mac", fix="Inspect the diff, refresh baseline if intended")], None
    return "error", elapsed, [make_finding("visual", "visual/could-not-run", (out.strip().splitlines() or ["look mac failed"])[-1], fix="Run ./bin/bk doctor")], None


def stage_live(root, plan, args, env, deadline, logs):
    dev = root / "build" / ".dev"
    if not dev.is_dir():
        return "skipped", 0.0, [], None
    tool = root / "scripts" / "bk_dev_ctl.py"
    if not tool.is_file():
        tool = SCRIPTS / "bk_dev_ctl.py"
    rc, out, elapsed, timed_out = run_command([sys.executable, "-B", str(tool), "a11y", "--root", str(root)],
                                              root, min(remaining(deadline), 5000.0), env, logs / "live.log")
    if timed_out:
        return "timeout", elapsed, [], "retry with a longer budget"
    if rc == 0:
        return "pass", elapsed, [], None
    return "fail", elapsed, [make_finding("live", "live/no-app", (out.strip().splitlines() or ["no live app"])[-1], fix="Start ./bin/bk dev or rerun")], None


def stage_heavy(root, plan, args, env, deadline, logs):
    suites = (plan["selected"].get("heavy_suites") or [])
    if not suites or not all((root / s).is_file() for s in suites):
        return "skipped", 0.0, [], None
    for suite in suites:
        rc, out, elapsed, timed_out = run_command(["/bin/bash", str(root / suite)], root, remaining(deadline), env, logs / "heavy.log")
        if timed_out:
            return "timeout", elapsed, [], "run --stage heavy --budget-ms 600000"
        if rc != 0:
            return "fail", elapsed, [make_finding("heavy", "heavy/failed", (out.strip().splitlines() or [suite])[-1][:200], suite)], None
    return "pass", elapsed, [], None


STAGES = {"ios-sim": stage_ios, "lint": stage_lint, "type": stage_type, "vm": stage_vm, "audit": stage_audit,
          "visual": stage_visual, "live": stage_live, "heavy": stage_heavy}


def remaining(deadline):
    return max(0.0, (deadline - time.monotonic()) * 1000.0)


def truncate(text, limit):
    text = (text or "").strip()
    return text if len(text) <= limit else text[: max(0, limit - 1)].rstrip() + "…"


def encode_verdict(verdict):
    for max_findings in (3, 2, 1, 0):
        for msg_cap, fix_cap in ((140, 120), (100, 80), (64, 48), (40, 32)):
            v = json.loads(json.dumps(verdict))
            findings = v.get("findings", [])[:max_findings]
            for f in findings:
                f["msg"] = truncate(f.get("msg", ""), msg_cap)
                f["fix"] = truncate(f.get("fix", ""), fix_cap)
                f.pop("data", None)
            total = len(verdict.get("findings", []))
            v["findings"] = findings
            if total > len(findings):
                v["suppressed"] = total - len(findings)
            elif "suppressed" in v and v["suppressed"] == 0:
                v.pop("suppressed", None)
            data = json.dumps(v, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
            if len(data) < 1800:
                return data
    return json.dumps({"schema": 1, "cmd": "verify", "ok": False, "exit": 1, "status": "failed"}, separators=(",", ":")).encode()


def write_full_report(root, report):
    verify_dir = root / "build" / ".verify"
    verify_dir.mkdir(parents=True, exist_ok=True)
    path = verify_dir / "last.json"
    tmp = verify_dir / "last.json.tmp"
    tmp.write_text(json.dumps(report, indent=1, ensure_ascii=False) + "\n")
    os.replace(tmp, path)
    return path


def load_cache(root):
    path = root / "build" / ".verify" / "cache.json"
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def save_cache(root, cache):
    verify_dir = root / "build" / ".verify"
    verify_dir.mkdir(parents=True, exist_ok=True)
    path = verify_dir / "cache.json"
    tmp = verify_dir / "cache.json.tmp"
    tmp.write_text(json.dumps(cache, separators=(",", ":")))
    os.replace(tmp, path)


def usage_error(message):
    print(json.dumps({"schema": 1, "cmd": "verify", "ok": False, "exit": 2, "status": "error",
                      "findings": [], "next": {"do": "fix-env", "hint": message}}, separators=(",", ":")))
    return 2


def main(argv=None):
    started = time.monotonic()
    parser = argparse.ArgumentParser(prog="bk verify", add_help=True)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--fast", action="store_true")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--plan", action="store_true")
    parser.add_argument("--stage")
    parser.add_argument("--since")
    parser.add_argument("--app")
    parser.add_argument("--budget-ms", type=int)
    parser.add_argument("--no-cache", action="store_true")
    parser.add_argument("--ios-sim", action="store_true")
    parser.add_argument("--allow-warnings", action="store_true")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--wait", action="store_true")
    parser.add_argument("--lock-timeout", type=float, default=None)
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return 2 if exc.code else 0
    mode = "full" if args.full else "fast"
    root = find_root()
    globals()["WORKSPACE"] = root
    try:
        plan = verify_plan.plan([] if args.stage else verify_plan.changed_paths(root, args.since),
                                root, mode, args.stage, args.app, args.ios_sim)
    except ValueError as exc:
        return usage_error(str(exc))
    if root == Path("/") or not (root / "workspace.blood").exists():
        return usage_error("no workspace.blood in this folder or above it")
    try:
        bk_app.platforms(root)
    except bk_app.Stop as exc:
        return usage_error(str(exc))
    if args.plan:
        data = json.dumps(plan, separators=(",", ":"), ensure_ascii=False).encode()
        sys.stdout.write(data.decode() + "\n")
        return 0
    budget_ms = args.budget_ms if args.budget_ms is not None else (600000 if mode == "full" else 20000)
    deadline = started + max(0.0, budget_ms) / 1000.0
    env = env_for_tools()
    if args.lock_timeout is not None:
        lock_timeout = args.lock_timeout
    else:
        lock_timeout = 7200.0 if (args.wait or mode == "full") else 0.0

    verify_dir = root / "build" / ".verify"
    logs = verify_dir / "logs"
    locks = Locks(root)
    tiers = plan["tiers"]
    needed = ["verify"]
    if "heavy" in tiers:
        needed.append("heavy")
    if any(t in tiers for t in ("lint", "type", "vm", "audit", "visual", "heavy", "ios-sim")):
        needed.append("blood")
    if any(t in tiers for t in ("audit", "visual", "ios-sim")):
        needed.extend(["entry_gen", "out_dir"])
    if "visual" in tiers:
        needed.append("sim_udid")
    busy_owner = None
    for name in LOCKS_ORDER:
        if name in needed:
            busy_owner = locks.acquire(name, lock_timeout)
            if busy_owner is not None:
                break
    if busy_owner is not None:
        locks.release_all()
        elapsed = (time.monotonic() - started) * 1000.0
        verdict = {
            "schema": 1, "cmd": "verify", "mode": mode, "ok": False, "exit": 75, "status": "busy",
            "ms": round(elapsed), "stages": [], "findings": [],
            "next": {"do": "wait", "hint": f"lock held by {truncate(busy_owner, 60)}",
                     "rerun": "bk verify --json --wait"},
        }
        write_full_report(root, verdict)
        sys.stdout.buffer.write(encode_verdict(verdict) + b"\n")
        return 75

    cache = {} if args.no_cache else load_cache(root)
    stages_out = []
    all_findings = []
    stage_keys = {}
    status = "passed"
    exit_code = 0
    failing_tier = None
    timed_out = []
    last_run = None
    try:
        for tier in tiers:
            last_run = tier
            if status in ("failed", "error", "incomplete"):
                stages_out.append({"name": tier, "ok": None, "skipped": f"blocked-by:{failing_tier or timed_out[-1] if timed_out else 'budget'}"})
                continue
            if remaining(deadline) <= 0:
                status = "incomplete"
                exit_code = 124
                timed_out.append(tier)
                stages_out.append({"name": tier, "ok": None, "skipped": "budget"})
                continue
            key = None if args.no_cache or tier in ("live", "heavy", "visual", "ios-sim") else collect_stage_inputs(root, plan["selected"].get("app", "."), tier, mode)
            if key is not None:
                packages = plan["selected"]["packages"]
                inputs = [key, packages, args.strict, args.allow_warnings, file_digest(__file__)]
                for pkg in packages:
                    if pkg != plan["selected"]["app"]:
                        inputs.append(collect_stage_inputs(root, pkg, tier, mode))
                key = sha256(json.dumps(inputs).encode())
                stage_keys[tier] = key
            if key is not None and key in cache and cache[key].get("ok") is True:
                note = cache[key].get("note")
                stages_out.append(dict({"name": tier, "ok": True, "ms": 0, "cache": "hit"}, **({"note": note} if note else {})))
                continue
            result, elapsed, findings, hint = STAGES[tier](root, plan, args, env, deadline, logs)
            if result == "timeout":
                status = "incomplete"
                exit_code = 124
                failing_tier = tier
                timed_out.append(tier)
                stages_out.append({"name": tier, "ok": None, "ms": round(elapsed), "cache": "miss", "skipped": "budget"})
                break
            if result == "skipped":
                stages_out.append({"name": tier, "ok": None, "ms": 0, "skipped": hint or "not-applicable"})
                continue
            if result == "pass":
                stages_out.append(dict({"name": tier, "ok": True, "ms": round(elapsed), "cache": "miss"}, **({"note": hint} if hint else {})))
                if key is not None:
                    cache[key] = dict({"ok": True, "ms": round(elapsed)}, **({"note": hint} if hint else {}))
                continue
            # fail or error
            stages_out.append({"name": tier, "ok": False, "ms": round(elapsed), "cache": "miss", "errors": len(findings)})
            all_findings.extend(findings)
            failing_tier = tier
            status = "error" if result == "error" else "failed"
            exit_code = STAGE_EXIT.get(tier, 1) if result == "fail" else 3
            if hint:
                pass
            break
        # mark stages after the failing/timed-out one
        if status in ("failed", "error", "incomplete"):
            seen = False
            for i, st in enumerate(stages_out):
                if st["name"] == failing_tier or st.get("ok") is False or st.get("skipped") == "budget":
                    seen = True
                if seen and i + 1 < len(stages_out):
                    if stages_out[i + 1].get("skipped") is None:
                        stages_out[i + 1]["skipped"] = f"blocked-by:{failing_tier or 'budget'}"
                        stages_out[i + 1]["ok"] = None
            # ensure every planned tier appears once
            names = [s["name"] for s in stages_out]
            for tier in tiers:
                if tier not in names:
                    stages_out.append({"name": tier, "ok": None, "skipped": f"blocked-by:{failing_tier or 'budget'}"})
        if not args.no_cache:
            save_cache(root, cache)
    finally:
        locks.release_all()

    elapsed = (time.monotonic() - started) * 1000.0
    ok = status == "passed"
    verdict = {
        "schema": 1, "cmd": "verify", "mode": mode, "ok": ok, "exit": exit_code,
        "status": status, "tier": failing_tier or last_run or "lint",
        "ms": round(elapsed), "stages": stages_out,
        "findings": all_findings[:3],
    }
    if len(all_findings) > 3:
        verdict["suppressed"] = len(all_findings) - 3
    if status == "passed":
        verdict["next"] = {"do": "done", "hint": "Verified; no action needed"}
    elif status == "incomplete":
        verdict["next"] = {"do": "rerun", "hint": f"Budget {budget_ms} ms exceeded; raise --budget-ms or run --stage {failing_tier or 'lint'}",
                           "rerun": "bk verify --json --budget-ms 120000"}
    elif status == "error":
        verdict["next"] = {"do": "fix-env", "hint": (all_findings[0]["fix"] if all_findings and all_findings[0].get("fix") else "Fix the toolchain with ./bin/bk doctor"),
                           "rerun": "bk verify --json"}
    else:
        verdict["next"] = {"do": "edit", "hint": f"Fix {all_findings[0]['id'] if all_findings else 'the finding'}, then rerun",
                           "rerun": "bk verify --json"}
    if status == "incomplete":
        verdict["timed_out"] = timed_out
    verdict["full"] = "build/.verify/last.json"
    full_report = {
        "schema": 1, "cmd": "verify", "plan": plan, "status": status, "exit": exit_code,
        "ms": round(elapsed), "stages": stages_out, "findings": all_findings,
        "stage_keys": stage_keys, "budget_ms": budget_ms,
    }
    write_full_report(root, full_report)
    try:
        import trace_dx
        trace_dx.command("verify", [dict(f.get("data") or {}, code=f["rule"], message=f["msg"], stage=f["stage"],
                                         severity=f["sev"], fix=f["fix"]) for f in all_findings],
                         ok, str(root), elapsed, mode)
        trace_dx.vendor(plan.get("changed", []), str(root))
    except ImportError:
        pass
    encoded = encode_verdict(verdict)
    if args.json:
        sys.stdout.buffer.write(encoded + b"\n")
    else:
        print(f"verify: {status} ({round(elapsed)} ms)")
        for st in stages_out:
            mark = "ok" if st.get("ok") is True else ("skip" if st.get("ok") is None else "FAIL")
            extra = f" {st.get('cache')}" if st.get("cache") == "hit" else (f" ({st.get('skipped')})" if st.get("skipped") else "")
            print(f"  {mark:4} {st['name']}{extra}" + (f" ({st['note']})" if st.get("note") else ""))
        for f in all_findings[:3]:
            print(f"  {f['id']} {f['rule']} {f['at']}: {f['msg']}")
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
