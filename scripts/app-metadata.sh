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
