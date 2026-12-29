"""Normalize compiler output while leaving the existing human CLI intact."""
import json
import os
import re
import subprocess
import sys
from urllib.parse import unquote


def diagnostic(stage, code, message, file=None, line=None, column=None, fix=None, severity="error"):
    return dict(stage=stage, code=code, message=message, file=file, line=line,
                column=column, fix=fix, severity=severity)


def report(command, stages, findings, status):
    print(json.dumps(dict(schema_version=1, command=command, ok=status == 0,
                          exit_code=status, stages=stages, diagnostics=findings)))
    sys.exit(status)


def blood(obj, stage):
    for item in obj.get("findings", []):
        span = item.get("span") or {}
        site = item.get("site")
        if not span and isinstance(site, dict):
            span = site
        finding = diagnostic(stage, item["rule"], item["message"], span.get("file"),
                             span.get("line"), span.get("col"), item.get("suggestion"), item["severity"])
        if not finding["line"]:
            if item.get("def_name"):
                finding["def"] = item["def_name"]
            if site:
                finding["site"] = site
        yield finding
    if obj.get("error"):
        yield diagnostic(stage, obj["error"], obj.get("message", obj["error"]))
    errors = list(obj.get("diagnostics", []))
    for test in obj.get("choices", []):
        observation = test.get("observation") or {}
        detail = observation.get("detail") or test.get("refusal")
        if detail and not obj.get("ok"):
            errors.append(test["name"] + ": " + detail)
    for raw in errors:
        head = raw.split("\n", 1)[0]
        match = re.match(r"\[\w+\] rejected (\w+): (.*)", head, re.S)
        unsupported = re.match(r"\[\w+\] unsupported closure: (.*)", head, re.S)
        if match:
            code, message = match.groups()
        elif unsupported:
            code, message = "unsupported:closure", unsupported[1]
        else:
            code, message = "failed", head
        loc = re.search(r"([^\s:()]+\.blood):(\d+):(\d+)", raw)
        if loc:
            path, line, col = loc.groups()
            # Cut only the primary location suffix; messages may say "at" elsewhere.
            message = message.split(" at " + path)[0]
            item = diagnostic(stage, code, message, path.strip(), int(line), int(col))
        else:
            item = diagnostic(stage, code, message)
        related = [dict(file=m[0], line=int(m[1]), column=int(m[2]), message=m[3].strip())
                   for m in re.findall(r"(?m)^ *at ([^\s:()]+\.blood):(\d+):(\d+) \(expr \d+\): (.*)$", raw)]
        hint = re.search(r"(?m)^ *hint: (.*)$", raw)
        if related:
            item["related"] = related
        if hint:
            item["hint"] = hint[1].strip()
        yield item


def sarif(obj):
    for run in obj["runs"]:
        for result in run.get("results", []):
            locations = result.get("locations") or [{}]
            where = locations[0].get("physicalLocation", {})
            region = where.get("region", {})
            path = where.get("artifactLocation", {}).get("uri", "")
            yield diagnostic("clang", result.get("ruleId", "clang"), result["message"]["text"],
                             unquote(re.sub("^file://", "", path)) or None,
                             region.get("startLine"), region.get("startColumn"),
                             severity=result.get("level", "error"))


def parse(log, stage):
    decoder = json.JSONDecoder()
    end = 0
    for start in re.finditer(r"(?m)^\{", log):
        if start.start() < end:
            continue
        try:
            obj, end = decoder.raw_decode(log, start.start())
        except ValueError:
            continue
        if "runs" in obj:
            yield from sarif(obj)
        elif stage.startswith("blood"):
            yield from blood(obj, stage)
    for path, line, col, level, message in re.findall(
            r"(?m)^(.+?):(\d+):(\d+): (error|warning|note): (.+)$", log):
        yield diagnostic("metal" if path.endswith(".metal") else stage, "compiler",
                         message, path, int(line), int(col), severity=level)


def main():
    cli, command, *args = sys.argv[1:]
    if command == "check" and "--sweep" in args:
        import bk_diag
        sys.exit(bk_diag.sweep(cli, args))
    proc = subprocess.run([cli, command] + [a for a in args if a != "--json"],
                          env=dict(os.environ, BK_CAPTURE="1"), stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace")
    log = re.sub(r"\x1b\[[0-9;]*m", "", proc.stdout)
    stages, findings = [], []
    chunks = re.split(r"(?m)^BK_STAGE (.+)\n", log)
    if len(chunks) == 1:
        chunks = ["", command, log]
    for name, output in zip(chunks[1::2], chunks[2::2]):
        status = re.search(r"(?m)^(PASS|FAIL|SKIP)  " + re.escape(name) + r"(?: \((.*)\))?$", output)
        ok = status[1] != "FAIL" if status else proc.returncode == 0
        stages.append(dict(name=name, ok=ok))
        if status and status[1] == "SKIP":
            # `ok` as well: a bk upgrade from before this takes nothing else for a check that passed
            stages[-1]["skipped"] = status[2]
        stage = {"blood check": "blood.check", "blood test": "blood.test",
                 "native code,": "clang", "compiled shaders": "metal"}.get(
                     " ".join(name.split()[:2]), name)
        items = list(parse(output, stage))
        if not ok and not any(i["severity"] == "error" for i in items):
            items.append(diagnostic(stage, "failed", output.strip()[:1000] or name))
        findings.extend(items)
    if proc.returncode and not findings:
        findings.append(diagnostic(command, "failed", log[-1000:]))
    try:
        import bk_diag
        bk_diag.enrich_all(findings)
    except Exception:
        pass
    try:
        import trace_dx
        trace_dx.command(command, findings, proc.returncode == 0)
    except ImportError:
        pass
    report(command, stages, findings, proc.returncode)


if __name__ == "__main__":
    main()
