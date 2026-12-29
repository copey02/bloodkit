"""Canonical inputs and upstream byte hashes for standalone BloodKit apps."""
import hashlib
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
KIT = "vendor/bloodkit/"
MANIFEST = ".bk-vendor.sha256"
SCRIPTS = """
gen-entry.sh app-metadata.sh build-mac.sh build-ios.sh archive-ios.sh look-ios.sh look-mac.sh look_record.py
audit.sh contact-sheet.m bundle-app.sh accent-color.sh compile-metallib.sh dev.sh dev_loop.py
bk_dev_ctl.py bk_api.py bk_lint.py diagnostics.py bk_diag.py bk_recipe.py bk_verify.py verify_plan.py
bk_app.py bk_mcp.py store_audit.py bk_plan.py trace_dx.py doctor.sh look/mac_harness.m
bk_host_cache.py bkclient.c bkd.py sim_lanes.py lib-local-lock.sh bk_doctor.py bk_warmup.py
bk_vendor.py bk_upgrade.py bk_ship.py grade_app.py
""".split()
FIXED = {"bin/bk", "AGENTS.md", "docs/API.md", "docs/LOW_LEVEL_API.md", "docs/llms.txt",
         *("scripts/" + name for name in SCRIPTS)}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def git(root, *args):
    return subprocess.check_output(["git", "-C", root, *args], stderr=subprocess.DEVNULL)


def origin(rel):
    if rel in (KIT + "LICENSE", KIT + "THIRD-PARTY-NOTICES.md"):
        return Path(rel).name
    return rel[len("vendor/"):] if rel.startswith(KIT) else rel


def standalone(data):
    return re.sub(rb" In this repo pass [^\n]*?--app examples/rows100k[^\n]*", b"", data)


def snapshot(root):
    if not (root / "bloodkit/package.blood").is_file():
        raise ValueError("--from requires a BloodKit checkout or release")
    version = (root / "VERSION").read_text().strip()
    rev = ""
    if (root / ".git").exists():
        version = git(root, "describe", "--always", "--dirty").decode().strip()
        rev = git(root, "rev-parse", "HEAD").decode().strip()
    names = FIXED | {KIT + "LICENSE", KIT + "THIRD-PARTY-NOTICES.md"}
    for folder, prefix in (("bloodkit", "vendor/"), ("recipes", "")):
        for path in (root / folder).rglob("*"):
            rel = path.relative_to(root)
            if not any(part.startswith(".") or part == "build" for part in rel.parts) and path.is_file():
                names.add(prefix + rel.as_posix())
    files = {}
    for rel in sorted(names):
        source = root / origin(rel)
        if root not in source.resolve().parents:
            raise ValueError(f"source escapes BloodKit checkout: {rel}")
        data = source.read_bytes()
        files[rel] = (standalone(data) if rel == "AGENTS.md" else data, source.stat().st_mode & 0o777)
    files[KIT + "VERSION"] = ((version + "\n").encode(), 0o644)
    return files, rev


def manifest(files, rev, pins=()):
    lines = ["# bk-vendor-manifest 1", "# revision: " + rev, "# links: CLAUDE.md=AGENTS.md"]
    lines.extend("# keep-local: " + rel for rel in sorted(pins))
    lines.extend(f"{digest(data)}  {rel}" for rel, (data, _) in sorted(files.items()))
    return ("\n".join(lines) + "\n").encode()


def remember(folder, files):
    # Unpacked and dirty SDKs may have no matching git blob. Only hash-verified
    # text is reused for diff3, and a missing cache never authorizes overwrites.
    folder.mkdir(parents=True, exist_ok=True)
    for data, _ in files.values():
        if b"\0" not in data:
            path = folder / digest(data)
            if not path.exists():
                path.write_bytes(data)


def install(dest):
    files, rev = snapshot(ROOT)
    for rel, (data, mode) in files.items():
        path = dest / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        path.chmod(mode)
    (dest / "CLAUDE.md").symlink_to("AGENTS.md")
    (dest / MANIFEST).write_bytes(manifest(files, rev))
    remember(dest / "build/.upgrade/objects", files)


if __name__ == "__main__":
    install(Path(sys.argv[1]))
