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

# bk_check_layered_icon <file.icon>: Icon Composer saves a folder with an icon.json.
bk_check_layered_icon() {
    if [[ ! -d "$1" ]]; then echo "error: there is no icon file '$1'" >&2; return 1; fi
    if [[ ! -f "$1/icon.json" ]] || ! /usr/bin/python3 -I -c 'import json, sys; json.load(open(sys.argv[1]))' "$1/icon.json" 2>/dev/null; then
        echo "error: the icon '$1' has no readable icon.json. Save it with Icon Composer" >&2
        return 1
    fi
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
        echo "warning: the icon '$3' has an alpha channel, and the App Store may refuse it. Export it without transparency" >&2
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
try:
    host, app = map(load, sys.argv[1:])
    if "NSPrivacyTracking" in app and not isinstance(app["NSPrivacyTracking"], bool):
        sys.exit("error: --privacy-manifest needs a boolean for NSPrivacyTracking")
    merged = {}
    for manifest in (host, app):
        entries = manifest.get(types, [])
        if not isinstance(entries, list):
            raise ValueError
        for entry in entries:
            name, codes = entry[category], entry[reasons]
            if not isinstance(name, str) or not name or not isinstance(codes, list) or not codes:
                raise ValueError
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
