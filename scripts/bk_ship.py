"""Validate release metadata and gate every step before publishing a package."""
import argparse
import json
import os
import plistlib
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))
import bk_app


def register_metadata():
    # Extend the shared strict parser just for release-aware CLI processes.
    for section in (bk_app.MAC, bk_app.IOS, bk_app.SHARED):
        section.update(version=bk_app.TEXT, build=bk_app.TEXT, ship=bk_app.PLIST)
    bk_app.MAC.update(category=bk_app.TEXT, icon=bk_app.TEXT, entitlements=bk_app.TEXT, info_plist=bk_app.PLIST,
                      copyright=bk_app.TEXT, credits=bk_app.TEXT)


def metadata(args):
    register_metadata()
    if args[0] == "_mac":
        root, app = args[1:]
        settings = bk_app.read_bk_json(root, "mac", paths=False)
        if Path(root, settings["app"]).resolve() != Path(app).resolve():
            return
        for field in ("version", "build", "category", "icon", "entitlements", "copyright", "credits"):
            value = settings.get(field)
            if value:
                if field in ("icon", "entitlements"):
                    value = str(Path(root) / value)
                print(f"MAC_{field.upper()}={shlex.quote(value)}")
        return
    sys.argv = [sys.argv[0], *args[1:]]
    if args[1] == "settings" and args[3] == "mac":
        # bundle-app reads these itself. They aren't iOS builder arguments.
        bk_app.FLAGS = tuple(pair for pair in bk_app.FLAGS if pair[0] not in ("icon", "entitlements"))
    bk_app.main()
    if args[1] == "plist" and args[3] == "mac":
        root, app, path = args[2], args[4], Path(args[5])
        settings = bk_app.read_bk_json(root, "mac", paths=False)
        extra = settings.get("info_plist", {})
        if extra and Path(root, settings["app"]).resolve() == Path(app).resolve():
            reserved = {"CFBundleShortVersionString", "CFBundleVersion", "CFBundleIconFile", "LSMinimumSystemVersion"}
            for field, key in (("category", "LSApplicationCategoryType"), ("copyright", "NSHumanReadableCopyright"),
                               ("credits", "BKCredits")):
                if settings.get(field):
                    reserved.add(key)
            if reserved.intersection(extra):
                raise ValueError("mac.info_plist conflicts with bundle metadata")
            info = plistlib.loads(path.read_bytes())
            info.update(extra)
            path.write_bytes(plistlib.dumps(info, sort_keys=False))


def run(*args):
    proc = subprocess.run(args, capture_output=True, text=True, timeout=3900)
    if proc.returncode:
        raise ValueError(f"{args[0]} failed (exit {proc.returncode})")
    return proc.stdout


def accepted(raw):
    response = json.loads(raw)
    if not isinstance(response, dict) or response.get("status") != "Accepted":
        raise ValueError("Notarization did not return Accepted")


def audit(platform, distribution, bundle=None):
    script = SCRIPTS / "store_audit.py"
    if not script.is_file():
        raise ValueError("Missing store_audit.py")
    result = json.loads(run(sys.executable, "-B", script, "--platform", platform, "--distribution", distribution,
                            "--json", *(["--bundle", bundle] if bundle else [])))
    if result.get("summary", {}).get("errors") != 0:
        raise ValueError("Store audit failed. Run bk audit --store for details.")
    return result["summary"]


