#!/usr/bin/python3
"""`bk audit --store`: what App Store Connect refuses, found offline and without a compiler.

Exit 0 with no errors, 1 with errors (warnings too with --strict), 2 on a wrong call.
Matched secrets are never printed: a finding shows the first and last characters only.
A line with `audit:allow-secret` is not checked for secrets.
"""
import argparse
import json
import math
import os
from pathlib import Path
import plistlib
import re
import struct
import sys
import time

sys.dont_write_bytecode = True
SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))
import bk_app  # noqa: E402

SKIP = {".git", "build", ".build", ".blood", "vendor", "node_modules", "DerivedData"}
NATIVE = (".m", ".mm", ".swift", ".c", ".h", ".inc", ".cpp")
SDK_FLOOR = 26

# Privacy key -> the calls that need it (ITMS-90683).
USAGE = {
    "NSCameraUsageDescription": r"\bAVCapture(Device|Session)\b|UIImagePickerControllerSourceTypeCamera",
    "NSMicrophoneUsageDescription": r"\bAVAudioRecorder\b|requestRecordPermission|AVMediaTypeAudio",
    "NSPhotoLibraryUsageDescription": r"\bPH(PhotoLibrary|Asset)\b",
    "NSContactsUsageDescription": r"\bCNContactStore\b",
    "NSLocationWhenInUseUsageDescription": r"\bCLLocationManager\b",
    "NSCalendarsFullAccessUsageDescription": r"\bEKEventStore\b",
    "NSHealthShareUsageDescription": r"\bHKHealthStore\b",
    "NSMotionUsageDescription": r"\bCMMotion(Activity)?Manager\b",
    "NSSpeechRecognitionUsageDescription": r"\bSFSpeechRecognizer\b",
    "NSAppleMusicUsageDescription": r"\bMPMediaLibrary\b",
    "NSBluetoothAlwaysUsageDescription": r"\bCB(Central|Peripheral)Manager\b",
    "NSUserTrackingUsageDescription": r"\b(ATTrackingManager|ASIdentifierManager)\b",
    "NFCReaderUsageDescription": r"\bNFC(NDEF|Tag)ReaderSession\b",
    "NSLocalNetworkUsageDescription": r"\b(NWBrowser|NSNetService(Browser)?)\b",
}

# Required-reason APIs (ITMS-91053..91056) and the reasons that Apple takes (TN3181).
REASONS = {
    "FileTimestamp": "DDA9.1 C617.1 3B52.1 0A2A.1",
    "SystemBootTime": "35F9.1 8FFB.1 3D61.1",
    "DiskSpace": "85F4.1 E174.1 7D9E.1 B728.1",
    "ActiveKeyboards": "3EC4.1 54BD.1",
    "UserDefaults": "CA92.1 1C8F.1 C56D.1 AC6B.1",
}
APIS = {
    "FileTimestamp": r"\b(creationDate|NSFileCreationDate|fileModificationDate|NSFileModificationDate|"
                     r"contentModificationDateKey|creationDateKey)\b|\b(getattrlist\w*|stat|fstat|fstatat|lstat)\s*\(",
    "SystemBootTime": r"\bsystemUptime\b|\bmach_absolute_time\s*\(",
    "DiskSpace": r"\b(volumeAvailableCapacity\w*Key|volumeTotalCapacityKey|NSFileSystemFreeSize|NSFileSystemSize|"
                 r"systemFreeSize|systemSize)\b|\b(statfs|statvfs|fstatfs|fstatvfs)\s*\(",
    "ActiveKeyboards": r"\bactiveInputModes\b",
    "UserDefaults": r"\b(NSUserDefaults|UserDefaults)\b",
}
CATEGORY = "NSPrivacyAccessedAPICategory"

