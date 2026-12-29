#!/usr/bin/python3
"""`bk trace-dx` and `bk dx-report`: an opt-in, local-only record of where agents get stuck.

Off by default: nothing is written until `bk trace-dx on` (or BK_TRACE_DX=1). DO_NOT_TRACK=1 and BK_TRACE_DX=0 win
over everything. There is no network code here. No source, prompts, absolute paths or secrets are recorded; the text
of a search is kept only after `on --capture-queries`. Recording never changes what the wrapped command does.
"""
import os
import sys

# Every `bk` lookup imports this, so the heavy modules are imported where they are used.
DEFAULT = "~/Library/Application Support/BloodKit/trace-dx"
PUBLIC = {"App", "Page", "Destination", "Collection", "Row", "Form", "Section", "Sheet", "Effects", "Menu", "NavPath",
          "SelectionSet", "Worker", "ButtonRow", "Accessory", "Cover", "GridItem", "CanvasScope"}


ENVIRON = None  # bkd sets the environment of the client that asked


def env():
    return os.environ if ENVIRON is None else ENVIRON


def base():
    return env().get("BK_TRACE_DX_DIR") or os.path.expanduser(DEFAULT)


def blocked():
    return env().get("DO_NOT_TRACK", "0") not in ("", "0") or env().get("BK_TRACE_DX") == "0" \
        or env().get("BK_TRACE_DX_CHILD") == "1"


def config():
    import json
    try:
        with open(os.path.join(base(), "config.json")) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def enabled():
    if blocked():
        return False
    if env().get("BK_TRACE_DX") == "1":
        return True
    # No folder is the normal case, and costs one stat.
    return os.path.isfile(os.path.join(base(), "config.json")) and config().get("enabled") is True


def private_write(name, text):
    path = os.path.join(base(), name)
    fd = os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(path + ".new", path)


def prepare():
    os.makedirs(base(), mode=0o700, exist_ok=True)
    os.chmod(base(), 0o700)
    settings = config()
    if "salt" not in settings:
        import json
        settings = dict(v=1, enabled=False, capture_queries=False, retention_days=90, salt=os.urandom(16).hex(),
                        idle_minutes=45, **settings)
        private_write("config.json", json.dumps(settings))
    return settings


def digest(settings, text):
    import hashlib
    return hashlib.sha256((settings["salt"] + text).encode()).hexdigest()[:12]


