#!/usr/bin/env bash
# BloodKit Environment Doctor
# Checks Blood toolchain version, Xcode, Apple SDKs, Metal shader tools, iOS Simulators,
# device signing identities, and workspace layout — printing exact fixes for anything missing.
#
# Usage:
#   ./scripts/doctor.sh
set -euo pipefail

ORIG_PATH="$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
cd "$ROOT"

PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

if [[ -t 1 ]]; then
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RESET=$'\033[0m'
else
    C_GREEN=""; C_YELLOW=""; C_RED=""; C_BOLD=""; C_DIM=""; C_RESET=""
fi

ok()   { PASS_COUNT=$((PASS_COUNT + 1)); printf "  ${C_GREEN}✓${C_RESET} %s\n" "$1"; }
warn() { WARN_COUNT=$((WARN_COUNT + 1)); printf "  ${C_YELLOW}!${C_RESET} %s\n" "$1"; printf "    ${C_DIM}Fix:${C_RESET} %s\n" "$2"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf "  ${C_RED}✗${C_RESET} %s\n" "$1"; printf "    ${C_DIM}Fix:${C_RESET} %s\n" "$2"; }

printf "${C_BOLD}BloodKit Doctor${C_RESET}\n"
printf "${C_DIM}Workspace: %s${C_RESET}\n\n" "$ROOT"

# 1. Blood toolchain pin from workspace.blood (do not invent a pin if workspace.blood omits one)
PINNED=""
if [[ -f "$ROOT/workspace.blood" ]]; then
    PINNED="$(sed -n 's/^[[:space:]]*toolchain:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/workspace.blood" | head -n 1 || true)"
fi

printf "${C_BOLD}1. Blood Compiler${C_RESET}\n"
USER_BLOOD="$(PATH="$ORIG_PATH" command -v blood 2>/dev/null || true)"
BLOOD_BIN="$USER_BLOOD"
if [[ -z "$BLOOD_BIN" && -x "$HOME/.blood/bin/blood" ]]; then
    BLOOD_BIN="$HOME/.blood/bin/blood"
fi

if [[ -z "$BLOOD_BIN" ]]; then
    install="Blood"
    if [[ -n "$PINNED" ]]; then install="blood $PINNED"; fi
    fail "blood compiler not found in PATH or ~/.blood/bin" \
         "Install $install (https://github.com/anomalyco/blood/releases) and add 'export PATH=\"\$HOME/.blood/bin:\$PATH\"' to ~/.zshrc"
else
    if [[ -z "$USER_BLOOD" ]]; then
        warn "blood found at ${BLOOD_BIN}, but it is not on your shell PATH (commands like 'blood test' will fail)" \
             "Add 'export PATH=\"\$HOME/.blood/bin:\$PATH\"' to ~/.zshrc and restart your shell"
    fi

    # Never trigger an auto-download during doctor; require exit 0 and a '^blood <semver>' version line
    set +e
    BLOOD_VER_OUT="$(BLOOD_TOOLCHAIN_AUTO=0 "$BLOOD_BIN" --version 2>&1)"
    BLOOD_VER_RC=$?
    set -e
    BLOOD_VER="$(printf "%s\n" "$BLOOD_VER_OUT" | sed -nE 's/^blood[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n 1 || true)"

    if [[ "$BLOOD_VER_RC" -ne 0 || -z "$BLOOD_VER" ]]; then
        FIRST_ERR="$(printf "%s\n" "$BLOOD_VER_OUT" | head -n 1)"
        if [[ -n "$PINNED" ]]; then
            fail "blood failed to run pinned toolchain ${PINNED} (${FIRST_ERR})" \
                 "Install blood ${PINNED} (https://github.com/anomalyco/blood/releases/tag/v${PINNED}) or update toolchain in workspace.blood"
        else
            fail "blood --version failed (${FIRST_ERR})" \
                 "Run '${BLOOD_BIN} --version' to inspect your blood installation"
        fi
    elif [[ -n "$PINNED" ]]; then
        if [[ "$BLOOD_VER" == "$PINNED" ]]; then
            ok "blood ${BLOOD_VER} (${BLOOD_BIN}) matches workspace toolchain ${PINNED}"
        else
            fail "blood ${BLOOD_VER} found (${BLOOD_BIN}), but workspace.blood pins ${PINNED}" \
                 "Install blood ${PINNED} (https://github.com/anomalyco/blood/releases/tag/v${PINNED}) or update toolchain in workspace.blood"
        fi
    else
        ok "blood ${BLOOD_VER} (${BLOOD_BIN}) (no toolchain pinned in workspace.blood)"
    fi
fi

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$ORIG_PATH"

