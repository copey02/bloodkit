"""Three-way vendor updates with a recoverable, per-file atomic transaction.

Where the app and BloodKit changed the same lines, the update stops with conflict markers in those files. STATE says so,
and build/.upgrade/txn keeps every file as it was. `--continue` checks the app and finishes, `--abort` takes it all back.
"""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import bk_app
import bk_vendor as vendor

STATE = ".bk-upgrade-state.json"
BACKUP = "build/.upgrade/txn"
TOOLS = ("bk_upgrade.py", "bk_app.py", "bk_vendor.py")
MARKER = re.compile(rb"^(?:<{7}|\|{7}|>{7})(?: |\r?$)|^={7}\r?$", re.M)


class CheckFailed(ValueError):
    """The app doesn't pass `bk check` with the new BloodKit."""


def checked(root, rel):
    path = root / rel
    if (not (rel in vendor.FIXED or rel.startswith((vendor.KIT, "recipes/")) or rel == vendor.MANIFEST)
            or path.resolve() != path or root not in path.parents or ".." in Path(rel).parts
            or path.is_symlink() or path.is_dir()):
        raise ValueError(f"unsafe vendor path: {rel}")
    return path


def baseline(root, source, files):
    path = checked(root, vendor.MANIFEST)
    hashes, pins, rev = {}, set(), ""
    if not path.exists():
        version = checked(root, vendor.KIT + "VERSION").read_text().strip()
        ref = re.sub(r"^.*-g([0-9a-f]+)$", r"\1", version.removesuffix("-dirty"))
        rev = vendor.git(source, "rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()
        for rel in files:
            # The old generator omitted some scripts even when git had them.
            if not checked(root, rel).is_file():
                continue
            try:
                data = vendor.git(source, "show", rev + ":" + vendor.origin(rel))
            except subprocess.CalledProcessError:
                continue
            hashes[rel] = vendor.digest(data)
        hashes[vendor.KIT + "VERSION"] = vendor.digest((version + "\n").encode())
        return hashes, pins, rev
    lines = path.read_text().splitlines()
    if not lines or lines[0] != "# bk-vendor-manifest 1":
        raise ValueError("invalid vendor manifest")
    for line in lines[1:]:
        if line.startswith("# revision: "):
            rev = line[12:]
            if rev and not re.fullmatch("[a-f0-9]{40}", rev):
                raise ValueError("invalid baseline commit")
        elif line.startswith("# keep-local: "):
            pins.add(line[14:])
        elif not line.startswith("#"):
            key, sep, rel = line.partition("  ")
            if not sep or not re.fullmatch("[0-9a-f]{64}", key) or rel in hashes or rel == vendor.MANIFEST:
                raise ValueError(f"invalid vendor manifest entry: {line}")
            checked(root, rel)
            hashes[rel] = key
    return hashes, pins, rev


def merge(source, rev, objects, key, rel, local, new):
    """The merged file and whether it has conflict markers, or None if there is nothing to put them into."""
    if local is None or new is None or b"\0" in local + new:
        return None
    base = None
    if key:
        try:
            path = objects / key
            base = path.read_bytes() if path.exists() else vendor.git(source, "show", rev + ":" + vendor.origin(rel))
        except (OSError, subprocess.CalledProcessError):
            pass
        if base is not None and rel == "AGENTS.md" and vendor.digest(base) != key:
            base = vendor.standalone(base)
        if base is not None and (vendor.digest(base) != key or b"\0" in base):
            base = None
    with tempfile.TemporaryDirectory() as tmp:
        paths = [Path(tmp) / name for name in ("local", "base", "new")]
        for path, data in zip(paths, (local, base or b"", new)):
            path.write_bytes(data)
        if base is not None:
            result = subprocess.run(["diff3", "-m", *paths], capture_output=True)
            if result.returncode > 1:
                raise ValueError(result.stderr.decode(errors="replace"))
            if result.returncode == 0:
                return result.stdout, False
        # Someone's merge.conflictStyle would add a third part to each conflict
        result = subprocess.run(["git", "-c", "merge.conflictStyle=merge", "merge-file", "-p",
                                 "-L", "local", "-L", "base", "-L", "upstream", *paths], cwd=tmp, capture_output=True)
    if not 0 <= result.returncode < 128:
        raise ValueError(result.stderr.decode(errors="replace"))
    # Without a base a merge without conflicts proves nothing
    if result.returncode == 0 and base is None:
        return None
    return result.stdout, result.returncode > 0


def atomic(path, data, mode):
    if data is None:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            os.fchmod(f.fileno(), mode)
            f.flush()
            os.fsync(f.fileno())
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def put_back(root, txn):
    journal = txn / "journal.json"
    for index, (rel, mode) in reversed(list(enumerate(json.loads(journal.read_text())))):
        data = (txn / str(index)).read_bytes() if mode is not None else None
        atomic(checked(root, rel), data, mode)


def discard(txn):
    """Without its journal the rest is no transaction, however far this gets."""
    (txn / "journal.json").unlink(missing_ok=True)
    shutil.rmtree(txn, ignore_errors=True)


def restore(root, txn):
    if (txn / "journal.json").exists():
        put_back(root, txn)
    discard(txn)


def backup(root, txn, rels):
    txn.mkdir()
    # For --continue and --abort, from before the merge: these can be in conflict as well
    (txn / "tools").mkdir()
    for name in TOOLS:
        shutil.copyfile(Path(__file__).resolve().parent / name, txn / "tools" / name)
    journal = []
    for index, rel in enumerate(rels):
        path = checked(root, rel)
        journal.append((rel, path.stat().st_mode & 0o777 if path.exists() else None))
        if path.exists():
            atomic(txn / str(index), path.read_bytes(), 0o600)
    atomic(txn / "journal.json", json.dumps(journal).encode(), 0o600)


def check_app(root):
    result = subprocess.run([root / "bin/bk", "check", "--json"], cwd=root, timeout=600,
                            text=True, capture_output=True)
    try:
        check = json.loads(result.stdout)
    except ValueError:
        raise CheckFailed("bk check failed: " + (result.stderr or result.stdout).strip()[-800:]) from None
    stages = check.get("stages") if isinstance(check, dict) else None
    passed = isinstance(stages, list) and stages and all(
        isinstance(s, dict) and s.get("ok") is True for s in stages)
    if result.returncode or not passed or check.get("ok") is not True or check.get("exit_code") != 0:
        details = check.get("diagnostics", []) if isinstance(check, dict) else "invalid check result"
        raise CheckFailed("bk check failed: " + str(details)[:800])
    return [s["name"] for s in stages if s.get("skipped")]


def read_state(root):
    path = root / STATE
    if path.is_symlink():
        raise ValueError(f"{STATE} must not be a link")
    if not path.exists():
        return None
    try:
        state = json.loads(path.read_text())
        valid = (state["schema_version"] == 1 and state["backup"] == BACKUP and state["conflicts"]
                 and all(isinstance(rel, str) for rel in state["conflicts"])
                 and state["manifest"].startswith("# bk-vendor-manifest 1\n"))
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        valid = False
    if not valid:
        raise ValueError(f"{STATE} is damaged. The files from before the upgrade are in {BACKUP}")
    for rel in state["conflicts"]:
        checked(root, rel)
    return state


def finish(root, txn, state, report):
    """--continue: the markers are gone, the app passes, and only then does the manifest name the new BloodKit."""
    def unresolved(rel):
        path = checked(root, rel)
        return path.exists() and MARKER.search(path.read_bytes())

    report["conflicts"] = [rel for rel in state["conflicts"] if unresolved(rel)]
    if report["conflicts"]:
        report["next"] = instructions(state["conflicts"])
        return 1
    report["skipped"] = check_app(root)
    # The resolved files differ from what the manifest says of them, as merged ones do, so later upgrades merge them too
    atomic(checked(root, vendor.MANIFEST), state["manifest"].encode(), 0o644)
    (root / STATE).unlink()
    discard(txn)
    report["resolved"] = state["conflicts"]
    report["revision"] = state["revision"]
    return 0


def abort(root, txn, report):
    if not (txn / "journal.json").is_file():
        raise ValueError(f"{BACKUP} is gone, so the files from before the upgrade are too. Take them from git, "
                         f"then delete {STATE}")
    put_back(root, txn)
    (root / STATE).unlink()
    discard(txn)
    report["restored"] = True
    return 0


def instructions(conflicts):
    # With markers in it, bin/bk may not even start
    run = "./bin/bk upgrade" if "bin/bk" not in conflicts else f"/usr/bin/python3 -B {BACKUP}/tools/bk_upgrade.py"
    return (f"Resolve the <<<<<<< local ... >>>>>>> upstream markers in the files above, then run {run} --continue "
            f"(or {run} --abort to restore the files from before the upgrade)")


def pause(root, conflicts, manifest, revision):
    """Written last: an upgrade without this file was interrupted, and the next one takes it back."""
    state = dict(schema_version=1, backup=BACKUP, revision=revision, conflicts=conflicts, manifest=manifest.decode())
    atomic(root / STATE, (json.dumps(state, indent=2) + "\n").encode(), 0o644)


def chosen(rel, paths):
    return "*" in paths or rel in paths


def upgrade(root, source, work, args, report):
    txn = work / "txn"
    if txn.is_symlink():
        raise ValueError("upgrade transaction must not be a symlink")
    state = read_state(root)
    if args.proceed or args.abort:
        if not state:
            raise ValueError("no upgrade is waiting")
        return finish(root, txn, state, report) if args.proceed else abort(root, txn, report)
    if state:
        report["waiting"] = state["conflicts"]
        raise ValueError("an upgrade is waiting for its conflicts. Run bk upgrade --continue or --abort first")
    if txn.exists():
        if args.dry_run:
            raise ValueError("interrupted upgrade needs recovery. Run bk upgrade without --dry-run")
        restore(root, txn)
        report["recovered"] = True
    files, revision = vendor.snapshot(source)
    hashes, pins, old = baseline(root, source, files)
    changes, stuck = {}, []
    for rel in sorted(files.keys() | hashes.keys()):
        path = checked(root, rel)
        local = path.read_bytes() if path.exists() else None
        new, mode = files.get(rel, (None, None))
        key = hashes.get(rel)
        if local == new or rel in pins:
            continue
        if (vendor.digest(local) if local is not None else None) != key:
            if chosen(rel, args.keep_local):
                pins.add(rel)
                continue
            if new is not None and vendor.digest(new) == key:
                continue
            merged = merge(source, old, work / "objects", key, rel, local, new)
            if merged and not merged[1]:
                new = merged[0]
                report["merged"].append(rel)
            elif chosen(rel, args.take_upstream):
                report["taken"].append(rel)
            else:
                report["conflicts"].append(rel)
                if not merged:
                    stuck.append(rel)
                    continue
                new = merged[0]
        changes[rel] = new, mode
    report["changed"] = list(changes)
    if stuck:
        report["next"] = ("Nothing was changed. These files were deleted on one side, or are not text, so they can't hold "
                          "conflict markers. Run the upgrade again with --keep-local PATH or --take-upstream PATH for "
                          "each: " + ", ".join(stuck))
        return 1
    if args.dry_run:
        return 1 if report["conflicts"] else 0
    manifest = vendor.manifest(files, revision, pins)
    vendor.remember(Path(bk_app.private_folder(work, "objects")), files)
    try:
        backup(root, txn, [*changes, vendor.MANIFEST])
        for rel, (data, mode) in changes.items():
            atomic(checked(root, rel), data, mode)
        if report["conflicts"]:
            pause(root, report["conflicts"], manifest, revision)
            report["paused"] = True
            report["next"] = instructions(report["conflicts"])
            return 1
        atomic(checked(root, vendor.MANIFEST), manifest, 0o644)
        report["skipped"] = check_app(root)
    except BaseException:
        (root / STATE).unlink(missing_ok=True)
        restore(root, txn)
        report["rolled_back"] = True
        raise
    discard(txn)
    return 0


def main():
    parser = argparse.ArgumentParser(prog="bk upgrade")
    parser.add_argument("--from", dest="source", type=Path, default=vendor.ROOT)
    parser.add_argument("--app", type=Path, default=Path(os.environ.get("BK_COMMAND_ROOT", ".")))
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--keep-local", nargs="?", const="*", action="append", default=[])
    parser.add_argument("--take-upstream", nargs="?", const="*", action="append", default=[])
    parser.add_argument("--continue", dest="proceed", action="store_true")
    parser.add_argument("--abort", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if args.proceed + args.abort + args.dry_run > 1:
        parser.error("use one of --continue, --abort and --dry-run")
    if (args.proceed or args.abort) and (args.keep_local or args.take_upstream):
        parser.error("--keep-local and --take-upstream are for the start of an upgrade. Use --abort first")
    if set(args.keep_local) & set(args.take_upstream):
        parser.error("--keep-local and --take-upstream name the same file")
    root = args.app.resolve()
    report = dict(command="upgrade", schema_version=1, dry_run=args.dry_run, conflicts=[], merged=[], taken=[], rolled_back=False)
    try:
        if (not (root / "bk.json").is_file() or (root / "scripts/new-app.sh").exists()
                or not checked(root, vendor.KIT + "package.blood").is_file()
                or (root / "workspace.blood").is_symlink() or bk_app.locked_kit(root)):
            raise ValueError("expected a standalone, locally vendored app")
        if not args.abort:
            bk_app.platforms(str(root))  # not after a merge, when `bk check` reads them
        work = Path(bk_app.private_folder(root, "build", ".upgrade"))
        with (work / "lock").open("a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            status = upgrade(root, args.source.resolve(), work, args, report)
    except BlockingIOError:
        status = 75
        report["busy"] = True
    except (OSError, ValueError, subprocess.SubprocessError, bk_app.Stop) as exc:
        report["error"] = str(exc)
        status = 3 if report["rolled_back"] or isinstance(exc, CheckFailed) else 2
        if args.proceed and isinstance(exc, CheckFailed):
            report["next"] = ("The upgrade is still waiting. Fix what the check found and run ./bin/bk upgrade --continue "
                              "again, or --abort")
    report.update(ok=status == 0, exit_code=status)
    print(json.dumps(report, indent=None if args.json else 2))
    if status and not args.json:
        sys.stdout.flush()
        for rel in report["conflicts"]:
            print("conflict: " + rel, file=sys.stderr)
        for key in ("error", "next"):
            if report.get(key):
                print("bk upgrade: " + report[key], file=sys.stderr)
    return status


if __name__ == "__main__":
    sys.exit(main())