def append(events, root=None):
    """Write events in one locked step. A busy ledger drops them rather than slow the command down."""
    import fcntl
    import hashlib
    import json
    import time
    settings = prepare()
    fd = os.open(os.path.join(base(), "lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        for attempt in range(20):
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if attempt == 19:
                    return
                time.sleep(0.002)
        try:
            with open(os.path.join(base(), "state.json")) as f:
                state = json.load(f)
        except (OSError, ValueError):
            state = {}
        now = time.time()
        app = digest(settings, os.path.realpath(root or os.getcwd()))
        session = env().get("BK_TRACE_SESSION")
        if session:
            session = digest(settings, session)
        else:
            session = state.get("sid")
            if not session or now - state.get("last_ts", 0) > settings["idle_minutes"] * 60:
                session = os.urandom(4).hex()
        if session != state.get("sid"):
            events = [dict(event="session")] + events
        previous = state.get("prev", "")
        lines = []
        for event in events:
            line = json.dumps(dict(v=1, ts=int(now * 1000), session=session, app=app, **event, prev=previous),
                              separators=(",", ":"), ensure_ascii=False)
            previous = hashlib.sha256(line.encode()).hexdigest()
            lines.append(line + "\n")
        month = os.path.join(base(), time.strftime("events-%Y-%m.jsonl", time.gmtime(now)))
        fresh = not os.path.exists(month)
        out = os.open(month, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        try:
            os.write(out, "".join(lines).encode())
        finally:
            os.close(out)
        private_write("state.json", json.dumps(dict(sid=session, last_ts=now, prev=previous)))
        if fresh:
            limit = now - settings.get("retention_days", 90) * 86400
            for name in os.listdir(base()):
                path = os.path.join(base(), name)
                if name.startswith("events-") and os.path.getmtime(path) < limit:
                    os.unlink(path)
    finally:
        os.close(fd)


def quiet(function):
    """Recording is best effort: it is skipped when off and never raises or prints."""
    def guarded(*args, **kwargs):
        try:
            if enabled():
                function(*args, **kwargs)
        except Exception:
            pass
    return guarded


def shape(message):
    """A compiler message without the names and literals in it."""
    import re
    return re.sub(r"\d+", "N", re.sub(r"`[^`]*`|\"[^\"]*\"|'[^']*'", "_", message.split("\n")[0]))[:80]


def classify(item):
    """The semantic key of a finding, and for a wrong method what a regression case needs."""
    import re
    code, message = item.get("code") or "failed", item.get("message") or ""
    if code.startswith("bk/") or item.get("stage") == "blood.lint":
        return "lint:" + code, {}
    if code.startswith("store/"):
        return "audit:" + code, {}
    if code.startswith("plan/"):
        return code.replace("plan/", "plan:"), {}
    if code == "dot_call":
        member = re.search(r"no method `\.?(\w+)`", message)
        owner = (item.get("receiver") or {}).get("owner")
        if not owner:
            named = re.search(r"on `(?:[\w.]+\.)?([A-Za-z]\w*)", message)
            owner = named[1] if named else "?"
        if member:
            best = next((s for s in item.get("suggestions") or [] if s.get("applicability") == "machine"), None)
            target = best["member"] if best else None
            extra = dict(owner=owner, requested=member[1])
            if target:
                extra["suggested"] = target
            return f"diag:dot_call:{owner}.{member[1]}->{target or '?'}", extra
    return f"diag:{code}:{shape(message)}", {}


def relative(path, root):
    if not path:
        return None
    if not os.path.isabs(path):
        return path
    inside = os.path.relpath(os.path.realpath(path), os.path.realpath(root or os.getcwd()))
    return os.path.basename(path) if inside.startswith("..") else inside


@quiet
def command(name, items, ok, root=None, millis=None, mode=None):
    """One run of a checking command, with its findings."""
    run = os.urandom(4).hex()
    found, keys = [], []
    for item in items[:50]:
        if item.get("severity") == "note":
            continue
        key, extra = classify(item)
        if key not in keys:
            keys.append(key)
        found.append(dict(event="finding", run=run, cmd=name, key=key, stage=item.get("stage"),
                          code=item.get("code"), severity=item.get("severity"),
                          edit=bool(item.get("edits") or item.get("fix")),
                          file=relative(item.get("file"), root), line=item.get("line"), **extra))
    summary = dict(event="run", run=run, cmd=name, ok=bool(ok), n=len(items), keys=keys)
    if millis is not None:
        summary["ms"] = round(millis)
    if mode:
        summary["mode"] = mode
    append([summary] + found, root)


@quiet
def lookup(tool, action, query, hit, found=None, root=None):
    """`bk api` and `bk recipe`: what was asked for and whether there was an answer."""
    settings = prepare()
    event = dict(event="lookup", tool=tool, action=action, ok=bool(hit), q_sha=digest(settings, query.lower()),
                 terms=len(query.split()))
    if found:
        event["found"] = found
    if settings.get("capture_queries") and "/" not in query and len(query.split()) <= 8 and len(query) <= 80:
        event["q"] = query
    append([event], root)


@quiet
def vendor(paths, root=None):
    buckets = {}
    for path in paths:
        parts = path.split("vendor/bloodkit/", 1)
        if len(parts) == 2:
            top = parts[1].split("/")[0]
            bucket = "vendor/bloodkit/" + (top if top in ("src", "mac", "ios", "scripts", "shaders") else "other")
            buckets[bucket] = buckets.get(bucket, 0) + 1
    if buckets:
        append([dict(event="vendor", bucket=b, files=n) for b, n in sorted(buckets.items())], root)


@quiet
def sweep(passes, found, hidden, root=None):
    append([dict(event="sweep", passes=passes, diagnostics=found, hidden=hidden)], root)


# --- Reading ---

def read_events(folder, since_ms=0):
    """(events, broken links of the hash chain)."""
    import hashlib
    import json
    events, broken, previous = [], 0, None
    names = sorted(n for n in os.listdir(folder) if n.startswith("events-") and n.endswith(".jsonl")) \
        if os.path.isdir(folder) else []
    for name in names:
        with open(os.path.join(folder, name), encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.rstrip("\n")
                try:
                    event = json.loads(line)
                    ts = event["ts"]
                except (ValueError, KeyError, TypeError):
                    broken += 1
                    continue
                if previous is not None and event.get("prev") != previous:
                    broken += 1
                previous = hashlib.sha256(line.encode()).hexdigest()
                if ts >= since_ms:
                    events.append(event)
    return events, broken


def rank(events, now_ms):
    """Friction keys by impact = S(1+0.5A)(1+1.5U)(1+log10(1+T)) * recency * class."""
    import math
    import statistics
    sessions = {}
    for event in events:
        sessions.setdefault(event.get("session"), []).append(event)
    keys = {}

    def touch(key, session, when, attempts, green_ms, count, sample):
        item = keys.setdefault(key, dict(sessions={}, last=0, count=0, sample=sample))
        item["sessions"][session] = (attempts, None if green_ms is None else (green_ms - when) / 60000)
        item["last"] = max(item["last"], when)
        item["count"] += count
        item["sample"].update(sample)

    for session, list_ in sessions.items():
        runs = [e for e in list_ if e["event"] == "run"]
        findings = [e for e in list_ if e["event"] == "finding"]
        for key in dict.fromkeys(f["key"] for f in findings):
            mine = [f for f in findings if f["key"] == key]
            cmd = mine[0]["cmd"]
            failed = [r for r in runs if r["cmd"] == cmd and key in r.get("keys", [])]
            first = failed[0]["ts"] if failed else mine[0]["ts"]
            green = next((r["ts"] for r in runs if r["cmd"] == cmd and r["ts"] >= first
                          and r not in failed and key not in r.get("keys", [])
                          and (not failed or runs.index(r) > runs.index(failed[-1]))), None)
            touch(key, session, first, max(len(failed), 1), green, len(mine),
                  {k: mine[-1][k] for k in ("code", "owner", "requested", "suggested") if k in mine[-1]})
        lookups = [e for e in list_ if e["event"] == "lookup"]
        for i, event in enumerate(lookups):
            if event["ok"]:
                continue
            key = f"{event['tool']}:miss:{event.get('q') or event['q_sha']}"
            later = next((e for e in lookups[i + 1:] if e["ok"] and e["tool"] == event["tool"]
                          and e["ts"] - event["ts"] <= 600000), None)
            sample = {"tool": event["tool"]}
            if event.get("q"):
                sample["q"] = event["q"]
            if later and later.get("found"):
                sample["expected"] = later["found"]
            touch(key, session, event["ts"], 1, later["ts"] if later else None, 1, sample)
        for event in list_:
            if event["event"] == "vendor":
                touch("vendor:" + event["bucket"], session, event["ts"], 1, None, event.get("files", 1), {})
    ranked = []
    for key, item in keys.items():
        S = len(item["sessions"])
        A = statistics.mean(a for a, _ in item["sessions"].values())
        U = sum(t is None for _, t in item["sessions"].values()) / S
        times = [min(t, 60) if t is not None else 30 for _, t in item["sessions"].values()]
        T = statistics.median(times)
        R = 0.5 ** (max(now_ms - item["last"], 0) / 86400000 / 14)
        C = 1.25 if ":miss:" in key else 1.5 if key.startswith("vendor:") else \
            0.5 if any(w in key for w in ("busy", "timeout", "infra")) else 1.0
        impact = S * (1 + 0.5 * min(A, 6)) * (1 + 1.5 * U) * (1 + math.log10(1 + T)) * R * C
        ranked.append(dict(key=key, impact=round(impact, 2), sessions=S, count=item["count"], attempts=round(A, 2),
                           unresolved=round(U, 2), minutes=round(T, 2), low_confidence=S < 3, sample=item["sample"]))
    ranked.sort(key=lambda r: (-r["impact"], r["key"]))
    return ranked, len(sessions)


def anonymize(key, settings):
    import re
    if key.startswith("diag:dot_call:"):
        return re.sub(r"(?<=dot_call:)([^.]+)", lambda m: m[1] if m[1] in PUBLIC else "T" + digest(settings, m[1]), key)
    if ":miss:" in key:
        tool, _, query = key.partition(":miss:")
        return f"{tool}:miss:{digest(settings, query)}"
    return key


def dot_call_source(owner, requested):
    """The smallest app that calls a method on this receiver, or None."""
    draw = 'pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {{\n    app.title("P")\n' \
           '    app.page("rows", "Rows") {{ p => {} }}\n}}\npub fn on(mut data: Data, mut win: Win, move msg: Msg, ' \
           'mut fx: bloodkit.Effects<Msg>) {{}}'
    call = f'{requested}("x")'
    body = {"Page": f"p.{call}",
            "Row": f'p.virtual_list("rows", 1u64) {{ r => r.{call} }}',
            "Section": f'p.form {{ f => f.section("S") {{ s => s.{call} }} }}',
            "Form": f"p.form {{ f => f.{call} }}"}.get(owner)
    if body:
        return draw.format(body)
    if owner == "Effects":
        return ("pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {\n"
                f"    match msg {{ .Pick(id) => {{ fx.{call} }} }}\n}}")
    return None


def regressions(ranked):
    """(diagnostic cases, recipe queries, names that need a hand-written test)."""
    import re
    cases, queries, manual = [], [], []
    for item in ranked:
        sample = item["sample"]
        if item["key"].startswith("diag:"):
            owner, requested, target = (sample.get(k) for k in ("owner", "requested", "suggested"))
            names = all(re.fullmatch(r"[A-Za-z_]\w{0,40}", n or "") for n in (requested, target))
            source = dot_call_source(owner, requested) if names else None
            if source:
                cases.append(dict(name=f"dx: {owner}.{requested} -> {owner}.{target} ({item['sessions']} sessions)",
                                  source=source, expect=dict(code="dot_call", owner=owner, member=target,
                                                             replacement=target)))
            else:
                manual.append(item["key"])
        elif item["key"].startswith("recipe:miss:") and sample.get("q") and sample.get("expected"):
            if re.fullmatch(r"[A-Za-z0-9 _.+-]{1,80}", sample["q"]) and len(sample["q"].split()) <= 8:
                queries.append(dict(query=sample["q"], expected=sample["expected"]))
    return cases, queries, manual


def write_regressions(folder, ranked, apply):
    import json
    cases, queries, manual = regressions(ranked)
    if apply:
        folder = os.path.dirname(os.path.realpath(__file__))
    os.makedirs(folder, exist_ok=True)
    added = 0
    for name, entries, identity in (("dx-cases.json", cases, lambda e: e["name"].split(" (")[0]),
                                    ("dx-queries.json", queries, lambda e: (e["query"], e["expected"]))):
        path = os.path.join(folder, name)
        kept = []
        if apply and os.path.isfile(path):
            with open(path) as f:
                kept = json.load(f)
        known = {identity(e) for e in kept}
        fresh = [e for e in entries if identity(e) not in known][:10]
        added += len(fresh)
        with open(path, "w") as f:
            json.dump(kept + fresh, f, indent=1)
            f.write("\n")
    with open(os.path.join(folder, "regressions.md"), "w") as f:
        f.write("# Regressions from bk dx-report\n\n" + "".join(f"- {c['name']}\n" for c in cases)
                + "".join(f"- recipe search \"{q['query']}\" -> {q['expected']}\n" for q in queries)
                + ("\n## Need a hand-written test\n\n" + "".join(f"- `{k}`\n" for k in manual) if manual else ""))
    return added, len(cases), len(queries)


def report_main(argv):
    import argparse
    import json
    import time
    parser = argparse.ArgumentParser(prog="bk dx-report")
    parser.add_argument("--since", default="14d", help="Nd, or all")
    parser.add_argument("--ledger")
    parser.add_argument("--top", type=int, default=5)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--anonymized", action="store_true")
    parser.add_argument("--write-regressions", metavar="DIR")
    parser.add_argument("--apply", action="store_true", help="merge into the scripts folder")
    args = parser.parse_args(argv)
    if args.since != "all" and not (args.since.endswith("d") and args.since[:-1].isdigit()):
        parser.error("--since takes a number of days such as 14d, or all")
    now = int(time.time() * 1000)
    since = 0 if args.since == "all" else now - int(args.since[:-1]) * 86400000
    events, broken = read_events(args.ledger or base(), since)
    ranked, sessions = rank(events, now)
    if args.write_regressions:
        added, cases, queries = write_regressions(args.write_regressions, ranked, args.apply)
        print(f"wrote {cases} diagnostic case(s) and {queries} recipe querie(s), {added} new", file=sys.stderr)
    top = ranked[:max(args.top, 0)]
    if args.anonymized:
        settings = config() or {"salt": os.urandom(16).hex()}
        top = [dict({k: v for k, v in r.items() if k != "sample"}, key=anonymize(r["key"], settings)) for r in top]
    if args.json:
        print(json.dumps(dict(schema=1, window=dict(since=args.since, sessions=sessions, events=len(events)),
                              chain_broken=broken, top=top), separators=(",", ":")))
        return 0
    print(f"dx-report: last {args.since}, {sessions} session(s), {len(events)} event(s)"
          + (f", {broken} broken chain link(s)" if broken else ""))
    for i, r in enumerate(top, 1):
        print(f"#{i} score {r['impact']:g}  {r['sessions']} session(s), {r['count']}x, {r['attempts']:g} attempt(s), "
              f"{r['unresolved']:.0%} unresolved{'  [low confidence]' if r['low_confidence'] else ''}\n   {r['key']}")
    if not top:
        print("nothing recorded. Turn it on with: bk trace-dx on")
    return 0


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv[:1] == ["report"]:
        return report_main(argv[1:])
    import argparse
    import json
    parser = argparse.ArgumentParser(prog="bk trace-dx", description=__doc__.split("\n")[0])
    parser.add_argument("action", choices=["on", "off", "status", "path", "clear", "export"])
    parser.add_argument("--capture-queries", action="store_true", help="with on: keep the text of searches")
    parser.add_argument("--anonymized", metavar="OUT", help="with export: the file to write, without paths or text")
    args = parser.parse_args(argv)
    if args.action == "path":
        print(base())
    elif args.action in ("on", "off"):
        if args.action == "off" and not os.path.isdir(base()):
            print("trace-dx: off")
            return 0
        if args.action == "on" and env().get("DO_NOT_TRACK", "0") not in ("", "0"):
            print("bk: trace-dx: DO_NOT_TRACK is set, so it stays off", file=sys.stderr)
            return 1
        settings = prepare()
        settings.update(enabled=args.action == "on", capture_queries=args.action == "on" and args.capture_queries)
        private_write("config.json", json.dumps(settings))
        print(f"trace-dx: {args.action}" + (f" (local only, in {base()}"
              + ("; search text is kept" if args.capture_queries else "") + ")" if args.action == "on" else ""))
    elif args.action == "status":
        events, broken = read_events(base())
        settings = config()
        print(f"trace-dx: {'on' if enabled() else 'off'}; search text {'kept' if settings.get('capture_queries') else 'not kept'};"
              f" {len(events)} event(s); chain {'ok' if not broken else str(broken) + ' broken link(s)'}")
    elif args.action == "clear":
        if os.path.isdir(base()):
            for name in os.listdir(base()):
                if name.startswith("events-") or name.startswith("state.json"):
                    os.unlink(os.path.join(base(), name))
        print("trace-dx: cleared")
    else:
        if not args.anonymized:
            parser.error("use bk trace-dx export --anonymized OUT")
        settings = config() or {"salt": os.urandom(16).hex()}
        events = read_events(base())[0]
        with open(args.anonymized, "w") as f:
            for event in events:
                clean = {k: v for k, v in event.items() if k not in ("q", "file", "line", "prev", "owner", "requested")}
                if "key" in clean:
                    clean["key"] = anonymize(clean["key"], settings)
                if "keys" in clean:
                    clean["keys"] = [anonymize(k, settings) for k in clean["keys"]]
                f.write(json.dumps(clean, separators=(",", ":")) + "\n")
        print(f"trace-dx: wrote {len(events)} event(s) to {args.anonymized}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
