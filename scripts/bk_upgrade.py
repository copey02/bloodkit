"""Three-way vendor updates with a recoverable, per-file atomic transaction."""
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
    try:
        path = objects / key
        base = path.read_bytes() if path.exists() else vendor.git(source, "show", rev + ":" + vendor.origin(rel))
    except (OSError, subprocess.CalledProcessError):
        return None
    if rel == "AGENTS.md" and vendor.digest(base) != key:
        base = vendor.standalone(base)
    if vendor.digest(base) != key or any(b"\0" in data for data in (base, local, new)):
        return None
    with tempfile.TemporaryDirectory() as tmp:
        paths = [Path(tmp) / name for name in ("local", "base", "new")]
        for path, data in zip(paths, (local, base, new)):
            path.write_bytes(data)
        result = subprocess.run(["diff3", "-m", *paths], capture_output=True)
        if result.returncode > 1:
            raise ValueError(result.stderr.decode(errors="replace"))
        return result.stdout if result.returncode == 0 else None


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


def restore(root, txn):
    journal = txn / "journal.json"
    if journal.exists():
        for index, (rel, mode) in reversed(list(enumerate(json.loads(journal.read_text())))):
            data = (txn / str(index)).read_bytes() if mode is not None else None
            atomic(checked(root, rel), data, mode)
    shutil.rmtree(txn)


def upgrade(root, source, work, args, report):
    txn = work / "txn"
    if txn.is_symlink():
        raise ValueError("upgrade transaction must not be a symlink")
    if txn.exists():
        if args.dry_run:
            raise ValueError("interrupted upgrade needs recovery. Run bk upgrade without --dry-run")
        restore(root, txn)
        report["recovered"] = True
    files, revision = vendor.snapshot(source)
    hashes, pins, old = baseline(root, source, files)
    changes = {}
    for rel in sorted(files.keys() | hashes.keys()):
        path = checked(root, rel)
        local = path.read_bytes() if path.exists() else None
        new, mode = files.get(rel, (None, None))
        key = hashes.get(rel)
        if local == new or rel in pins:
            continue
        if (vendor.digest(local) if local is not None else None) != key:
            if "*" in args.keep_local or rel in args.keep_local:
                pins.add(rel)
                continue
            if new is not None and vendor.digest(new) == key:
                continue
            merged = None
            if key and local is not None and new is not None:
                merged = merge(source, old, work / "objects", key, rel, local, new)
            if merged is None:
                report["conflicts"].append(rel)
                continue
            new = merged
            report["merged"].append(rel)
        changes[rel] = new, mode
    report["changed"] = list(changes)
    if report["conflicts"]:
        return 1
    if args.dry_run:
        return 0
    changes[vendor.MANIFEST] = vendor.manifest(files, revision, pins), 0o644
    vendor.remember(Path(bk_app.private_folder(work, "objects")), files)
    txn.mkdir()
    journal = []
    for index, rel in enumerate(changes):
        path = checked(root, rel)
        journal.append((rel, path.stat().st_mode & 0o777 if path.exists() else None))
        if path.exists():
            atomic(txn / str(index), path.read_bytes(), 0o600)
    atomic(txn / "journal.json", json.dumps(journal).encode(), 0o600)
    try:
        for rel, (data, mode) in changes.items():
            atomic(checked(root, rel), data, mode)
        result = subprocess.run([root / "bin/bk", "check", "--json"], cwd=root, timeout=600,
                                text=True, capture_output=True)
        check = json.loads(result.stdout)
        stages = check.get("stages") if isinstance(check, dict) else None
        passed = isinstance(stages, list) and stages and all(
            isinstance(s, dict) and s.get("ok") is True for s in stages)
        if result.returncode or not passed or check.get("ok") is not True or check.get("exit_code") != 0:
            details = check.get("diagnostics", []) if isinstance(check, dict) else "invalid check result"
            raise ValueError("bk check failed: " + str(details)[:800])
        (txn / "journal.json").unlink()
    except BaseException:
        restore(root, txn)
        report["rolled_back"] = True
        raise
    shutil.rmtree(txn)
    return 0


def main():
    parser = argparse.ArgumentParser(prog="bk upgrade")
    parser.add_argument("--from", dest="source", type=Path, default=vendor.ROOT)
    parser.add_argument("--app", type=Path, default=Path(os.environ.get("BK_COMMAND_ROOT", ".")))
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--keep-local", nargs="?", const="*", action="append", default=[])
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    root = args.app.resolve()
    report = dict(command="upgrade", schema_version=1, dry_run=args.dry_run, conflicts=[], merged=[], rolled_back=False)
    try:
        if (not (root / "bk.json").is_file() or (root / "scripts/new-app.sh").exists()
                or not checked(root, vendor.KIT + "package.blood").is_file()
                or (root / "workspace.blood").is_symlink() or bk_app.locked_kit(root)):
            raise ValueError("expected a standalone, locally vendored app")
        work = Path(bk_app.private_folder(root, "build", ".upgrade"))
        with (work / "lock").open("a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            status = upgrade(root, args.source.resolve(), work, args, report)
    except BlockingIOError:
        status = 75
        report["busy"] = True
    except (OSError, ValueError, subprocess.SubprocessError, bk_app.Stop) as exc:
        report["error"] = str(exc)
        status = 3 if report["rolled_back"] else 2
    report.update(ok=status == 0, exit_code=status)
    print(json.dumps(report, indent=None if args.json else 2))
    return status


if __name__ == "__main__":
    sys.exit(main())