# 2. Xcode & Command Line Tools
printf "\n${C_BOLD}2. Xcode & Apple SDKs${C_RESET}\n"
XCODE_RUNS=0
XCODE_DIR="$(xcode-select -p 2>/dev/null || true)"
# DEVELOPER_DIR wins over xcode-select, and every tool in /usr/bin that comes with Xcode goes by it, python3 too.
XCODE_FIX="Run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    XCODE_FIX="Run: unset DEVELOPER_DIR, or point it to /Applications/Xcode.app/Contents/Developer"
fi
if [[ -z "$XCODE_DIR" ]]; then
    fail "Xcode developer directory not configured" \
         "Install Xcode from the Mac App Store, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
elif [[ "$XCODE_DIR" == *"CommandLineTools"* ]]; then
    fail "Only the Command Line Tools are selected (${XCODE_DIR}); full Xcode is required for iOS SDKs & Simulator" \
         "Install Xcode.app if it isn't there. ${XCODE_FIX}"
else
    XCODE_VER="$( (xcodebuild -version 2>/dev/null || true) | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
    if [[ -n "$XCODE_VER" ]]; then
        XCODE_RUNS=1
        ok "Xcode (${XCODE_VER}) at ${XCODE_DIR}"
    else
        fail "Xcode at ${XCODE_DIR} does not run${DEVELOPER_DIR:+ (DEVELOPER_DIR is set to it)}" "$XCODE_FIX"
    fi
fi

# Without a working Xcode these would only repeat the same news.
if [[ "$XCODE_RUNS" -eq 1 ]]; then
    if command -v xcodebuild >/dev/null 2>&1; then
        if xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
            ok "Xcode first-launch license & components accepted"
        else
            fail "Xcode first-launch setup incomplete" \
                 "Run: sudo xcodebuild -license accept && xcodebuild -runFirstLaunch"
        fi
    fi

    for sdk in macosx iphonesimulator iphoneos; do
        SDK_VER="$(xcrun --sdk "$sdk" --show-sdk-version 2>/dev/null || true)"
        if [[ -n "$SDK_VER" ]]; then
            ok "SDK ${sdk} ${SDK_VER}"
        else
            fail "SDK '${sdk}' not found" \
                 "Open Xcode -> Settings -> Components and install the ${sdk} platform SDK (or run: xcodebuild -downloadPlatform iOS)"
        fi
    done

    if xcrun --sdk macosx --find metal >/dev/null 2>&1 && xcrun --sdk macosx --find metallib >/dev/null 2>&1; then
        ok "Metal shader compiler (metal + metallib) available"
    else
        warn "Metal shader toolchain (metal/metallib) not found" \
             "Run: xcodebuild -downloadComponent MetalToolchain"
    fi
fi

# 3. iOS Simulator Runtimes & Devices
printf "\n${C_BOLD}3. iOS Simulators${C_RESET}\n"
if command -v xcrun >/dev/null 2>&1 && xcrun simctl list runtimes >/dev/null 2>&1; then
    IOS_RUNTIMES="$(xcrun simctl list runtimes available 2>/dev/null | grep -i '^iOS ' || true)"
    if [[ -n "$IOS_RUNTIMES" ]]; then
        RT_COUNT="$(printf "%s\n" "$IOS_RUNTIMES" | wc -l | tr -d ' ')"
        RT_FIRST="$(printf "%s\n" "$IOS_RUNTIMES" | tail -n 1 | sed 's/^[[:space:]]*//')"
        ok "${RT_COUNT} iOS Simulator runtime(s) installed (latest: ${RT_FIRST})"
    else
        fail "No iOS Simulator runtime installed" \
             "Run: xcodebuild -downloadPlatform iOS"
    fi

    # Report every booted iOS device, even when several share the same name.
    if DEVICES="$(xcrun simctl list devices available -j | /usr/bin/python3 -B -c '
import json, sys
sys.path.insert(0, sys.argv[1])
import dev_loop

def report(record, device):
    print(record, device["udid"], device["state"], device["name"], sep="\t")

try:
    devices = dev_loop.list_ios_simulators(json.load(sys.stdin))
except (ValueError, KeyError, TypeError, AttributeError):
    sys.exit(1)
phones = []
for booted, _, rank, device in devices:
    if booted:
        report("booted", device)
    if dev_loop.is_iphone(device):
        phones.append((rank, device))
if phones:
    report("iphone", dev_loop.highest_ranked_device(phones))
