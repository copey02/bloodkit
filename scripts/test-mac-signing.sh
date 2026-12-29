#!/bin/bash
# Which certificate signs a development build of a Mac app (bundle-app.sh, and build-mac.sh when only the binary changed):
# the one asked for, else the first valid Developer ID Application or Apple Development one, else none (ad hoc).
# The keychain is played by a script, so nothing is signed with a certificate of this Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(mktemp -d /tmp/bk_signing.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
unset CODESIGN_IDENTITY BK_SIGN_ADHOC
mkdir "$TMP/bin"
cat > "$TMP/bin/security" <<'EOF'
#!/bin/bash
[[ "$*" == "find-identity -v -p codesigning" ]] || exit 2
echo asked >> "$FAKE/asked"
cat "$FAKE/identities"
EOF
# An ad-hoc signature is real. One with a certificate is only written down.
cat > "$TMP/bin/codesign" <<'EOF'
#!/bin/bash
echo "$*" >> "$FAKE/calls"
case " $* " in *" --sign - "*) exec /usr/bin/codesign "$@" ;; esac
if [[ -e "$FAKE/locked" ]]; then echo "errSecInternalComponent" >&2; exit 1; fi
EOF
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH" FAKE="$TMP"

fail() { echo "FAIL  $1" >&2; cat "$TMP/calls" "$TMP/log" >&2; exit 1; }
# bundle <what> <the identity each codesign call must use, in order> [options of bundle-app.sh]
bundle() {
    local what="$1" want="$2" got; shift 2
    : > "$TMP/calls"; : > "$TMP/asked"
    "$ROOT/scripts/bundle-app.sh" "$@" /usr/bin/true SignTest dev.bloodkit.test.signing "$TMP/out" > "$TMP/log" 2>&1 || fail "$what: exit code"
    got="$(sed -E 's/.*--sign ([^ ]+).*/\1/' "$TMP/calls" | tr '\n' ' ')"
    [[ "$got" == "$want " ]] || fail "$what: signed with '$got', not '$want'"
    echo "ok    $what"
}

cat > "$TMP/identities" <<'EOF'
  1) 1111111111111111111111111111111111111111 "Apple Distribution: Example (TEAM123456)"
  2) 2222222222222222222222222222222222222222 "Apple Development: dev@example.com (ABCDE12345)"
  3) 3333333333333333333333333333333333333333 "Developer ID Application: Example (TEAM123456)"
     3 valid identities found
EOF
bundle "the first certificate for development" 2222222222222222222222222222222222222222
sed -i '' '/Apple Development/d' "$TMP/identities"
bundle "a Developer ID certificate" 3333333333333333333333333333333333333333
bundle "one that is asked for comes first" Mine --sign Mine
CODESIGN_IDENTITY=Theirs bundle "CODESIGN_IDENTITY" Theirs
BK_SIGN_ADHOC=1 bundle "BK_SIGN_ADHOC=1" -
[[ ! -s "$TMP/asked" ]] || fail "BK_SIGN_ADHOC=1 must leave the keychain alone"
/usr/bin/codesign --verify --strict "$TMP/out/SignTest.app" || fail "ad-hoc signature"

touch "$TMP/locked"
bundle "a certificate that can't sign gives way to ad hoc" "3333333333333333333333333333333333333333 -"
grep -q "signed ad hoc: errSecInternalComponent" "$TMP/log" || fail "no word of the certificate that can't sign"
/usr/bin/codesign --verify --strict "$TMP/out/SignTest.app" || fail "the signature after the certificate failed"
if "$ROOT/scripts/bundle-app.sh" --sign Mine /usr/bin/true SignTest dev.bloodkit.test.signing "$TMP/out" > "$TMP/log" 2>&1; then
    fail "a certificate that was asked for and can't sign must stop the build"
fi
echo "ok    a certificate that was asked for must work"
rm "$TMP/locked"
echo "     0 valid identities found" > "$TMP/identities"
bundle "no certificate: ad hoc" -

# build-mac.sh signs by itself when only the binary changed
grep -q 'bk_sign_mac_app "$OUT_ROOT' "$ROOT/scripts/build-mac.sh" || fail "build-mac.sh has a way of its own to sign"
if grep -n "codesign --" "$ROOT/scripts/build-mac.sh" "$ROOT/scripts/bundle-app.sh" > "$TMP/log"; then fail "codesign outside bk_sign_mac_app"; fi
echo MAC_SIGNING_PASS
