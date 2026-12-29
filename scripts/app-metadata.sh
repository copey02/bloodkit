#!/bin/bash
# Shared by the starter and the standalone Mac and iOS build scripts.

bk_check_app_identity() {
    # The executable name is one path component. Check before creating or replacing any output.
    if [[ "$1" == . || "$1" == .. || "$1" == */* || "$1" == *[[:cntrl:]]* || ! "$1" =~ [^[:space:]] ]]; then
        echo "error: give an app name without a slash or control characters (for example, Field Notes)" >&2
        return 1
    fi
    case "$2" in
        ""|.*|*.|*..*|*[!a-zA-Z0-9.-]*)
            echo "error: give a bundle ID with letters, digits, hyphens and dots (for example, com.example.fieldnotes)" >&2
            return 1 ;;
    esac
}

bk_blood_text() {
    printf '%s\n' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\$/$$/g'
}

bk_plist_text() {
    printf '%s\n' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

# codesign can seal a composed filename as a resource instead of recognizing the main executable.
# Keep the original name for display. The executable and its plist entry use the same decomposed spelling.
bk_executable_name() {
    local LC_ALL=C
    case "$1" in
        *[![:print:]]*) /usr/bin/python3 -c 'import sys, unicodedata; print(unicodedata.normalize("NFD", sys.argv[1]))' "$1" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# bk_check_version <--version|--build> <value>. App Store Connect takes up to three numbers and 18 characters for both.
bk_check_version() {
    if [[ ! "$2" =~ ^[0-9]+(\.[0-9]+){0,2}$ || "${#2}" -gt 18 ]]; then
        echo "error: $1 needs one to three numbers with dots between them (for example, 1.2.3), but got '$2'" >&2
        return 1
    fi
}

bk_check_entitlements() {
    if [[ ! -f "$1" ]]; then
        echo "error: there is no entitlements file '$1'" >&2
        return 1
    fi
    # plutil also accepts a bare word as a property list
    if ! plutil -lint -s "$1" >&2 || [[ "$(/usr/libexec/PlistBuddy -c Print "$1" 2>/dev/null)" != "Dict {"* ]]; then
        echo "error: the entitlements file '$1' is not a property list with a dictionary" >&2
        return 1
    fi
}

# bk_mac_identity: who signs a development build of a Mac app: CODESIGN_IDENTITY, else the first valid Developer ID Application
# or Apple Development certificate, else "-" (ad hoc). BK_SIGN_ADHOC=1 leaves the certificates alone.
bk_mac_identity() {
    local found=""
    if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then printf '%s\n' "$CODESIGN_IDENTITY"; return; fi
    if [[ "${BK_SIGN_ADHOC:-0}" != 1 ]]; then
        found="$(security find-identity -v -p codesigning 2>/dev/null |
            awk '!found && /"(Developer ID Application|Apple Development)[:"]/ { print $2; found = 1 }')" || found=""
    fi
    printf '%s\n' "${found:--}"
}

# bk_sign_mac_app <app> [entitlements] [identity]. A certificate stays the same from build to build, and with it what the
# person allowed the app: notifications, files, the keychain. An ad-hoc signature is a new app to macOS each time.
# One that was found here and can't sign, as in a locked keychain, gives way to ad hoc. One that was asked for must work.
bk_sign_mac_app() {
    local app="$1" entitlements="${2:-}" asked="${3:-${CODESIGN_IDENTITY:-}}" identity why
    local options=(--force)
    if [[ -n "$entitlements" ]]; then options+=(--entitlements "$entitlements"); fi
    identity="${asked:-$(bk_mac_identity)}"
    if [[ "$identity" != - ]]; then
        if why="$(codesign "${options[@]}" --timestamp=none --sign "$identity" "$app" 2>&1)"; then return 0; fi
        if [[ -n "$asked" ]]; then printf '%s\n' "$why" >&2; return 1; fi
        echo "note: the certificate $identity could not sign $app, so it is signed ad hoc: $(tail -n 1 <<< "$why")" >&2
    fi
    if ! why="$(codesign "${options[@]}" --sign - "$app" 2>&1)"; then printf '%s\n' "$why" >&2; return 1; fi
}

# bk_check_layered_icon <file.icon>: Icon Composer saves a folder with an icon.json.
bk_check_layered_icon() {
    if [[ ! -d "$1" ]]; then echo "error: there is no icon file '$1'" >&2; return 1; fi
    if [[ ! -f "$1/icon.json" ]] || ! /usr/bin/python3 -I -c 'import json, sys; json.load(open(sys.argv[1]))' "$1/icon.json" 2>/dev/null; then
        echo "error: the icon '$1' has no readable icon.json. Save it with Icon Composer" >&2
        return 1
    fi
}

# `bk build --profile`: wall time of each stage, on stderr once the build is done. bk_profile <stage that starts now>.
bk_profile() {
    if [[ "${BK_PROFILE:-0}" != 1 ]]; then return 0; fi
    local now
    now="$(/usr/bin/perl -MTime::HiRes=time -e 'printf "%.0f", time * 1000')"
    if [[ -n "${BK_PROFILE_STAGE:-}" ]]; then
        BK_PROFILE_ROWS="${BK_PROFILE_ROWS:-}$(printf '  %-32s %7d' "$BK_PROFILE_STAGE" $((now - BK_PROFILE_AT)))"$'\n'
    else
        BK_PROFILE_START="$now"
    fi
    BK_PROFILE_STAGE="$1" BK_PROFILE_AT="$now"
}
bk_profile_report() {
    if [[ "${BK_PROFILE:-0}" != 1 ]]; then return 0; fi
    bk_profile done
    printf 'bk profile (ms)\n%s  %-32s %7d\n' "$BK_PROFILE_ROWS" total $((BK_PROFILE_AT - BK_PROFILE_START)) >&2
}

# bk_check_archive_input <version> <build> <icon>: what the App Store needs and only the developer knows.
bk_check_archive_input() {
    if [[ -z "$1" ]]; then echo "error: an archive needs --version (for example, --version 1.2)" >&2; return 1; fi
    if [[ -z "$2" ]]; then echo "error: an archive needs --build, higher than in your last upload (for example, --build 7)" >&2; return 1; fi
    bk_check_version --version "$1" || return 1
    bk_check_version --build "$2" || return 1
    if [[ "$3" == *.svg ]]; then
        echo "error: an archive needs --icon with your own 1024x1024 PNG or .icon file. BloodKit's placeholder icon can't go to the App Store" >&2
        return 1
    fi
    if [[ "${3%/}" == *.icon ]]; then bk_check_layered_icon "${3%/}"; return; fi
    if [[ ! -f "$3" ]]; then echo "error: there is no icon file '$3'" >&2; return 1; fi
    local info size
    info="$(sips -g format -g pixelWidth -g pixelHeight -g hasAlpha "$3" 2>/dev/null)" || info=""
    # sips believes the name of a file that it can't read, and then has no size for it
    if [[ "$info" != *"format: png"* || "$info" == *"<nil>"* ]]; then
        echo "error: the icon '$3' is not a PNG. Give a 1024x1024 PNG or a .icon file" >&2
        return 1
    fi
    size="$(awk '$1 == "pixelWidth:" { w = $2 } $1 == "pixelHeight:" { h = $2 } END { print w "x" h }' <<< "$info")"
    if [[ "$size" != 1024x1024 ]]; then
        echo "error: the icon '$3' is $size. The App Store needs 1024x1024" >&2
        return 1
    fi
    if [[ "$info" == *"hasAlpha: yes"* ]]; then
        echo "error: the icon '$3' has an alpha channel, and the App Store refuses it (ITMS-90717). Export it without transparency" >&2
        return 1
    fi
}

# bk_merge_privacy <host manifest> <app manifest>. Validate and merge before compiling.
bk_merge_privacy() {
    if [[ ! -f "$2" ]] || ! plutil -lint -s -- "$2" >&2; then
        echo "error: --privacy-manifest needs a valid privacy property list" >&2
        return 1
    fi
    /usr/bin/python3 -I - "$1" "$2" <<'PY'
import plistlib, sys

def load(path):
    with open(path, "rb") as f:
        manifest = plistlib.load(f)
    if not isinstance(manifest, dict):
        sys.exit("error: --privacy-manifest needs a dictionary")
    return manifest

types = "NSPrivacyAccessedAPITypes"
category = "NSPrivacyAccessedAPIType"
reasons = "NSPrivacyAccessedAPITypeReasons"
# Apple's required-reason APIs and the only reasons that it takes for each (TN3181).
APPLE = {"NSPrivacyAccessedAPICategory" + name: set(codes.split()) for name, codes in (
    ("FileTimestamp", "DDA9.1 C617.1 3B52.1 0A2A.1"), ("SystemBootTime", "35F9.1 8FFB.1 3D61.1"),
    ("DiskSpace", "85F4.1 E174.1 7D9E.1 B728.1"), ("ActiveKeyboards", "3EC4.1 54BD.1"),
    ("UserDefaults", "CA92.1 1C8F.1 C56D.1 AC6B.1"))}

def refuse(why):
    sys.exit("error: --privacy-manifest " + why)

def check_tracking(manifest):
    domains = manifest.get("NSPrivacyTrackingDomains")
    if domains is not None:
        if not isinstance(domains, list) or not domains:
            refuse("must not have an empty NSPrivacyTrackingDomains")
        for domain in domains:
            if not isinstance(domain, str) or not domain or any(c in domain for c in "/?#: "):
                refuse("needs plain host names in NSPrivacyTrackingDomains, without scheme, path or query")
    if manifest.get("NSPrivacyTracking") is True and not domains:
        refuse("needs NSPrivacyTrackingDomains when NSPrivacyTracking is true")
    if manifest.get("NSPrivacyTracking") is False and domains:
        refuse("must not list NSPrivacyTrackingDomains when NSPrivacyTracking is false")
    collected = manifest.get("NSPrivacyCollectedDataTypes", [])
    if not isinstance(collected, list):
        refuse("needs a list for NSPrivacyCollectedDataTypes")
    prefix = "NSPrivacyCollectedDataType"
    for entry in collected:
        if not (isinstance(entry, dict) and isinstance(entry.get(prefix), str)
                and isinstance(entry.get(prefix + "Linked"), bool)
                and isinstance(entry.get(prefix + "Tracking"), bool)
                and isinstance(entry.get(prefix + "Purposes"), list) and entry[prefix + "Purposes"]):
            refuse("needs the type, Linked, Tracking and Purposes for each collected data type")

try:
    host, app = map(load, sys.argv[1:])
    if "NSPrivacyTracking" in app and not isinstance(app["NSPrivacyTracking"], bool):
        sys.exit("error: --privacy-manifest needs a boolean for NSPrivacyTracking")
    check_tracking(app)
    merged = {}
    for manifest in (host, app):
        entries = manifest.get(types, [])
        if not isinstance(entries, list):
            raise ValueError
        for entry in entries:
            name, codes = entry[category], entry[reasons]
            if not isinstance(name, str) or not name or not isinstance(codes, list) or not codes:
                raise ValueError
            if name not in APPLE:
                refuse("has an API category that Apple doesn't define: %s" % name)
            for code in codes:
                if isinstance(code, str) and code and code not in APPLE[name]:
                    refuse("has reason %s, which Apple doesn't accept for %s" % (code, name))
            target = merged.setdefault(name, {category: name, reasons: []})
            for code in codes:
                if not isinstance(code, str) or not code:
                    raise ValueError
                if code not in target[reasons]:
                    target[reasons].append(code)
    app[types] = list(merged.values())
    sys.stdout.buffer.write(plistlib.dumps(app))
except (KeyError, TypeError, ValueError, plistlib.InvalidFileException):
    sys.exit("error: --privacy-manifest needs a plist with valid API categories and reason lists")
PY
}

# bk_check_resources <bundle> <executable> <resource...>: files and folders to copy next to the program. Prints, for each, where it
# really is and what it is called in the bundle, each with a NUL behind it. Compares names as the file system does: "Cafe" with a
# composed accent, with a decomposed one and in capitals are one file there, and it would take the place of the program.
bk_check_resources() {
    /usr/bin/python3 -I - "$@" <<'PY'
import fnmatch, os, stat, sys, unicodedata

bundle, executable, *resources = sys.argv[1:]
def fold(name):
    return unicodedata.normalize("NFD", unicodedata.normalize("NFD", name).casefold())
def refuse(why):
    sys.exit("error: " + why)
def within(path, folder):
    return path == folder or path.startswith(folder.rstrip("/") + "/")

out = os.path.realpath(os.path.dirname(os.path.abspath(bundle)))
own = {fold(n) for n in (executable, "Info.plist", "PrivacyInfo.xcprivacy", "Assets.car", "_CodeSignature",
                         "embedded.mobileprovision", "PkgInfo")}
seen = set()
for given in resources:
    if any(unicodedata.category(c) == "Cc" for c in given):
        refuse("the path of a resource can't have control characters")
    name = os.path.basename(given.rstrip("/"))
    if name in ("", ".", ".."):
        refuse("'%s' is no name for a resource in the bundle" % given)
    if not os.path.exists(given):
        refuse("there is no resource at " + given)
    key = fold(name)
    if key in own or fnmatch.fnmatchcase(key, "appicon*.png"):
        refuse("a resource can't be called '%s': the app's bundle has its own" % name)
    if key in seen:
        refuse("there are two resources called '%s'" % name)
    seen.add(key)

    # What a link points to is copied, not the link, so look where everything really is
    def look(path, above):
        real = os.path.realpath(path)
        if within(real, out) or within(out, real):
            refuse("the resource '%s' and the build's output are in each other. Keep them apart" % name)
        try:
            info = os.stat(real)
        except OSError:
            refuse("the resource '%s' has a link to nothing: %s" % (name, path))
        if stat.S_ISDIR(info.st_mode):
            if real in above:
                refuse("the resource '%s' has a link to a folder it is in: %s" % (name, path))
            for entry in sorted(os.listdir(real)):
                look(os.path.join(real, entry), above | {real})
        elif not stat.S_ISREG(info.st_mode):
            refuse("the resource '%s' has something other than files and folders: %s" % (name, path))
        return real
    sys.stdout.write(look(given, frozenset()) + "\0" + name + "\0")
PY
}

# bk_check_key_not_in <key file> <resource...>: the App Store Connect key must not go into the app, by any name, link or copy.
# The message says nothing about the key.
bk_check_key_not_in() {
    /usr/bin/python3 -I - "$@" <<'PY'
import os, stat, sys

key, *resources = sys.argv[1:]
refused = "error: the App Store Connect key is in a --resource. It would go to everyone who has the app"
try:
    secret = open(key, "rb").read()
    same = os.stat(key)
    seen = set()
    todo = list(resources)
    while todo:
        path = os.path.realpath(todo.pop())
        if path in seen or not os.path.exists(path):
            continue
        seen.add(path)
        info = os.stat(path)
        if stat.S_ISDIR(info.st_mode):
            todo += [os.path.join(path, e) for e in os.listdir(path)]
        elif (info.st_dev, info.st_ino) == (same.st_dev, same.st_ino):
            sys.exit(refused)
        elif stat.S_ISREG(info.st_mode) and secret and info.st_size == same.st_size:
            with open(path, "rb") as f:
                if f.read() == secret:
                    sys.exit(refused)
except OSError:
    sys.exit("error: could not check the resources for the App Store Connect key")
PY
}