' "$SCRIPT_DIR")"; then
        AVAIL_UDID=""
        while IFS=$'\t' read -r record udid state name; do
            if [[ "$record" == booted ]]; then
                ok "Booted Simulator: $name ($udid)"
            elif [[ "$record" == iphone ]]; then
                AVAIL_UDID="$udid"
                AVAIL_STATE="$state"
                AVAIL_IPHONE="$name ($udid) ($state)"
            fi
        done <<< "$DEVICES"

        if [[ -z "$AVAIL_UDID" ]]; then
            fail "No available iPhone Simulator device found" \
                 "Run: xcrun simctl create 'iPhone 17' com.apple.CoreSimulator.SimDeviceType.iPhone-17"
        elif [[ "$AVAIL_STATE" != Booted ]]; then
            warn "No iPhone Simulator currently booted (available: ${AVAIL_IPHONE})" \
                 "Run: xcrun simctl boot ${AVAIL_UDID} && open -a Simulator"
        fi
    else
        warn "Cannot read iOS Simulator devices" "Run: xcrun simctl list devices available -j"
    fi
else
    fail "xcrun simctl unavailable" "$XCODE_FIX"
fi

# 4. Physical iOS Device Signing (optional for Mac + Simulator dev)
printf "\n${C_BOLD}4. Device Signing (optional for Mac & Simulator)${C_RESET}\n"
SIGN_IDS="$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Apple Development|iPhone Developer' || true)"
if [[ -n "$SIGN_IDS" ]]; then
    ID_COUNT="$(printf "%s\n" "$SIGN_IDS" | wc -l | tr -d ' ')"
    ID_FIRST="$(printf "%s\n" "$SIGN_IDS" | head -n 1 | sed 's/^[[:space:]]*//')"
    ok "${ID_COUNT} Apple Development signing identity(ies) found (${ID_FIRST})"
else
    warn "No Apple Development signing identity found (needed only to install on an iPhone or iPad, not for ad hoc builds or 'bk archive ios')" \
         "Open Xcode -> Settings -> Accounts, sign in with your Apple ID, click Manage Certificates -> '+' -> Apple Development, then sign a build with it: CODESIGN_IDENTITY='Apple Development' ./bin/bk build ios --device. The device also wants a provisioning profile for the app"
fi

if xcrun devicectl list devices >/dev/null 2>&1; then
    # Match whole words only so 'unavailable' never triggers a false positive
    DEV_LINE="$(xcrun devicectl list devices 2>/dev/null | grep -iv 'simulated' | grep -iE 'iPhone|iPad' | grep -iE '(^|[[:space:]])(connected|available|paired)($|[[:space:]])' | grep -ivE '(^|[[:space:]])unavailable($|[[:space:]])' | head -n 1 | sed 's/^[[:space:]]*//' || true)"
    if [[ -n "$DEV_LINE" ]]; then
        ok "Physical Apple device visible: ${DEV_LINE}"
    else
        ok "devicectl ready (no physical iPhone/iPad currently available)"
    fi
fi

# 5. Dev Loop Tooling & Workspace
printf "\n${C_BOLD}5. Dev Loop & Workspace${C_RESET}\n"
PY_VER="$(/usr/bin/python3 --version 2>/dev/null || true)"
if [[ -n "$PY_VER" ]]; then
    ok "${PY_VER} at /usr/bin/python3 (runs scripts/dev.sh)"
elif [[ -n "${DEVELOPER_DIR:-}" ]] && env -u DEVELOPER_DIR /usr/bin/python3 --version >/dev/null 2>&1; then
    fail "/usr/bin/python3 does not run with DEVELOPER_DIR set to ${DEVELOPER_DIR} (scripts/dev.sh needs it)" "$XCODE_FIX"
else
    fail "/usr/bin/python3 does not run (scripts/dev.sh needs it)" \
         "It comes with Xcode's tools. Run: xcode-select --install"
fi

if [[ -f "$ROOT/workspace.blood" ]]; then
    # BloodKit itself, a copy in vendor/, or a git submodule that has the package one level deeper
    KIT=""
    for d in bloodkit vendor/bloodkit vendor/bloodkit/bloodkit; do
        if [[ -f "$ROOT/$d/package.blood" ]]; then KIT="$d"; break; fi
    done
    if [[ -n "$KIT" ]]; then
        ok "workspace.blood and the BloodKit package (${KIT})"
    else
        fail "workspace.blood is there, but no BloodKit package in bloodkit/ or vendor/bloodkit/" \
             "For a submodule: git submodule update --init. For a new app: ./scripts/new-app.sh MyApp com.example.myapp ../my-app"
    fi
else
    warn "No workspace.blood in ${ROOT}" \
         "Run scripts/doctor.sh from your app directory or the BloodKit repository root"
fi

printf "\n${C_BOLD}Summary:${C_RESET} ${C_GREEN}%d passed${C_RESET}, ${C_YELLOW}%d warnings${C_RESET}, ${C_RED}%d failed${C_RESET}\n" \
    "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"

if [[ "$FAIL_COUNT" -gt 0 ]]; then
    exit 1
fi
exit 0
