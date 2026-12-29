#!/usr/bin/python3
"""`bk mcp`: five task-level tools over stdio for hosts that drive BloodKit without a shell.

Newline-delimited JSON-RPC, standard library only. stdout carries the protocol and nothing else. Answers are short by
default: bk_act acknowledges, bk_observe outlines, bk_screenshot gives a path.
"""
import argparse
import base64
import contextlib
import difflib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))
import bk_dev_ctl  # noqa: E402

LEGACY = ("2025-06-18", "2025-11-25")
MODERN = "2026-07-28"
VERSION_KEY = "io.modelcontextprotocol/protocolVersion"


def schema(properties, *required):
    out = {"type": "object"}
    if required:
        out["required"] = list(required)
    out["properties"] = properties
    return out


def typed(kind, *enum):
    return {"type": kind, "enum": list(enum)} if enum else {"type": kind}


STRING, BOOL, INT = typed("string"), typed("boolean"), typed("integer")
TOOLS = [
    {"name": "bk_observe", "description": "Outline of the running dev app (role, id, ref, label, value) and any build error.",
     "inputSchema": schema({"target": STRING, "delta": BOOL})},
    {"name": "bk_act", "description": "Tap, type, scroll, click or drag in the running dev app by ref, id or label; waits for the resulting frame.",
     "inputSchema": schema({"verb": typed("string", *bk_dev_ctl.VERBS), "target": STRING, "text": STRING,
                            "submit": BOOL, "row": INT, "by": typed("number"), "to": STRING, "right": BOOL, "double": BOOL,
                            "show": BOOL, "delta": BOOL},
                           "verb", "target")},
    {"name": "bk_verify", "description": "Run bk verify for changed paths; returns the compact JSON verdict.",
     "inputSchema": schema({"mode": typed("string", "fast", "full"), "budget_ms": INT, "strict": BOOL})},
    {"name": "bk_screenshot", "description": "PNG of the app or last bk look contact sheet. Returns a file link unless inline is true.",
     "inputSchema": schema({"source": typed("string", "live", "look"), "inline": BOOL, "max_dim": INT})},
    {"name": "bk_lookup", "description": "One BloodKit API signature or recipe by name.",
     "inputSchema": schema({"kind": typed("string", "api", "recipe"), "q": STRING}, "kind", "q")},
]
RESOURCES = [("bloodkit://skill", "skill", "text/markdown"), ("bloodkit://api/index", "api index", "text/plain"),
             ("bloodkit://dev/outline", "dev app outline", "text/plain"),
             ("bloodkit://dev/tree", "dev app tree", "application/json"),
             ("bloodkit://dev/error", "dev build error", "text/plain"),
             ("bloodkit://verify/last", "last verify report", "application/json")]
TEMPLATES = [("bloodkit://api/{member}", "api signature", "text/plain"),
             ("bloodkit://recipes/{id}", "recipe source", "text/plain")]


class Problem(Exception):
    """A failure to report in the tool result."""