def ship(args, report):
    register_metadata()
    platform, dist = args.platform, report["distribution"]
    settings = bk_app.read_bk_json(os.getcwd(), platform)
    config = settings.get("ship", {})
    name = settings["name"]
    if Path(name).name != name or name in (".", ".."):
        raise ValueError("Invalid app name")
    for key in ("version", "build"):
        if key in settings and (len(settings[key]) > 18 or not re.fullmatch(r"\d+(?:\.\d+){0,2}", settings[key])):
            raise ValueError(f"Invalid {key} in bk.json")
    report["audit"] = audit(platform, dist)
    steps = report["steps"]
    steps.append("store-audit")
    if platform == "ios":
        team = args.team or config.get("team_id") or os.getenv("BK_TEAM_ID")
        steps += ["archive", "bundle-audit", "export"]
        if not team or not re.fullmatch("[A-Za-z0-9]{10}", team):
            raise ValueError("Set ios.ship.team_id or --team to export an IPA")
        if not args.dry_run:
            flags = [item for k in ("version", "build") if k in settings for item in ("--" + k, settings[k])]
            run("./bin/bk", "archive", "ios", "--export", "--team", team, *flags)
        return

    developer = dist == "developer-id"
    steps += ["build", "bundle-audit", "sign", "verify"]
    steps += ["diskutil image create from --format UDZO", "notarytool", "staple", "gatekeeper"] if developer else ["productbuild"]
    identity = args.identity or config.get("signing_identity") or os.getenv("CODESIGN_IDENTITY", "")
    profile = args.notary_profile or config.get("notary_keychain_profile") or os.getenv("BK_NOTARY_PROFILE")
    if not identity.startswith("Developer ID Application:" if developer else "Apple Distribution:"):
        raise ValueError("Set mac.ship.signing_identity or --identity to a distribution identity")
    if developer and not profile:
        raise ValueError("Set mac.ship.notary_keychain_profile or --notary-profile")
    if not developer and not (config.get("installer_identity") and config.get("provisioning_profile")):
        raise ValueError("Set mac.ship.installer_identity and provisioning_profile for the Mac App Store")
    if not settings.get("icon"):
        raise ValueError("Set mac.icon to a release icon")
    if args.dry_run:
        return
    dest = Path("dist").resolve()
    dest.mkdir(exist_ok=True)
    final = dest / (name + (".dmg" if developer else ".pkg"))
    if final.exists():
        raise ValueError("Release already exists")
    with tempfile.TemporaryDirectory(dir=dest) as work:
        base = Path(work)
        run("./bin/bk", "build", "mac", "--out-dir", base)
        stage = base / "stage"
        stage.mkdir()
        app = stage / (name + ".app")
        (base / app.name).rename(app)
        audit("mac", dist, app)
        ent = ["--entitlements", settings["entitlements"]] if "entitlements" in settings else []
        if not developer:
            run("ditto", config["provisioning_profile"], app / "Contents/embedded.provisionprofile")
        run("codesign", "--force", "--options", "runtime", "--timestamp", "--sign", identity, *ent, app)
        run("codesign", "--verify", "--deep", "--strict", app)
        artifact = base / final.name
        if developer:
            (stage / "Applications").symlink_to("/Applications")
            run("diskutil", "image", "create", "from", "--format", "UDZO", "--volumeName", name, stage, artifact)
            run("codesign", "--force", "--timestamp", "--sign", identity, artifact)
            run("codesign", "--verify", artifact)
            accepted(run("xcrun", "notarytool", "submit", artifact, "--keychain-profile", profile,
                         "--wait", "--timeout", "1h", "--output-format", "json"))
            run("xcrun", "stapler", "staple", artifact)
            run("xcrun", "stapler", "validate", artifact)
            run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", artifact)
        else:
            run("productbuild", "--component", app, "/Applications", "--sign", config["installer_identity"], artifact)
            run("pkgutil", "--check-signature", artifact)
        if not artifact.stat().st_size:
            raise ValueError("Empty release artifact")
        os.link(artifact, final)
        report["artifact"] = str(final)


def main():
    parser = argparse.ArgumentParser(prog="bk ship")
    parser.add_argument("platform", choices=["mac", "ios"])
    parser.add_argument("--distribution", choices=["developer-id", "app-store"])
    for flag in ("--identity", "--team", "--notary-profile"):
        parser.add_argument(flag)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    report = dict(schema_version=1, command="ship", platform=args.platform, dry_run=args.dry_run, steps=[],
                  distribution=args.distribution or ("app-store" if args.platform == "ios" else "developer-id"))
    try:
        ship(args, report)
        status = 0
    except (bk_app.Stop, OSError, TypeError, ValueError, AttributeError, subprocess.SubprocessError) as exc:
        status = 1
        report["error"] = "Release command timed out" if isinstance(exc, subprocess.TimeoutExpired) else str(exc)
    report.update(ok=status == 0, exit_code=status)
    print(json.dumps(report, indent=None if args.json else 2))
    return status


if __name__ == "__main__":
    if sys.argv[1:2] in (["_app"], ["_mac"]):
        try:
            metadata(sys.argv[1:])
        except (bk_app.Stop, OSError, ValueError) as exc:
            sys.exit(f"bk: {exc}")
    else:
        sys.exit(main())