SECRETS = [
    ("AWS access key", r"\b(AKIA|ASIA)[0-9A-Z]{16}\b"),
    ("GitHub token", r"\bgh[pousr]_[A-Za-z0-9]{36,}\b|\bgithub_pat_[A-Za-z0-9_]{40,}"),
    ("API secret key", r"\bsk-[A-Za-z0-9_-]{20,}|\bsk_live_[A-Za-z0-9]{16,}"),
    ("Google API key", r"\bAIza[0-9A-Za-z_-]{35}"),
    ("Slack token", r"\bxox[abprs]-[A-Za-z0-9-]{10,}"),
    ("webhook URL", r"https://(hooks\.slack\.com/services|discord(app)?\.com/api/webhooks)/[A-Za-z0-9/_-]{20,}"),
    ("SendGrid key", r"\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}"),
    ("JSON web token", r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"),
    ("private key", r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    ("password in a URL", r"\b[a-z][a-z0-9+.-]*://[^/\s:@\"'$]+:[^/\s:@\"'$]{3,}@[A-Za-z0-9.-]+"),
]
NAMED_SECRET = re.compile(r"""(?i)\b\w*(api_?key|secret|token|password)\w*\s*[:=]\s*"([A-Za-z0-9+/_=-]{24,})\"""")
KEY_FILES = re.compile(r"(?i)^(AuthKey_.*\.p8|.*\.(p12|pem|mobileprovision)|\.env(\..*)?)$")


def redact(value):
    return value[:3] + "…" + value[-2:] if len(value) > 8 else "…"


def entropy(text):
    return -sum(p * math.log2(p) for p in (text.count(c) / len(text) for c in set(text)))


def code_only(text):
    """Comments and string contents blanked, with the same lines, so API names in prose do not count."""
    return re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"', lambda m: "\n" * m[0].count("\n") or " ", text, flags=re.S)


def files_under(folder):
    for base, dirs, names in os.walk(folder):
        dirs[:] = sorted(d for d in dirs if d not in SKIP)
        for name in sorted(names):
            yield Path(base) / name


def png_info(path):
    """(width, height, has_alpha) from the chunk headers, or None."""
    try:
        with open(path, "rb") as f:
            if f.read(8) != b"\x89PNG\r\n\x1a\n":
                return None
            width = height = 0
            alpha = False
            while True:
                head = f.read(8)
                if len(head) < 8:
                    return width, height, alpha
                size, tag = struct.unpack(">I4s", head)
                if tag == b"IHDR":
                    body = f.read(size)
                    width, height, _, colour = struct.unpack(">IIBB", body[:10])
                    alpha = colour in (4, 6)
                    f.seek(4, 1)
                    continue
                if tag == b"tRNS":
                    alpha = True
                if tag == b"IDAT":
                    return width, height, alpha
                f.seek(size + 4, 1)
    except (OSError, struct.error):
        return None


class Audit:
    def __init__(self, root, platform):
        self.root, self.platform, self.findings, self.checked = root, platform, [], []

    def add(self, severity, rule, detail, fix, itms=None, path=None, line=None):
        if path is not None:
            path = os.path.relpath(path, self.root)
        self.findings.append(dict(severity=severity, rule="store/" + rule, itms=itms, path=path,
                                  line=line, detail=detail, fix=fix))

    def secrets(self, sources, resources):
        self.checked.append("secrets")
        for path in resources:
            if KEY_FILES.match(path.name):
                self.add("error", "secret-hardcoded", f"{path.name} would ship inside the app",
                         "Remove the key file from the bundled resources", path=path)
        for path, text in sources:
            for number, line in enumerate(text.split("\n"), 1):
                if "audit:allow-secret" in line:
                    continue
                for label, pattern in SECRETS:
                    hit = re.search(pattern, line)
                    if hit:
                        self.add("error", "secret-hardcoded", f"{label} {redact(hit[0])} in the source",
                                 "Keep secrets on a server, or ask the user for them and store them in the Keychain",
                                 path=path, line=number)
                        break
                else:
                    named = NAMED_SECRET.search(line)
                    if named and entropy(named[2]) > 4.0:
                        self.add("warning", "secret-entropy", f"a random-looking {named[1].lower()} {redact(named[2])}",
                                 "Move it out of the app, or mark the line audit:allow-secret", path=path, line=number)

    def transport(self, sources, info):
        self.checked.append("ats")
        ats = info.get("NSAppTransportSecurity")
        if isinstance(ats, dict) and ats.get("NSAllowsArbitraryLoads"):
            self.add("warning", "ats-arbitrary-loads", "NSAllowsArbitraryLoads turns off App Transport Security",
                     "Use HTTPS, or except single domains with NSExceptionDomains")
        for path, text in sources:
            for number, line in enumerate(text.split("\n"), 1):
                hit = re.search(r'"http://(?!localhost|127\.|0\.0\.0\.0|www\.w3\.org|www\.apple\.com/DTDs)[^"]+"', line)
                if hit and not line.lstrip().startswith("//"):
                    self.add("warning", "ats-cleartext-url", "a plain http:// URL, which iOS blocks",
                             "Use https://", path=path, line=number)

    def purpose_strings(self, code, info):
        self.checked.append("usage-descriptions")
        for key, pattern in USAGE.items():
            for path, text in code:
                hit = re.search(pattern, text)
                if not hit:
                    continue
                value = info.get(key)
                if not isinstance(value, str) or not value.strip():
                    self.add("error", "itms-90683", f"{hit[0]} needs {key}",
                             f'Add "{key}" to ios.info_plist in bk.json, saying why the app asks', "ITMS-90683",
                             path, text.count("\n", 0, hit.start()) + 1)
                elif len(value.split()) < 4:
                    self.add("warning", "purpose-string-weak", f"{key} does not say why the app needs it",
                             "Write a full sentence about what the user gets", "ITMS-90683")
                break

    def privacy(self, code, manifest_path, host_path):
        self.checked.append("privacy-manifest")
        declared, own = {}, {}
        for path, is_own in ((host_path, False), (manifest_path, True)):
            if path is None or not path.is_file():
                if path is not None and is_own:
                    self.add("error", "itms-91056", "the privacy manifest does not exist", "Check the path",
                             "ITMS-91056", path)
                continue
            try:
                with open(path, "rb") as f:
                    manifest = plistlib.load(f)
                entries = manifest.get("NSPrivacyAccessedAPITypes", [])
                parsed = [(e["NSPrivacyAccessedAPIType"], e["NSPrivacyAccessedAPITypeReasons"]) for e in entries]
                if not all(isinstance(n, str) and isinstance(c, list) and c for n, c in parsed):
                    raise ValueError
            except Exception:
                self.add("error", "itms-91056", "the privacy manifest is not a valid property list",
                         "Give each entry a category and a non-empty reason list", "ITMS-91056", path)
                continue
            if is_own:
                self.manifest_rules(manifest, path)
            for name, codes in parsed:
                short = name[len(CATEGORY):] if name.startswith(CATEGORY) else None
                if short not in REASONS:
                    self.add("error", "itms-91054", f"unknown API category {name}",
                             "Use one of Apple's five categories", "ITMS-91054", path)
                    continue
                for reason in codes:
                    if reason not in REASONS[short].split():
                        self.add("error", "itms-91055", f"reason {reason} is not valid for {short}",
                                 f"Use one of: {REASONS[short]}", "ITMS-91055", path)
                declared[short] = codes
                if is_own:
                    own[short] = path
        used = set()
        for short, pattern in APIS.items():
            for path, text in code:
                hit = re.search(pattern, text)
                if hit:
                    used.add(short)
                    if short not in declared:
                        self.add("error", "itms-91053", f"{hit[0].rstrip(' (')} is a {short} API with no declared reason",
                                 f"Declare {CATEGORY}{short} in ios.privacy_manifest (reasons: {REASONS[short]})",
                                 "ITMS-91053", path, text.count("\n", 0, hit.start()) + 1)
                    break
        for short, path in own.items():
            if short not in used and code:
                self.add("note", "privacy-manifest-unused", f"{short} is declared but the app's code does not use it",
                         "Remove it unless a library needs it", path=path)

    def manifest_rules(self, manifest, path):
        def bad(detail, fix):
            self.add("error", "itms-91056", detail, fix, "ITMS-91056", path)

        tracking, domains = manifest.get("NSPrivacyTracking"), manifest.get("NSPrivacyTrackingDomains")
        if tracking is not None and not isinstance(tracking, bool):
            bad("NSPrivacyTracking is not a boolean", "Write true or false")
        if tracking is True and not domains:
            bad("tracking without NSPrivacyTrackingDomains", "List the tracking domains")
        if tracking is False and domains:
            bad("NSPrivacyTrackingDomains although tracking is off", "Remove the domains")
        if domains is not None and (not domains or any(not isinstance(d, str) or re.search(r"[/?#:\s]", d) for d in domains)):
            bad("tracking domains must be plain host names", "Remove scheme, path and query")

    def icons(self, icon):
        self.checked.append("icon")
        if icon is None:
            return
        if not icon.exists():
            self.add("error", "itms-90717", "the configured icon does not exist", "Check icon in bk.json",
                     "ITMS-90717", icon)
        elif icon.suffix == ".icon":
            try:
                layered = json.loads((icon / "icon.json").read_text())
            except (OSError, ValueError):
                return self.add("error", "itms-90717", "the .icon has no readable icon.json",
                                "Save it again in Icon Composer", "ITMS-90717", icon)
            if "fill" not in layered and "fill-specializations" not in layered:
                self.add("warning", "itms-90717", "the layered icon has no background fill, so it can show through",
                         "Give the icon a background in Icon Composer", "ITMS-90717", icon)
        elif icon.suffix.lower() == ".png":
            info = png_info(icon)
            if info is None:
                return self.add("error", "itms-90717", "the icon is not a PNG", "Export a 1024x1024 PNG",
                                "ITMS-90717", icon)
            width, height, alpha = info
            if alpha:
                self.add("error", "itms-90717", "the icon has an alpha channel", "Export it without transparency",
                         "ITMS-90717", icon)
            if (width, height) != (1024, 1024):
                self.add("error", "icon-size", f"the icon is {width}x{height}", "Export it at 1024x1024",
                         "ITMS-90717", icon)

    def private_api(self, code):
        self.checked.append("private-api")
        for path, text in code:
            for rule, itms, pattern, fix in (
                    ("itms-90809", "ITMS-90809", r"\bUIWebView\b", "Use WKWebView"),
                    ("itms-90338", "ITMS-90338", r"\b_UI[A-Z]\w+|\bPrivateFrameworks\b|NSSelectorFromString\(@\"_",
                     "Use public API only")):
                hit = re.search(pattern, text)
                if hit:
                    self.add("error", rule, f"{hit[0]} is not allowed in App Store apps", fix, itms, path,
                             text.count("\n", 0, hit.start()) + 1)

    def entitlements(self, path):
        self.checked.append("entitlements")
        if path is None or not path.is_file():
            return
        try:
            with open(path, "rb") as f:
                keys = plistlib.load(f)
            assert isinstance(keys, dict)
        except Exception:
            return self.add("error", "entitlement-invalid", "the entitlements are not a property list",
                            "Write an XML plist dictionary", "ITMS-90046", path)
        for key, value in keys.items():
            if key in ("get-task-allow", "com.apple.security.get-task-allow") and value or key.startswith("com.apple.private."):
                self.add("error", "itms-90046", f"{key} is not allowed in a distributed app",
                         "Remove it from the entitlements", "ITMS-90046", path)

    def bundle(self, bundle):
        self.checked.append("bundle")
        contents = bundle / "Contents" if (bundle / "Contents").is_dir() else bundle
        try:
            with open(contents / "Info.plist", "rb") as f:
                info = plistlib.load(f)
        except Exception:
            self.add("error", "bundle-invalid", "the bundle has no readable Info.plist", "Build the app again",
                     path=bundle)
            return {}
        sdk = re.search(r"(\d+)", str(info.get("DTSDKName", "")))
        if sdk and int(sdk[1]) < SDK_FLOOR:
            self.add("error", "itms-90725", f"built with {info['DTSDKName']}", f"Build with the {SDK_FLOOR} SDK or newer",
                     "ITMS-90725", contents / "Info.plist")
        if "ITSAppUsesNonExemptEncryption" not in info and self.platform == "ios":
            self.add("warning", "export-compliance", "App Store Connect will ask about encryption at each upload",
                     "Set ITSAppUsesNonExemptEncryption", path=contents / "Info.plist")
        for framework in sorted((contents / "Frameworks").glob("*.framework")):
            if not any(framework.rglob("PrivacyInfo.xcprivacy")):
                self.add("error", "itms-91061", f"{framework.name} has no privacy manifest",
                         "Use a version of the SDK that ships one", "ITMS-91061", framework)
        return info


def locate(root, app):
    """The app folder: the one given, the one in bk.json, or the workspace's only app."""
    if app:
        return (root / app).resolve() if not os.path.isabs(app) else Path(app)
    if (root / "examples" / "rows100k" / "package.blood").is_file():
        return root / "examples" / "rows100k"
    for package in sorted(root.glob("*/package.blood")):
        if (package.parent / "src" / "state.blood").is_file():
            return package.parent
    return None


def run(args):
    started = time.monotonic()
    root = Path(args.root or os.getcwd()).resolve()
    if not args.root:
        root = next((p for p in [root, *root.parents] if (p / "workspace.blood").exists()), root)
    settings = {}
    distribution = getattr(args, "distribution", None) or ("developer-id" if args.platform == "mac" else "app-store")
    if args.platform == "ios" and distribution != "app-store":
        raise ValueError("iOS requires app-store distribution")
    if (root / "bk.json").is_file():
        from bk_ship import register_metadata
        register_metadata()
        settings = bk_app.read_bk_json(str(root), args.platform, paths=False)
    app = locate(root, args.app or settings.get("app"))
    bundle = Path(args.bundle).resolve() if args.bundle else None
    if bundle is None and (app is None or not (app / "package.blood").is_file()):
        raise ValueError("no app found: give --app DIR or --bundle PATH")
    if bundle is not None and not bundle.is_dir():
        raise ValueError(f"there is no bundle {args.bundle}")
    audit = Audit(root, args.platform)

    def setting_path(key, given=None):
        if given:
            return Path(given).resolve()
        return root / settings[key] if settings.get(key) else None

    icon = setting_path("icon", args.icon)
    manifest = setting_path("privacy_manifest", args.privacy_manifest)
    resources = []
    for item in settings.get("resources", []):
        path = root / item
        resources.extend(files_under(path) if path.is_dir() else [path])
    sources = []
    if app is not None and app.is_dir():
        for path in files_under(app):
            if path.suffix == ".blood" or path.suffix in NATIVE:
                try:
                    sources.append((path, path.read_text(errors="replace")))
                except OSError:
                    pass
    for path in resources:
        if path.suffix in (".json", ".plist", ".txt", ".js", ".html", ".xml") and path.is_file() \
                and path.stat().st_size < 1 << 20:
            sources.append((path, path.read_text(errors="replace")))
    # The build writes NSFaceIDUsageDescription itself.
    info = {"NSFaceIDUsageDescription": "Authenticate with Face ID in this app.", **settings.get("info_plist", {})}
    if bundle is not None:
        info.update(audit.bundle(bundle))
        if manifest is None and (bundle / "PrivacyInfo.xcprivacy").is_file():
            manifest = bundle / "PrivacyInfo.xcprivacy"
    code = [(p, code_only(t)) for p, t in sources if p.suffix == ".blood" or p.suffix in NATIVE]
    host = next((p for p in (root / "bloodkit/ios/PrivacyInfo.xcprivacy",
                             root / "vendor/bloodkit/ios/PrivacyInfo.xcprivacy",
                             SCRIPTS.parent / "bloodkit/ios/PrivacyInfo.xcprivacy") if p.is_file()), None)
    audit.secrets(sources, resources)
    audit.transport(sources, info)
    audit.private_api(code)
    if args.platform == "ios":
        audit.purpose_strings(code, info)
        audit.privacy(code, manifest, host)
        entitlements = setting_path("entitlements")
        if getattr(args, "sources_only", False):
            # build-ios.sh is about to check these files, and says better what is wrong with them.
            theirs = {os.path.relpath(p, root) for p in (manifest, entitlements) if p}
            audit.findings = [f for f in audit.findings if f["path"] not in theirs]
        else:
            audit.icons(icon)
            audit.entitlements(entitlements)
    else:
        entitlements = setting_path("entitlements")
        audit.entitlements(entitlements)
        if entitlements and not entitlements.is_file():
            audit.add("error", "entitlement-missing", "Missing entitlements file", "Check mac.entitlements")
        if icon and icon.suffix.lower() == ".icns":
            if not icon.is_file() or icon.read_bytes()[:4] != b"icns":
                audit.add("error", "icon-invalid", "Invalid Mac icon", "Supply a valid .icns")
        else:
            audit.icons(icon)
        if distribution == "app-store":
            try:
                keys = plistlib.loads(entitlements.read_bytes()) if entitlements else {}
            except (OSError, ValueError, plistlib.InvalidFileException):
                keys = {}
            if not isinstance(keys, dict) or keys.get("com.apple.security.app-sandbox") is not True:
                audit.add("error", "mac-sandbox", "Mac App Store builds require App Sandbox",
                          "Enable com.apple.security.app-sandbox in mac.entitlements")
            if not (info.get("LSApplicationCategoryType") or settings.get("category")):
                audit.add("error", "mac-category", "Missing app category", "Set mac.category in bk.json")
    order = {"error": 0, "warning": 1, "note": 2}
    findings = sorted(audit.findings, key=lambda f: order[f["severity"]])
    count = {level: sum(f["severity"] == level for f in findings) for level in order}
    return {
        "app": os.path.relpath(app, root) if app else None, "platform": args.platform, "engine": "store", "distribution": distribution,
        "millis": round((time.monotonic() - started) * 1000, 1),
        "bundle": os.path.relpath(bundle, root) if bundle else None, "findings": findings,
        "summary": {"errors": count["error"], "warnings": count["warning"], "notes": count["note"],
                    "checked": audit.checked},
    }


def main(argv=None):
    parser = argparse.ArgumentParser(prog="bk audit --store")
    parser.add_argument("--app")
    parser.add_argument("--root")
    parser.add_argument("--bundle")
    parser.add_argument("--platform", choices=["ios", "mac"], default="ios")
    parser.add_argument("--distribution", choices=["developer-id", "app-store"])
    parser.add_argument("--icon")
    parser.add_argument("--privacy-manifest")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--sources-only", action="store_true", help="not the icon, manifest and entitlements files")
    args = parser.parse_args(argv)
    try:
        result = run(args)
    except (ValueError, OSError, bk_app.Stop) as error:
        print(f"bk: audit --store: {error}", file=sys.stderr)
        return 2
    summary = result["summary"]
    failed = summary["errors"] or args.strict and summary["warnings"]
    if args.json:
        print(json.dumps(result, separators=(",", ":"), ensure_ascii=False))
    else:
        for f in result["findings"]:
            where = f["path"] + (f":{f['line']}" if f["line"] else "") if f["path"] else result["app"]
            print(f"{where}: {f['severity']} [{f['rule']}] {f['detail']} — {f['fix']}")
        print(f"store audit: {summary['errors']} errors, {summary['warnings']} warnings, {summary['notes']} notes"
              f" ({result['millis']} ms)")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