class Server:
    def __init__(self, root, platform, app):
        self.root, self.platform, self.app = Path(root), platform, app
        self.seen = None  # the last outline, for delta

    # --- The running app ---

    def state(self):
        return bk_dev_ctl.find_state(str(self.root), self.platform, self.app)

    def ask(self, op, **more):
        control = bk_dev_ctl.Control(self.state())
        try:
            return control.ask(op, **more)
        finally:
            control.close()

    def build_error(self):
        if os.environ.get("BK_DEV_DIR"):
            paths = [self.root / os.environ["BK_DEV_DIR"] / "error.txt"]
        else:
            paths = sorted((self.root / "build/.dev").glob(f"{self.platform}*/state/error.txt"))
        for path in paths:
            try:
                return path.read_text(errors="replace").strip()
            except OSError:
                pass
        return ""

    def difference(self, outline, delta):
        old, self.seen = self.seen, outline
        if not delta or old is None:
            return outline
        lines = [line[0] + " " + line[1:].strip() for line in difflib.unified_diff(old.split("\n"), outline.split("\n"),
                 lineterm="", n=0) if line[:1] in "+-" and line[:3] not in ("+++", "---")]
        return "\n".join(lines) or "unchanged"

    def observe(self, target="", delta=False):
        error = self.build_error()
        try:
            if target:
                nodes = bk_dev_ctl.nodes_with(json.loads(self.ask("inspect")[1]), target)
                if not nodes:
                    raise Problem(f'nothing on screen has the id or ref "{target}"')
                text = "\n".join(json.dumps(n, ensure_ascii=False, separators=(",", ":")) for n in nodes)
            else:
                text = self.difference(self.ask("a11y")[1].rstrip(), delta)
        except (bk_dev_ctl.Failed, bk_dev_ctl.Usage, ValueError) as failure:
            if error:
                return "BUILD ERROR\n" + error
            raise Problem(str(failure))
        return text + ("\nBUILD ERROR\n" + error if error else "")

    def act(self, verb, target, text="", submit=False, row=None, by=None, to="", right=False, double=False, show=False, delta=False):
        if verb not in bk_dev_ctl.VERBS:
            raise Problem("verb is " + ", ".join(bk_dev_ctl.VERBS[:-1]) + " or " + bk_dev_ctl.VERBS[-1])
        more = {"verb": verb, "target": target, "show": bool(show or delta)}
        if verb == "type":
            more.update(text=text, submit=bool(submit))
        if verb == "scroll":
            if (row is None) == (by is None) or row is not None and row < 0:
                raise Problem("scroll takes a row from 0, or by (points), one of the two")
            more.update(row=-1 if row is None else row, by=by or 0.0)
        if verb == "click":
            more.update(right=bool(right), double=bool(double))
        if verb == "drag":
            if not to:
                raise Problem("drag takes a target and where it goes, to")
            more.update(to=to, timeout=bk_dev_ctl.DRAG_TIMEOUT)
        try:
            head, body = self.ask("act", **more)
        except (bk_dev_ctl.Failed, bk_dev_ctl.Usage) as failure:
            raise Problem(str(failure))
        answer = f"ok frames={head.get('frames', 0)} active={int(bool(head.get('active')))}"
        if show or delta:
            answer += "\n" + self.difference(body.rstrip(), delta)
        return answer

    # --- The workspace ---

    def bk(self):
        path = self.root / "bin/bk"
        return str(path if path.is_file() else SCRIPTS.parent / "bin/bk")

    def verify(self, mode="", budget_ms=None, strict=False):
        command = ["/bin/bash", self.bk(), "verify", "--json"]
        if mode:
            command.append("--" + mode)
        if budget_ms is not None:
            command += ["--budget-ms", str(int(budget_ms))]
        if strict:
            command.append("--strict")
        if self.app:
            command += ["--app", self.app]
        done = subprocess.run(command, cwd=self.root, capture_output=True, text=True, errors="replace",
                              stdin=subprocess.DEVNULL, timeout=600)
        # 1 to 3, 75 and 124 are verdicts too: fail, busy, out of time.
        if not done.stdout.strip():
            raise Problem(done.stderr.strip()[-800:] or f"bk verify exited {done.returncode}")
        return done.stdout.strip()

    def look_sheet(self):
        names = ["contact-sheet-mac.png", "contact-sheet.png"]
        if self.platform == "ios":
            names.reverse()
        for name in names:
            path = self.root / "build/look" / name
            if path.is_file():
                return path
        raise Problem("there is no contact sheet yet. Run ./bin/bk look ios or ./bin/bk look mac first")

    def screenshot(self, source="look", inline=False, max_dim=1280):
        if source == "live":
            raise Problem("the dev app has no screenshot operation; run ./bin/bk look and use source \"look\"")
        from store_audit import png_info
        path = self.look_sheet()
        info = png_info(path) or (0, 0, False)
        note = {"type": "text", "text": f"{path} ({info[0]}x{info[1]}, {path.stat().st_size // 1024} KB)"}
        if not inline:
            return [note]
        with tempfile.TemporaryDirectory() as folder:
            small = Path(folder, "shot.png")
            size = min(max(int(max_dim), 64), 2000)
            source_path = path
            if max(info[:2]) > size:
                subprocess.run(["/usr/bin/sips", "-Z", str(size), str(path), "--out", str(small)],
                               capture_output=True, check=True, timeout=30)
                source_path = small
            data = base64.b64encode(source_path.read_bytes()).decode()
        return [note, {"type": "image", "data": data, "mimeType": "image/png"}]

    def lookup(self, kind, q):
        if kind not in ("api", "recipe") or not q.strip():
            raise Problem('give kind "api" or "recipe" and a name in q')
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                if kind == "api":
                    import bk_api
                    kit = next((k for k in ("bloodkit", "vendor/bloodkit/bloodkit", "vendor/bloodkit")
                                if (self.root / k / "package.blood").is_file()), None)
                    path = os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + os.environ.get("PATH", "")
                    code = bk_api.main(["show"] + q.split(), str(self.root), kit and str(self.root / kit),
                                       dict(os.environ, PATH=path))
                else:
                    import bk_recipe
                    ids = [r["id"] for r in bk_recipe.load_recipes()[2]]
                    args = ["show", q] if q in ids else ["list", *q.split()]
                    code = bk_recipe.main(args, str(self.root))
            except SystemExit as failure:
                code = failure.code
            except (OSError, subprocess.SubprocessError, ValueError) as failure:
                code = 1
                print(failure, file=sys.stderr)
        if code:
            raise Problem((err.getvalue() or str(code)).strip()[-1200:])
        return out.getvalue().rstrip()

    # --- Protocol ---

    def call(self, name, arguments):
        tool = next((t for t in TOOLS if t["name"] == name), None)
        if tool is None:
            raise KeyError(name)
        rules = tool["inputSchema"]
        types = {"string": str, "boolean": bool, "integer": int, "number": (int, float)}
        for key in rules.get("required", []):
            if key not in arguments:
                raise ValueError(f"{name} needs {key}")
        for key, value in arguments.items():
            rule = rules["properties"].get(key)
            if rule is None:
                raise ValueError(f"{name} has no argument {key}")
            if not isinstance(value, types[rule["type"]]) or isinstance(value, bool) and rule["type"] != "boolean" \
                    or "enum" in rule and value not in rule["enum"]:
                raise ValueError(f"{name}: {key} must be " + " or ".join(rule.get("enum", [rule["type"]])))
        method = {"bk_observe": self.observe, "bk_act": self.act, "bk_verify": self.verify,
                  "bk_screenshot": self.screenshot, "bk_lookup": self.lookup}[name]
        try:
            result = method(**arguments)
        except (Problem, OSError, subprocess.SubprocessError) as failure:
            return {"content": [{"type": "text", "text": str(failure)}], "isError": True}
        return {"content": result if isinstance(result, list) else [{"type": "text", "text": result}]}

    def read(self, uri):
        if not uri.startswith("bloodkit://"):
            raise ValueError("unknown resource " + uri)
        path = uri[len("bloodkit://"):]
        mime = next((m for u, _, m in RESOURCES if u == uri), "text/plain")

        def first(*names):
            for name in names:
                if (self.root / name).is_file():
                    return (self.root / name).read_text(errors="replace")
            raise ValueError(f"{names[0]} is not in this workspace")

        try:
            if path == "skill":
                text = first("skills/bloodkit/SKILL.md", "vendor/bloodkit/skills/bloodkit/SKILL.md", "AGENTS.md")
            elif path == "api/index":
                text = first("docs/llms.txt", "vendor/bloodkit/docs/llms.txt")
            elif path == "verify/last":
                text = first("build/.verify/last.json")
            elif path == "dev/outline":
                text = self.ask("a11y")[1]
            elif path == "dev/tree":
                text = self.ask("inspect")[1]
            elif path == "dev/error":
                text = self.build_error()
            elif path.startswith("api/"):
                text = self.lookup("api", path[4:])
            elif path.startswith("recipes/"):
                text = self.lookup("recipe", path[8:])
            else:
                raise ValueError("unknown resource " + uri)
        except (Problem, bk_dev_ctl.Failed, OSError) as failure:
            raise ValueError(str(failure))
        return {"contents": [{"uri": uri, "mimeType": mime, "text": text}]}

    def handle(self, method, params):
        capabilities = {"tools": {"listChanged": False}, "resources": {"listChanged": False}}
        info = {"name": "bk", "version": "1"}
        if method == "initialize":
            wanted = params.get("protocolVersion")
            return {"protocolVersion": wanted if wanted in LEGACY else LEGACY[-1], "capabilities": capabilities,
                    "serverInfo": info}
        if method == "server/discover":
            return {"supportedVersions": [MODERN, *reversed(LEGACY)], "capabilities": capabilities}
        if method == "ping":
            return {}
        if method == "tools/list":
            return {"tools": TOOLS}
        if method == "tools/call":
            arguments = params.get("arguments") or {}
            if not isinstance(arguments, dict):
                raise ValueError("arguments must be an object")
            return self.call(params.get("name"), arguments)
        if method == "resources/list":
            return {"resources": [{"uri": u, "name": n, "mimeType": m} for u, n, m in RESOURCES]}
        if method == "resources/templates/list":
            return {"resourceTemplates": [{"uriTemplate": u, "name": n, "mimeType": m} for u, n, m in TEMPLATES]}
        if method == "resources/read":
            return self.read(str(params.get("uri", "")))
        raise LookupError(method)

    def reply(self, message):
        """The response to one parsed message, or None for a notification."""
        if not isinstance(message, dict) or not isinstance(message.get("method"), str):
            return {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "not a request"}}
        if "id" not in message:
            return None
        out = {"jsonrpc": "2.0", "id": message["id"]}
        params = message.get("params") or {}
        try:
            if not isinstance(params, dict):
                raise ValueError("params must be an object")
            version = (params.get("_meta") or {}).get(VERSION_KEY)
            if version and version not in (MODERN, *LEGACY):
                out["error"] = {"code": -32022, "message": "Unsupported protocol version",
                                "data": {"supported": [MODERN, *LEGACY], "requested": version}}
                return out
            result = self.handle(message["method"], params)
            # The stateless revision wants every result typed, and lists and reads cacheable.
            if version == MODERN or message["method"] == "server/discover":
                result["resultType"] = "complete"
                if message["method"] not in ("tools/call", "ping"):
                    live = message["method"] == "resources/read"
                    result.update(ttlMs=0 if live else 300000, cacheScope="private")
                result["_meta"] = {"io.modelcontextprotocol/serverInfo": {"name": "bk", "version": "1"}}
            out["result"] = result
        except KeyError as error:
            out["error"] = {"code": -32602, "message": f"unknown tool {error}"}
        except LookupError as error:
            out["error"] = {"code": -32601, "message": f"unknown method {error}"}
        except ValueError as error:
            out["error"] = {"code": -32602, "message": str(error)}
        except Exception as error:  # noqa: BLE001 - the server outlives one bad request
            out["error"] = {"code": -32603, "message": f"{type(error).__name__}: {error}"}
        return out


def main(argv=None):
    parser = argparse.ArgumentParser(prog="bk mcp", description=__doc__.split("\n")[0])
    parser.add_argument("--platform", choices=["mac", "ios"], default="")
    parser.add_argument("--app", default="", help="the name of the app's package, if several run")
    parser.add_argument("--root", default=os.getcwd(), help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    server = Server(os.path.abspath(args.root), args.platform, args.app)
    wire = sys.stdout
    # Anything else that prints must not break the protocol.
    sys.stdout = sys.stderr
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            response = server.reply(json.loads(line))
        except ValueError:
            response = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}}
        if response is not None:
            wire.write(json.dumps(response, ensure_ascii=False, separators=(",", ":")) + "\n")
            wire.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
