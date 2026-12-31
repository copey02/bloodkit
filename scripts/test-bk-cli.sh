#!/bin/bash
# Tests bin/bk with the bash that comes with macOS: help, mistakes, the checks of this repository, and a new app in
# /tmp that is tested, checked and built from inside. Opens no window. Takes about a minute.
#
# Usage: ./scripts/test-bk-cli.sh
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/scripts/lib-local-lock.sh"
bk_heavy_lock test-bk-cli.sh
TMP="$(mktemp -d /tmp/bk_cli_test.XXXXXX)"; TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"; bk_heavy_unlock' EXIT
export BLOOD_CACHE_DIR="$TMP/blood-cache"
APP="$TMP/my apps/field-notes"  # with a space, as people have them
COMMANDS="new dev inspect a11y act build run look audit archive api lint test check doctor shaders version verify warmup upgrade ship scorecard"

bk() { /bin/bash "$ROOT/bin/bk" "$@"; }

# expect <name> <exit code> <text in the output> <command...>
expect() {
    local name="$1" want="$2" text="$3" rc=0 log
    shift 3
    log="$(mktemp "$TMP/log.XXXXXX")"
    "$@" > "$log" 2>&1 || rc=$?
    if [[ "$rc" -ne "$want" || "$(cat "$log")" != *"$text"* ]]; then
        echo "FAIL  $name: exit code $rc, expected $want, with '$text' in:"
        cat "$log"
        return 1
    fi
    echo "ok    $name"
}

smaller() {  # smaller <name> <binary with --small> <default binary>
    local small default
    small="$(stat -f %z "$2")" default="$(stat -f %z "$3")"
    if [[ "$small" -ge $((default * 95 / 100)) ]]; then
        echo "FAIL  $1: --small made $small bytes, the default $default"
        return 1
    fi
    echo "ok    $1: --small is at least 5% smaller ($small < $default bytes)"
}

test_usage() {
    local c
    cd "$ROOT"
    for c in bin/bk scripts/build-ios.sh scripts/archive-ios.sh scripts/look-ios.sh scripts/look-mac.sh scripts/audit.sh scripts/test-bk-cli.sh; do /bin/bash -n "$ROOT/$c"; done
    PYTHONPYCACHEPREFIX="$TMP/pycache" python3 -m py_compile "$ROOT/scripts/dev_loop.py" "$ROOT/scripts/bk_app.py" \
        "$ROOT/scripts/bk_dev_ctl.py" "$ROOT/scripts/look_record.py" "$ROOT/scripts/bk_api.py" "$ROOT/scripts/bk_lint.py" "$ROOT/scripts/diagnostics.py"
    [[ -x "$ROOT/bin/bk" ]] || { echo "FAIL  bin/bk is not executable"; return 1; }
    expect "bk --help" 0 "Usage: bk <command>" bk --help
    expect "bk --help lists api and lint" 0 "bk api [show p.virtual_list]" bk --help
    expect "bk --help lists control commands" 0 "bk a11y | inspect | act" bk --help
    expect "bk --help lists lint" 0 "bk lint [DIR]" bk --help
    expect "bk --help lists --json" 0 "--json" bk --help
    expect "bk without a command" 2 "Usage: bk <command>" bk
    expect "act without a verb" 2 "say tap, type, scroll, click or drag after act" bk act
    for c in $COMMANDS; do
        expect "bk $c --help" 0 "bk $c" bk "$c" --help
        expect "bk help $c" 0 "bk $c" bk help "$c"
    done
    expect "unknown command" 2 "there is no command 'nope'" bk nope
    expect "help of an unknown command" 2 "there is no command 'nope'" bk help nope
    expect "new without arguments" 2 "got 0 argument(s)" bk new
    expect "new with two arguments" 2 "got 2 argument(s)" bk new App com.example.app
    expect "new accent help" 0 "--accent RRGGBB[,DARK_RRGGBB]" bk new --help
    expect "new audio help" 0 "--background-audio" bk new --help
    expect "lint suppression help" 0 "// bk-lint: allow <rule>" bk lint --help
    expect "new missing accent" 2 "--accent takes" bk new App com.example.app "$TMP/invalid" --accent
    for c in 12345 1234567 12345G 123456, 123456,ABC 123456,ABCDEF,123456 '#123456'; do
        expect "new invalid accent $c" 2 "--accent takes" bk new App com.example.app "$TMP/invalid" --accent "$c"
    done
    [[ ! -e "$TMP/invalid" ]] || { echo "FAIL  new: made a folder for an invalid accent"; return 1; }
    expect "dev for a wrong platform" 2 "'windows' is no platform" bk dev windows
    expect "build without a platform" 2 "say which platform" bk build
    expect "run for a wrong platform" 2 "'windows' is no platform" bk run windows
    expect "run ios help" 0 "--udid UDID" bk run ios --help
    expect "background audio help" 0 "--background-audio" bk --help
    expect "build-ios.sh help" 0 "--background-audio" "$ROOT/scripts/build-ios.sh" --help
    for c in build run dev; do
        expect "$c ios background audio help" 0 "--background-audio" bk "$c" ios --help
        expect "$c mac rejects background audio" 2 "--background-audio is only for ios" bk "$c" mac --background-audio
    done
    for c in framework resource; do
        expect "build ios $c help" 0 "--$c" bk build ios --help
        expect "archive $c help" 0 "--$c" bk archive ios --help
        expect "build mac rejects --$c" 2 "--$c is only for ios" bk build mac "--$c" x
        expect "--$c without a value" 2 "--$c requires a value" "$ROOT/scripts/build-ios.sh" "--$c"
        expect "archive: --$c without a value" 2 "--$c requires a value" "$ROOT/scripts/archive-ios.sh" "--$c"
    done
    for c in build run archive; do expect "$c small help" 0 "--small" bk "$c" --help; done
    for c in mac ios; do
        expect "build-$c.sh small help" 0 "--small" "$ROOT/scripts/build-$c.sh" --help
        expect "build $c rejects --small with --dev" 2 "--small is for release builds" env BLOOD=/usr/bin/false \
            /bin/bash "$ROOT/bin/bk" build "$c" --small --dev --out-dir "$TMP/small-dev"
    done
    [[ ! -e "$TMP/small-dev" ]] || { echo "FAIL  --small --dev started a build"; return 1; }
    expect "archive without a platform" 2 "only makes archives for ios" bk archive
    expect "archive for a wrong platform" 2 "only makes archives for ios" bk archive mac
    expect "archive help" 0 "--version X.Y" bk archive ios --help
    expect "archive is experimental" 0 "experimental" bk archive --help
    expect "archive contact warning" 0 "contact Apple" bk archive --help
    expect "archive provisioning warning" 0 "create or update certificates and profiles" bk archive --help
    expect "archive compliance default" 0 "defaults to false" bk archive --help
    expect "archive-ios.sh help" 0 "--icon FILE" "$ROOT/scripts/archive-ios.sh" --help
    expect "check with a wrong option" 2 "doesn't know '--nope'" bk check --nope
    expect "doctor with an argument" 2 "takes no arguments" bk doctor nope
    (cd "$TMP"; expect "test outside of a workspace" 1 "no workspace.blood" bk test)
    (cd "$TMP"; expect "version outside of a workspace" 0 "Blood, pinned:" bk version)
    local pkg="$TMP/flat app"
    mkdir "$pkg"
    echo 'namespace flat' > "$pkg/app.blood"
    expect "gen-entry missing src" 1 "gen-entry.sh requires app sources under $pkg/src/ even though blood allows other layouts" \
        "$ROOT/scripts/gen-entry.sh" "$pkg" flat Flat com.example.flat
    mkdir "$pkg/src"
    expect "gen-entry empty src" 1 "Move your .blood files there" \
        "$ROOT/scripts/gen-entry.sh" "$pkg" flat Flat com.example.flat
    ln -s "$ROOT/bin/bk" "$TMP/bk"
    (cd "$TMP"; expect "bk through a symlink" 0 "$ROOT/bloodkit" "$TMP/bk" version)
}

test_repo() {
    cd "$ROOT"
    expect "version" 0 "BloodKit:         $(git describe --always --dirty)" bk version
    expect "doctor" 0 "0 failed" bk doctor
    expect "api index" 0 "App=app" bk api
    expect "api show" 0 "pub fn " bk api show p.virtual_list r.on_tap fx.undo
    expect "lint --json examples" 0 '"schema_version": 1' bk lint --json --allow-warnings
    # Hands over to dev.sh, which wants to know the app
    expect "dev in the repository, mac by default" 1 "Name it with --app" bk dev
    expect "check --headless" 0 "bk check: all 18 passed." bk check --headless
    cd bloodkit/src
    expect "test from a folder further down" 0 "failed=0" bk test
}

test_app() {
    cd "$TMP"
    expect "new with options interleaved" 0 "Created BloodKit starter app" \
        bk new --background-audio Audio --accent aBcDeF com.example.audio audio
    expect "new accent persisted" 0 "aBcDeF" plutil -extract accent raw audio/bk.json
    expect "new background audio persisted" 0 "true" plutil -extract ios.background_audio raw audio/bk.json
    expect "new" 0 "Created BloodKit starter app" bk new "Field Notes" com.example.fieldnotes "my apps/field-notes"
    expect "new in a folder that is not empty" 1 "not empty" bk new "Field Notes" com.example.fieldnotes "my apps/field-notes"
    cd "$APP"
    local file rev version
    for file in LICENSE THIRD-PARTY-NOTICES.md VERSION; do
        [[ -s "vendor/bloodkit/$file" ]] || { echo "FAIL  app: missing or empty vendor/bloodkit/$file"; return 1; }
    done
    for file in scripts/bk_dev_ctl.py scripts/look_record.py scripts/bk_api.py scripts/bk_lint.py scripts/diagnostics.py docs/llms.txt \
        scripts/{bk_host_cache,bkd,sim_lanes,bk_vendor,bk_upgrade,bk_doctor,bk_warmup,bk_ship,grade_app}.py \
        scripts/bkclient.c scripts/lib-local-lock.sh .bk-vendor.sha256; do
        [[ -s "$file" ]] || { echo "FAIL  app: missing or empty $file"; return 1; }
    done
    rev="$(git -C "$ROOT" describe --always --dirty)"
    [[ "$(cat vendor/bloodkit/VERSION)" == "$rev" ]] || { echo "FAIL  app: expected BloodKit revision $rev"; return 1; }
    version="BloodKit:         $rev ($APP/vendor/bloodkit)"
    expect "app: inherits the SDK toolchain" 0 "Blood, pinned:    $("$ROOT/scripts/workspace-toolchain.sh")" bk version
    expect "app: version with the repository's bk" 0 "$version" bk version
    expect "app: doctor with the repository's bk" 0 "vendor/bloodkit" bk doctor

    # From here on the app's own copy, started as a person does
    local own="$APP/bin/bk"
    expect "app: version" 0 "$version" ./bin/bk version
    (cd "$TMP"; expect "app: version from outside" 0 "$version" "$own" version)
    git init -q
    git -c user.name=copey02 -c user.email=copey02@users.noreply.github.com -c commit.gpgsign=false \
        commit -q --allow-empty -m "Start Field Notes"
    expect "app: version in the app's own git repository" 0 "$version" ./bin/bk version
    # Older copies may have a multi-line stamp or none at all.
    printf 'v0.1.0\n(abc1234)\n' > vendor/bloodkit/VERSION
    expect "app: multi-line stamp" 0 "BloodKit:         v0.1.0 (abc1234) ($APP/vendor/bloodkit)" ./bin/bk version
    echo app-version-9.4.1 > VERSION
    printf '  \n\t\n' > vendor/bloodkit/VERSION
    expect "app: ignore app version with blank stamp" 0 "no git revision ($APP/vendor/bloodkit)" ./bin/bk version
    rm vendor/bloodkit/VERSION
    expect "app: ignore app version without a stamp" 0 "no git revision ($APP/vendor/bloodkit)" ./bin/bk version
    expect "app: doctor" 0 "vendor/bloodkit" ./bin/bk doctor
    expect "app: dev --help" 0 "Usage: bk dev" ./bin/bk dev --help
    expect "app: new without arguments" 1 "made from the BloodKit repository" ./bin/bk new
    expect "app: new" 1 "made from the BloodKit repository" ./bin/bk new Other com.example.other "$TMP/other"
    [[ ! -e "$TMP/other" ]] || { echo "FAIL  app: new made a folder"; return 1; }
    expect "app: check --mac" 1 "only in the BloodKit repository" ./bin/bk check --mac
    expect "app: check --ios" 1 "only in the BloodKit repository" ./bin/bk check --ios
    expect "app: api" 0 "App=app" ./bin/bk api
    expect "app: lint --json" 0 '"schema_version": 1' ./bin/bk lint --json
    expect "app: test" 0 "failed=0" ./bin/bk test
    # Exercise multiple windows and a Duo fold without shipping the larger fixtures in every new app.
    cp "$ROOT/scripts/starter/field_notes_tests.blood" field_notes/src/
    expect "app: shared state and compact navigation" 0 "failed=0" ./bin/bk test
    rm field_notes/src/field_notes_tests.blood
    expect "app: check" 0 "bk check: all 6 passed." ./bin/bk check

    # Its name and bundle id come from its bk.json. From a folder further down, with the output where it was asked for.
    cd field_notes/src
    expect "app: build mac with an inherited deployment target" 0 "Bundling Field Notes.app" \
        env MACOSX_DEPLOYMENT_TARGET=26.0 "$own" build mac --out-dir ../../out --accent 8B3DFF
    local contents="$APP/out/Field Notes.app/Contents" minimum minos
    expect "app: bundle id" 0 com.example.fieldnotes \
        plutil -extract CFBundleIdentifier raw "$contents/Info.plist"
    minimum="$(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist")"
    minos="$(xcrun vtool -show-build "$contents/MacOS/Field Notes" | awk '$1 == "minos" { print $2 }')"
    if [[ "$minimum" != 15.0 || "$minos" != "$minimum" ]]; then
        echo "FAIL  app: expected macOS 15.0, got LSMinimumSystemVersion=$minimum and minos=$minos"
        return 1
    fi
    echo "ok    app: macOS minimum matches the executable ($minos)"
    cd "$APP"
    expect "app: build mac --small" 0 "Bundling Field Notes.app" ./bin/bk build mac --small --out-dir out-small
    smaller "app: Mac" "out-small/Field Notes.app/Contents/MacOS/Field Notes" "$contents/MacOS/Field Notes"
    local scenes="UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes"
    # A shader source with a newer date must not make a build write the libraries again
    local before libs
    libs=(vendor/bloodkit/mac/shaders.metallib vendor/bloodkit/ios/shaders_ios.metallib vendor/bloodkit/ios/shaders_iossim.metallib)
    touch -t 203001010000 vendor/bloodkit/shaders/liquid_glass.metal
    before="$(stat -f '%Fm %z' "${libs[@]}")"
    expect "app: build ios" 0 "Built sim bundle" ./bin/bk build ios --background-audio --accent 8B3DFF
    expect "app: simulator background audio" 0 '["audio"]' \
        plutil -extract UIBackgroundModes json -o - "build/ios-sim/Field Notes.app/Info.plist"
    expect "app: single scene on simulator" 0 false \
        plutil -extract "$scenes" raw -expect bool "build/ios-sim/Field Notes.app/Info.plist"
    expect "app: build ios --small" 0 "Built sim bundle" ./bin/bk build ios --small --out-dir out-small
    smaller "app: iOS simulator" "out-small/ios-sim/Field Notes.app/Field Notes" "build/ios-sim/Field Notes.app/Field Notes"
    expect "app: build ios --device" 0 "Built device bundle" ./bin/bk build ios --device --accent 8B3DFF
    [[ "$(stat -f '%Fm %z' "${libs[@]}")" == "$before" ]] || { echo "FAIL  app: an iOS build wrote the shader libraries"; return 1; }
    echo "ok    app: iOS builds leave the shader libraries alone"
    expect "app: no device background modes by default" 1 "UIBackgroundModes" \
        plutil -extract UIBackgroundModes raw "build/ios-device/Field Notes.app/Info.plist"
    expect "app: single scene on device" 0 false \
        plutil -extract "$scenes" raw -expect bool "build/ios-device/Field Notes.app/Info.plist"
    # The bundle, the executable and the accent colour's asset catalogue must agree on the oldest iOS
    local out bundle catalogue
    for out in ios-sim ios-device; do
        bundle="build/$out/Field Notes.app"
        minimum="$(plutil -extract MinimumOSVersion raw "$bundle/Info.plist" 2>/dev/null)" || minimum=missing
        minos="$(xcrun vtool -show-build "$bundle/Field Notes" | awk '$1 == "minos" { print $2 }')"
        catalogue="$(xcrun assetutil -I "$bundle/Assets.car" | plutil -extract 0.PlatformVersion raw -)"
        if [[ "$minimum" != 17.4 || "$minos" != "$minimum" || "$catalogue" != "$minimum" ]]; then
            echo "FAIL  app: expected iOS 17.4 in $out, got MinimumOSVersion=$minimum, minos=$minos and Assets.car=$catalogue"
            return 1
        fi
        echo "ok    app: iOS minimum matches the executable and accent colour, $out ($minos)"
    done

    # A submodule puts the package one folder deeper. Rebuild its missing shaders in place.
    mv vendor/bloodkit vendor/kit
    mkdir vendor/bloodkit
    mv vendor/kit vendor/bloodkit/bloodkit
    sed -i '' 's|"vendor/bloodkit"|"vendor/bloodkit/bloodkit"|' workspace.blood
    local kit="$APP/vendor/bloodkit/bloodkit"
    echo 0.1.1 > vendor/bloodkit/VERSION
    expect "submodule: stamp beside package" 0 "BloodKit:         0.1.1 ($kit)" ./bin/bk version
    rm "$kit/mac/shaders.metallib"
    expect "submodule: shaders" 0 "Compiled $kit/mac/shaders.metallib" ./bin/bk shaders
    expect "submodule: standalone compiler" 0 "Compiled $kit/mac/shaders.metallib" ./scripts/compile-metallib.sh
    expect "submodule: missing override" 1 "not found under $APP/custom kit" \
        ./scripts/compile-metallib.sh --bloodkit-dir "$APP/custom kit"
    rm "$kit/ios/shaders_iossim.metallib"
    expect "submodule: iOS rebuild" 0 "Compiled $kit/ios/shaders_iossim.metallib" \
        ./scripts/build-ios.sh --app field_notes --name "Field Notes" --bundle-id com.example.fieldnotes
    expect "explicit package uses its own name on iOS" 0 "Field Notes" \
        plutil -extract CFBundleDisplayName raw "build/ios-sim/Field Notes.app/Info.plist"
}

test_app_names() {
    cd "$TMP"
    local word dest
    for word in Build Bloodkit Vendor Std Test Region Recur; do
        dest="$TMP/names/$word"
        bk new "$word" com.example.app "$dest" >/dev/null
        [[ -s "$dest/app_$(echo "$word" | tr '[:upper:]' '[:lower:]')/src/state.blood" ]] || return 1
    done
    echo "ok    package names avoid the output, dependencies and keywords"
    expect "app name with a slash" 1 "app name" bk new "One/Two" com.example.app "$TMP/rejected"
    expect "invalid bundle ID" 1 "bundle ID" bk new App 'com.example.bad id' "$TMP/rejected"
    [[ ! -e "$TMP/rejected" ]] || return 1

    local name='Sam'"'"'s "R&D" <Café 日> ${total} \Notes __PKG_NAME__'
    bk new "$name" com.example.quoted "$TMP/quoted" >/dev/null
    cd "$TMP/quoted"
    local pkg=sam_s_r_d_caf_total_notes_pkg_name
    printf 'namespace %s\ntest "exact name" { assert(APP_TITLE == r#"%s"#) }\n' "$pkg" "$name" > "$pkg/src/title_test.blood"
    expect "literal product name in Blood" 0 "failed=0" ./bin/bk test "$pkg"
    expect "quoted Mac build" 0 "ok: bundled" ./bin/bk build mac --dev-release
    expect "quoted Mac name" 0 "$name" plutil -extract CFBundleName raw "build/$name.app/Contents/Info.plist"
    expect "quoted iOS build" 0 "Built sim bundle" ./bin/bk build ios --dev-release
    local plist="build/ios-sim/$name.app/Info.plist"
    expect "quoted iOS name" 0 "$name" plutil -extract CFBundleDisplayName raw "$plist"
    expect "quoted Face ID description" 0 "Authenticate with Face ID in $name." plutil -extract NSFaceIDUsageDescription raw "$plist"
    codesign --verify --strict "build/$name.app"
    codesign --verify --strict "build/ios-sim/$name.app"

    # A case-only rename can hit the same cached bundle. Keep the iOS display name fixed.
    local renamed="${name/Sam/SAM}"
    expect "rename Mac app" 0 "ok: bundled" ./bin/bk build mac --dev-release --name "$renamed"
    expect "new Mac name" 0 "$renamed" plutil -extract CFBundleName raw "build/$renamed.app/Contents/Info.plist"
    expect "rename iOS app" 0 "Built sim bundle" ./bin/bk build ios --dev-release --name "$renamed" --display-name "$name"
    expect "new iOS name" 0 "$renamed" plutil -extract CFBundleName raw "build/ios-sim/$renamed.app/Info.plist"
    codesign --verify --strict "build/$renamed.app"
    codesign --verify --strict "build/ios-sim/$renamed.app"
}

# The names that packages in a workspace can have, which the private copy of an app takes over.
test_package_names() {
    local app="$TMP/packages" name
    export PATH="$HOME/.blood/bin:$PATH"
    "$ROOT/scripts/new-app.sh" Packages com.example.packages "$app" > /dev/null
    cd "$app"
    mkdir -p extra/src
    sed -i '' 's|members: \["|members: ["extra", "|' workspace.blood
    copy() { python3 "$ROOT/scripts/bk_app.py" copy "$app" ios "$app/vendor/bloodkit"; }
    package() {  # package <name>
        printf 'Package {\n    name: "%s"\n}\n' "$1" > extra/package.blood
    }
    for name in shots packages.shots packages.shots.wide_2; do
        package "$name"
        printf 'namespace %s\n\npub fn seven() -> u64 { 7u64 }\n' "$name" > extra/src/seven.blood
        expect "package $name: copy" 0 "build/.local/ios" copy
        (cd build/.local/ios && expect "package $name: Blood takes the copy" 0 "ok: check" blood check)
    done
    for name in .. . .shots shots. packages..shots packages/shots ../shots "two words" 2shots packages.2shots -shots; do
        package "$name"
        expect "package '$name'" 1 "extra/package.blood: '$name' is no name for a package" copy
    done
}

# The check finds what is wrong with an app's BloodKit.
test_broken_app() {
    local kit="$TMP/broken/vendor/bloodkit"
    "$ROOT/scripts/new-app.sh" Broken com.example.broken "$TMP/broken" > /dev/null
    cd "$TMP/broken"
    # The shaders as they come pass with any date and any Metal compiler
    touch -t 203001010000 "$kit/shaders/liquid_glass.metal"
    expect "app: check with a newer date" 0 "PASS  compiled shaders" bk check
    # A source or a library that is different doesn't, however old it looks
    local compile=./scripts/compile-metallib.sh
    cp "$kit/ios/shaders_ios.metallib" other.metallib
    echo >> "$kit/ios/shaders_ios.metallib"
    expect "app: another library" 1 "  ios/shaders_ios.metallib" "$compile" --check
    mv other.metallib "$kit/ios/shaders_ios.metallib"
    expect "app: the library as it was" 0 "" "$compile" --check
    expect "app: relative folder with CDPATH" 0 "" env CDPATH=. "$compile" --check --bloodkit-dir vendor/bloodkit
    cp "$kit/shaders/compiled.sha256" record
    echo '<<<<<<< HEAD' >> "$kit/shaders/compiled.sha256"
    expect "app: a record with a merge conflict" 1 "  shaders/compiled.sha256
Run './bin/bk shaders'" "$compile" --check
    rm "$kit/shaders/compiled.sha256"
    expect "app: no record" 1 "compiled.sha256 is missing or empty." "$compile" --check
    mv record "$kit/shaders/compiled.sha256"
    echo '// another comment' >> "$kit/shaders/liquid_glass.metal"
    touch -t 200001010000 "$kit/shaders/liquid_glass.metal"
    expect "app: another source with an older date" 1 "  shaders/liquid_glass.metal" "$compile" --check
    ./bin/bk shaders > /dev/null
    expect "app: shaders compiled again" 0 "" "$compile" --check
    # Without the iOS SDKs the iOS libraries stay as they were, and may not pass for new ones
    echo '// one more' >> "$kit/shaders/liquid_glass.metal"
    mkdir no-ios
    printf '#!/bin/bash\ncase "$*" in *--show-sdk-path*) exit 1 ;; esac\nexec /usr/bin/xcrun "$@"\n' > no-ios/xcrun
    chmod +x no-ios/xcrun
    local no_ios_path="$PWD/no-ios:$PATH"
    expect "app: CI requires the iOS SDKs" 1 "Error: iphoneos SDK not found" \
        env CI=true PATH="$no_ios_path" ./bin/bk shaders
    expect "app: shaders without the iOS SDKs" 0 "compiled.sha256 not updated" \
        env -u CI PATH="$no_ios_path" ./bin/bk shaders
    expect "app: old iOS libraries" 1 "  shaders/liquid_glass.metal" "$compile" --check
    ./bin/bk shaders > /dev/null
    echo 'fragment float4 bk_cli_test() { return float4(1); }' >> "$kit/shaders/liquid_glass.metal"
    echo 'int bk_cli_test(void) { int unused; return 0; }' >> "$kit/mac/bloodkit_net.m"
    expect "app: check with other shaders and a warning in C" 1 "bk check: 2 passed. Failed:
  native code, macosx
  native code, iphonesimulator
  native code, iphoneos
  compiled shaders" bk check
}

# The repository's shaders come from one Metal compiler, and an app's from any. With an xcrun that compiles nothing.
test_metal_version() {
    local repo="$TMP/metal" kit="$TMP/metal/bloodkit" compile=./scripts/compile-metallib.sh
    mkdir -p "$repo/scripts" "$repo/tools" "$kit/"{shaders,mac,ios}
    cd "$repo"
    cp "$ROOT/scripts/compile-metallib.sh" scripts/
    touch scripts/new-app.sh
    echo source > bloodkit/shaders/liquid_glass.metal
    echo 1.2.3 > bloodkit/shaders/metal-version.txt
    cat > tools/xcrun <<'EOF'
#!/bin/bash
case "$*" in
    "metal --version") echo "Apple metal version 9.8 (metalfe-$FAKE_METAL)" ;;
    *--show-sdk-path*) [[ -z "${NO_IOS:-}" ]] ;;
    *) echo "made by $FAKE_METAL" > "${!#}" ;;
esac
EOF
    chmod +x tools/xcrun
    export PATH="$repo/tools:$PATH" FAKE_METAL=1.2.3
    expect "repository: shaders with the recorded compiler" 0 "Compiled" "$compile"
    export FAKE_METAL=9.8.7
    expect "repository: --check with another compiler" 0 "" "$compile" --check
    expect "repository: shaders with another compiler" 1 "has Metal compiler 9.8.7, but CI and the committed shaders use 1.2.3" "$compile"
    expect "repository: how to upgrade" 1 "BK_UPDATE_METAL_VERSION=1 ./bin/bk shaders" "$compile"
    expect "repository: it wrote nothing" 0 "made by 1.2.3" cat bloodkit/mac/shaders.metallib
    expect "repository: upgrade without the iOS SDKs" 0 "not updated" env -u CI NO_IOS=1 BK_UPDATE_METAL_VERSION=1 "$compile"
    expect "repository: that is no upgrade" 0 1.2.3 cat bloodkit/shaders/metal-version.txt
    expect "repository: upgrade" 0 "Compiled" env BK_UPDATE_METAL_VERSION=1 "$compile"
    expect "repository: upgrade is recorded" 0 9.8.7 cat bloodkit/shaders/metal-version.txt
    expect "repository: --check after the upgrade" 0 "" "$compile" --check
    : > bloodkit/shaders/metal-version.txt
    expect "repository: --check with an empty version" 1 "must hold the version of the Metal compiler" "$compile" --check
    rm bloodkit/shaders/metal-version.txt
    expect "repository: --check without a version" 1 "must hold the version of the Metal compiler" "$compile" --check
    expect "repository: shaders without a version" 1 "use an unknown one" "$compile"
    rm scripts/new-app.sh
    expect "app: --check of an older BloodKit" 0 "" "$compile" --check
    echo 1.2.3 > bloodkit/shaders/metal-version.txt
    expect "app: shaders with another compiler" 0 "Warning: BloodKit's shaders were compiled by Metal 1.2.3, and this Mac has 9.8.7" "$compile"
}

# What each command hands over, with scripts that only print it, so nothing starts.
test_arguments() {
    local f app="$TMP/args-app" repo="$TMP/args-repo"
    local mac_hosts=(test-storage-host.sh test-clipboard.sh test-keychain-and-url.sh test-notify-cancel.sh test-net-download.sh test-picture-watch-budget.sh test-picture-cancel-race.sh test-audio-host.sh test-event-ring-pressure.sh
        test-control-events.sh test-panel-photo-lifecycle.sh test-undo-lifetime.sh)
    local ios_hosts=(test-ios-bg-audio-tick.sh test-ios-dynamic-tabs-catalyst.sh test-now-playing.sh)
    "$ROOT/scripts/new-app.sh" "Args App" com.example.args "$app" > /dev/null
    mkdir -p "$repo/bloodkit" "$repo/scripts"
    cp "$ROOT/workspace.blood" "$repo/"
    touch "$repo/bloodkit/package.blood"
    for f in new-app.sh compile-metallib.sh build-mac.sh build-ios.sh test-mac-one.sh test-mac-rest-memory.sh \
        test-mac-media-and-controls.sh \
        test-event-dispatch.py test-privacy-apis.py test-text-wrapping.sh test-worker.sh test-player.sh test-together.sh test-ios-build-cache.sh \
        test-ios-host-catalyst.sh test-ios-tiled-jumps.sh test-ios-form-look.sh test-iphone-row-polish.sh \
        test-dev-host-dirfd.sh "${mac_hosts[@]}" "${ios_hosts[@]}"; do
        print_arguments "$repo/scripts/$f"
    done
    for f in dev.sh build-mac.sh build-ios.sh look-ios.sh archive-ios.sh compile-metallib.sh; do print_arguments "$app/scripts/$f"; done

    cd "$app"
    expect "dev is mac by default" 0 "dev.sh [mac] [--once]" bk dev --once
    expect "dev ios" 0 "dev.sh [ios] [--udid] [X Y]" bk dev ios --udid "X Y"
    expect "dev ios background audio" 0 "dev.sh [ios] [--background-audio]" bk dev ios --background-audio
    expect "run ios background audio" 0 "[--run] [--background-audio]" bk run ios --background-audio
    # Exercise the dev loop twice with the argument-printing builder and no simulator.
    TMP="$TMP" /usr/bin/python3 -B - ios --background-audio <<'PY'
import contextlib, io, os, shutil, subprocess, sys, tempfile
from unittest.mock import patch
sys.path.insert(0, "scripts")
import dev_loop

def contents(top):
    return sorted((at, dirs, [(f, dev_loop.read(os.path.join(at, f))) for f in files]) for at, dirs, files in os.walk(top))

def rebuild(loop):
    for _ in range(2):
        assert loop.make(loop.look())
        assert "[--background-audio]" in dev_loop.read(loop.dir + "/build.log")
    # A folder of the loop that becomes a link between two saves leads nowhere: nothing outside is read, written or deleted.
    outside = tempfile.mkdtemp(dir=os.environ["TMP"])
    names = ("ready", "error.txt", "state.json", "build.pid", "build.log", "app.log", "lock")
    for path in ("mine", "copy/mine", "copy/args_app/src/mine.blood") + names + tuple("state/" + n for n in names):
        os.makedirs(os.path.dirname(os.path.join(outside, path)), exist_ok=True)
        with open(os.path.join(outside, path), "w") as f:
            f.write("mine")
    before = contents(outside)
    build = os.path.join(dev_loop.ROOT, "build")
    folders = (loop.copy, loop.state, loop.dir, os.path.dirname(loop.dir), build)
    @contextlib.contextmanager
    def swapped(folder):
        os.rename(folder, folder + ".aside")
        os.symlink(outside, folder)
        yield
        assert contents(outside) == before, folder
        os.remove(folder)
        os.rename(folder + ".aside", folder)
    for folder in folders:
        os.rename(folder, folder + ".aside")
        os.symlink(outside, folder)
        assert loop.make(loop.look()) is False
        try:
            loop.workspace.update_copy(loop.look(), loop.copy, {})
            assert folder == loop.state
        except dev_loop.Stop as stop:
            assert folder + " is a link" in str(stop), stop
        assert contents(outside) == before, folder
        os.remove(folder)
        os.rename(folder + ".aside", folder)
        assert loop.make(loop.look())
    # It becomes one during the build
    real = loop.run_build
    def swap():
        result = real()
        os.rename(loop.state, loop.state + ".aside")
        os.symlink(outside, loop.state)
        return result
    with patch.object(loop, "run_build", swap):
        assert loop.make(loop.look()) is False
    assert contents(outside) == before
    os.remove(loop.state)
    os.rename(loop.state + ".aside", loop.state)
    # When a build ends: its number and its log are those in the loop's own folder
    real_write = dev_loop.Folder.write
    for folder in folders:
        with swapped(folder):  # undone, and done again when the build ends
            os.remove(folder)
            os.rename(folder + ".aside", folder)
            def swap_when_done(self, name, text):
                real_write(self, name, text)
                if name == "build.pid":
                    loop.build.wait()  # done, but the loop hasn't seen it yet
                    os.rename(folder, folder + ".aside")
                    os.symlink(outside, folder)
            with patch.object(dev_loop.Folder, "write", swap_when_done):
                ok, out = loop.run_build()
            assert "mine" not in out and "[--background-audio]" in out, out
            assert os.path.islink(folder)
        assert not os.path.exists(loop.dir + "/build.pid")
    # What the app prints, and the end of the loop with a build that still runs
    for folder in folders + (os.path.join(loop.dir, "app.log"),):
        loop.app, loop.log_read = loop.device, 0
        loop.build = subprocess.Popen(["/bin/sleep", "60"], start_new_session=True)
        with loop.files.open("app.log", "wb") as f:
            f.write(b"from the app")
        loop.files.write("build.pid", "1")
        loop.state_files.write("error.txt", "a mistake")
        link = os.path.join(outside, "app.log") if folder.endswith("app.log") else outside
        os.rename(folder, folder + ".aside")
        os.symlink(link, folder)
        with contextlib.redirect_stdout(io.StringIO()) as printed:
            assert loop.watch_app()
        assert "mine" not in printed.getvalue(), folder
        assert folder.endswith("app.log") or printed.getvalue() == "from the app", folder
        loop.close()
        assert loop.build.poll() is not None or loop.build.wait(5) is not None
        assert contents(outside) == before, folder
        os.remove(folder)
        os.rename(folder + ".aside", folder)
        assert not os.path.exists(loop.dir + "/build.pid") and not os.path.exists(loop.state + "/error.txt"), folder
        loop.build = loop.app = None
    # A copy that was thrown away is made again, whatever was copied before
    shutil.rmtree(loop.copy)
    assert loop.make(loop.look())
    assert os.path.isfile(os.path.join(loop.copy, "args_app", "src", "state.blood"))
    # Left as it is for the end of main()
    os.rename(loop.dir, loop.dir + ".aside")
    os.symlink(outside, loop.dir)
    ended.append(lambda: contents(outside) == before)
    return 0

ended = []
with patch.object(dev_loop, "SimulatorApp") as device, patch.object(dev_loop.Loop, "wait_for_frame", return_value=True), \
     patch.object(dev_loop.Loop, "run", rebuild):
    device.return_value.where = "in the test fixture"
    device.return_value.ended.return_value = None
    assert dev_loop.main() == 0 and ended[0]()
PY
    echo "ok    dev loop forwards background audio on first build and rebuild"
    echo "ok    dev loop leaves what is outside alone when its folders become links, between saves, during a build and at its end"
    expect "shaders" 0 "compile-metallib.sh [--bloodkit-dir] [$app/vendor/bloodkit]" bk shaders
    expect "app: run mac" 0 "[--app] [$app/args_app] [--name] [Args App] [--bundle-id] [com.example.args] [--run] [--accent] [8B3DFF]" \
        bk run mac --accent 8B3DFF
    expect "app: run ios" 0 "[--name] [Args App] [--bundle-id] [com.example.args] [--run]" bk run ios
    expect "app: run ios --device doesn't start it" 0 "built, but not started" bk run ios --device
    expect "app: build mac doesn't start it" 0 "[com.example.args] [--out-dir] [o p]" bk build mac --out-dir "o p"
    expect "app: Mac name looks like an iOS flag" 0 "[--name] [--background-audio]" bk build mac --name '--background-audio'
    expect "app: iOS name preserves launch" 0 "[--run] [--name] [--device]" bk run ios --name '--device'
    expect "app: display name preserves defaults" 0 "[com.example.args] [--display-name] [--app]" bk build ios --display-name '--app'
    expect "app: archive ios" 0 \
        "archive-ios.sh [--bloodkit-dir] [$app/vendor/bloodkit] [--app] [$app/args_app] [--name] [Args App] [--bundle-id] [com.example.args] [--version] [1.2]" \
        bk archive ios --version 1.2
    expect "app: look ios keeps the app" 0 \
        "look-ios.sh [--bloodkit-dir] [$app/vendor/bloodkit] [--app] [$app/args_app] [--name] [Args App] [--bundle-id] [com.example.args] [--scene] [--app]" \
        bk look ios --scene --app
    expect "app: preview" 1 "which only its repository has" bk preview header
    expect "app: look ios with values like options keeps the app" 0 \
        "[--bundle-id] [com.example.args] [--framework] [--app] [--resource] [--entry] [--entitlements] [--app] [--out-dir] [--entry]" \
        bk look ios --framework --app --resource --entry --entitlements --app --out-dir --entry
    expect "app: versions and entitlements keep the app" 0 "[com.example.args] [--version] [2.0] [--build] [7] [--entitlements] [--app]" \
        bk build ios --version 2.0 --build 7 --entitlements --app
    expect "app: small Mac build" 0 "[com.example.args] [--small]" bk build mac --small
    expect "app: small Mac run" 0 "[--run] [--small]" bk run mac --small
    expect "app: small iOS device build" 0 "[com.example.args] [--device] [--small]" bk build ios --device --small
    expect "app: small iOS run" 0 "[--run] [--small]" bk run ios --small
    expect "app: small archive" 0 "[com.example.args] [--small]" bk archive ios --small
    expect "app: another app" 0 "build-mac.sh [--app] [other] [--name] [Other]" bk build mac --app other --name Other
    cd "$repo"
    printf '\n  0.1.0  \r\n\r\n' > VERSION
    mkdir -p vendor/bloodkit
    echo stale > vendor/bloodkit/VERSION
    expect "unpacked source version" 0 "BloodKit:         0.1.0 ($repo/bloodkit)" bk version
    git init -q
    expect "source version before first commit" 0 "BloodKit:         0.1.0 ($repo/bloodkit)" bk version
    expect "repository: run mac" 0 \
        "build-mac.sh [--app] [$repo/examples/rows100k] [--name] [Rows100k] [--bundle-id] [dev.bloodkit.rows100k] [--run]" bk run mac
    expect "repository: run ios" 0 \
        "[--app] [$repo/examples/rows100k] [--name] [Rows100k] [--bundle-id] [dev.bloodkit.rows100k] [--display-name] [100k Rows] [--run]" \
        bk run ios
    expect "repository: another app" 0 "build-mac.sh [--app] [other] [--name] [Other]" bk build mac --app other --name Other
    # Stub the Mac player's screenshot helper and the headless checks for --all.
    export HOME="$repo"
    mkdir -p .blood/bin bloodkit/mac bloodkit/ios
    for f in cua-driver blood xcrun; do print_arguments ".blood/bin/$f"; done
    for f in mac/shaders.metallib ios/shaders_ios.metallib ios/shaders_iossim.metallib; do echo stub > "bloodkit/$f"; done
    for f in examples/log examples/player examples/plants examples/records; do
        expect "repository: check $f" 0 "blood [check] [--all-errors] [$f]" bk check --headless
        expect "repository: test $f" 0 "blood [test] [$f]" bk check --headless
    done
    expect "repository: event dispatch" 0 "PASS  test-event-dispatch.py" bk check --headless
    expect "repository: privacy APIs" 0 "PASS  test-privacy-apis.py" bk check --headless
    expect "repository: text wrapping" 0 "PASS  test-text-wrapping.sh" bk check --headless
    expect "repository: dev host" 0 "PASS  test-dev-host-dirfd.sh" bk check --headless
    expect "repository: check --mac" 0 "bk check: all 18 passed." bk check --mac
    expect "repository: Mac rest memory" 0 "PASS  test-mac-rest-memory.sh" bk check --mac
    for f in "${mac_hosts[@]}"; do expect "repository: Mac $f" 0 "PASS  $f" bk check --mac; done
    expect "repository: check --ios" 0 "test-ios-tiled-jumps.sh [--mac] [--pages]" bk check --ios
    expect "repository: check --ios count" 0 "bk check: all 13 passed." bk check --ios
    expect "repository: iOS build cache" 0 "PASS  test-ios-build-cache.sh" bk check --ios
    for f in "${ios_hosts[@]}"; do expect "repository: Catalyst $f" 0 "PASS  $f" bk check --ios; done
    for f in test-worker.sh test-player.sh test-together.sh; do
        expect "repository: Mac $f" 0 $'\n'"$f"$'\n' bk check --mac
        expect "repository: Catalyst $f" 0 "$f [--ios]" bk check --ios
    done
    expect "repository: check --all" 0 "bk check: all 49 passed." bk check --all
    echo 'exit 3' >> scripts/test-mac-one.sh
    expect "repository: a test that fails" 1 "FAIL  test-mac-one.sh" bk check --mac
}

# bk.json, --bloodkit and the apps from before them, with build scripts that only print what they got.
test_settings() {
    local app="$TMP/set/my app" clone="$TMP/set/clone" f c bad
    mkdir -p "$TMP/set"
    "$ROOT/scripts/new-app.sh" "Set App" com.example.set "$app" > /dev/null
    for f in build-mac.sh build-ios.sh look-ios.sh archive-ios.sh; do print_arguments "$app/scripts/$f"; done
    cd "$app"
    mkdir -p assets other sub
    touch assets/words.bin assets/icon.png app.entitlements
    cp set_app/package.blood other/
    config() { printf '%s\n' "$1" > bk.json; }
    local base='"app": "set_app", "name": "Set App", "bundle_id": "com.example.set"'
    local all="[--app] [$app/set_app] [--name] [Set App] [--display-name] [Set] [--bundle-id] [com.example.set] [--accent] [8B3DFF] [--icon] [$app/assets/icon.png] [--entitlements] [$app/app.entitlements] [--framework] [MediaPlayer] [--framework] [CoreMotion] [--resource] [$app/assets/words.bin] [--background-audio]"
    config "{ $base, \"display_name\": \"Set\", \"accent\": \"8B3DFF\", \"icon\": \"assets/icon.png\", \"ios\": { \"background_audio\": true,
        \"frameworks\": [\"MediaPlayer\", \"CoreMotion\"], \"resources\": [\"assets/words.bin\"], \"entitlements\": \"app.entitlements\" },
        \"mac\": { \"app\": \"other\", \"name\": \"Set Mac\" } }"
    # A script from before, which must not be looked at
    echo '"$ROOT/scripts/build-ios.sh" --app "$ROOT/old" --name Old --bundle-id com.example.old --accent 000000 --icon old.png' > scripts/run-ios.sh
    for c in build run look archive; do expect "bk.json: $c ios" 0 "$all" ./bin/bk "$c" ios; done
    expect "bk.json: the Mac's own app, without what is for iOS" 0 \
        "build-mac.sh [--app] [$app/other] [--name] [Set Mac] [--bundle-id] [com.example.set] [--accent] [8B3DFF] [--small]" ./bin/bk build mac --small
    expect "bk.json: options come last and win, or add to a list" 0 "$all [--name] [Other] [--framework] [WebKit] [--accent] [112233]" \
        ./bin/bk build ios --name Other --framework WebKit --accent 112233
    (cd sub; expect "bk.json: the same app by name keeps its settings" 0 "$all [--app] [../set_app]" ../bin/bk build ios --app ../set_app)
    expect "bk.json: another app starts without settings" 0 "[$app/vendor/bloodkit] [--app] [other] [--small]" ./bin/bk build ios --app other --small
    expect "bk.json: an entry point starts without settings" 0 "[$app/vendor/bloodkit] [--entry] [x.main] [--small]" ./bin/bk build ios --entry x.main --small

    refused() { config "$2"; for c in build archive; do expect "bk.json refused, $c: $1" 1 "$3" ./bin/bk "$c" ios; done; }
    refused "no JSON" '{ "app": ' "bk.json can't be read"
    refused "a list" '[]' "it must be an object"
    refused "unknown setting" "{ $base, \"nmae\": \"x\" }" 'there is no setting "nmae"'
    refused "unknown iOS setting" "{ $base, \"ios\": { \"framework\": [] } }" 'there is no setting "ios.framework"'
    refused "unknown Mac setting" "{ $base, \"mac\": { \"x\": 1 } }" 'there is no setting "mac.x"'
    refused "iOS setting at the top" "{ $base, \"frameworks\": [] }" '"frameworks" belongs in "ios"'
    refused "iOS setting for the Mac" "{ $base, \"mac\": { \"background_audio\": true } }" '"mac.background_audio" has no use'
    refused "a setting twice" "{ $base, \"name\": \"Other\" }" '"name" is there twice'
    refused "nothing named" '{}' '"app" is missing'
    refused "no bundle id" '{ "app": "set_app", "name": "Set App" }' '"bundle_id" is missing'
    refused "number for a text" "{ $base, \"accent\": 123456 }" '"accent" must be a text'
    refused "text for yes or no" "{ $base, \"ios\": { \"background_audio\": \"no\" } }" '"ios.background_audio" must be true or false'
    refused "text for a list" "{ $base, \"ios\": { \"resources\": \"assets\" } }" '"ios.resources" must be a list of texts'
    refused "number in a list" "{ $base, \"ios\": { \"frameworks\": [1] } }" '"ios.frameworks" must be a list of texts'
    refused "section that is a list" "{ $base, \"ios\": [] }" '"ios" must be an object'
    refused "empty text" "{ $base, \"accent\": \"\" }" '"accent" must not be empty'
    refused "missing app" '{ "app": "nope", "name": "Set App", "bundle_id": "com.example.set" }' '"app" names nope'
    refused "missing icon" "{ $base, \"icon\": \"nope.png\" }" '"icon" names nope.png'
    refused "missing resource" "{ $base, \"ios\": { \"resources\": [\"nope\"] } }" '"resources" names nope'
    refused "app from outside" '{ "app": "../clone", "name": "Set App", "bundle_id": "com.example.set" }' '"app" must be a folder in the workspace'
    refused "full path" "{ $base, \"icon\": \"/tmp/icon.png\" }" 'must be relative to bk.json'
    for bad in '\n--upload\n--team\nTEAM123456' '\r--upload' '\u0000' '\ud800'; do
        refused "name with $bad" "{ \"app\": \"set_app\", \"name\": \"Set${bad}\", \"bundle_id\": \"com.example.set\" }" 'CR, LF, NUL'
        refused "resource with $bad" "{ $base, \"ios\": { \"resources\": [\"assets${bad}\"] } }" 'CR, LF, NUL'
    done
    refused "name like an option" '{ "app": "set_app", "name": "--upload", "bundle_id": "com.example.set" }' 'must not start with a dash'
    refused "framework like an option" "{ $base, \"ios\": { \"frameworks\": [\"--upload\"] } }" 'must not start with a dash'
    # A build writes its entry point into the app's src
    mkdir -p "$TMP/set/elsewhere/src" linked
    cp set_app/package.blood "$TMP/set/elsewhere/"
    cp set_app/package.blood linked/
    ln -s "$TMP/set/elsewhere/src" linked/src
    ln -s "$TMP/set/elsewhere" link
    for c in linked link; do refused "app that leads out, $c" "{ \"app\": \"$c\", \"name\": \"Set App\", \"bundle_id\": \"com.example.set\" }" "but a link leads from $c"; done
    rm -r linked link
    config "{ $base, \"app\": \"nope\" }"
    expect "bk.json refused by the dev loop" 1 '[dev] error: bk.json: "app" is there twice' ./bin/bk dev mac --once

    rm bk.json
    expect "without bk.json: the run script" 0 "[--app] [$app/old] [--name] [Old] [--bundle-id] [com.example.old] [--accent] [000000] [--icon] [$app/old.png]" \
        ./bin/bk build ios
    printf '%s\n' '"$ROOT/scripts/build-ios.sh" --app "$ROOT/old" --name Old --accent "" --icon old.png' > scripts/run-ios.sh
    expect "without bk.json: an empty value stays" 0 "[--name] [Old] [--accent] [] [--icon] [$app/old.png]" ./bin/bk build ios
    expect "with neither" 1 "has no bk.json" ./bin/bk build mac
    for c in build run archive; do
        expect "$c: --bloodkit-dir is bk's own" 2 "there is no option --bloodkit-dir" ./bin/bk "$c" ios --bloodkit-dir "$app/vendor/bloodkit"
    done
    expect "dev: --bloodkit-dir is bk's own" 2 "unrecognized arguments: --bloodkit-dir" ./bin/bk dev mac --bloodkit-dir "$app/vendor/bloodkit"
    for c in --upload -x; do
        expect "new: name $c" 1 'must not start with a dash' bk new "$c" com.example.dash "$TMP/set/dash"
        expect "new: bundle id $c" 1 'must not start with a dash' bk new Dash "$c" "$TMP/set/dash"
    done
    [[ ! -e "$TMP/set/dash" ]] || { echo "FAIL  new: made a folder for a refused name"; return 1; }

    # Another BloodKit, in a copy of the app
    config "{ $base, \"icon\": \"assets/icon.png\", \"ios\": { \"resources\": [\"assets/words.bin\"] } }"
    mkdir -p "$clone/scripts"
    cp -R vendor/bloodkit "$clone/bloodkit"
    echo '// from the clone' >> "$clone/bloodkit/src/app.blood"
    for f in build-mac.sh build-ios.sh look-ios.sh; do print_arguments "$clone/scripts/$f"; done
    find . -type f -not -path './build/*' -exec cksum {} + | sort > "$TMP/set/before"
    local copy="$app/build/.local/ios"
    for c in "$clone" "$clone/bloodkit"; do
        (cd sub; expect "--bloodkit: ${c##*/}" 0 "[--bloodkit-dir] [$copy/vendor/bloodkit] [--out-dir] [$app/build] [--app] [$copy/set_app] [--name] [Set App] [--bundle-id] [com.example.set] [--icon] [$app/assets/icon.png] [--resource] [$app/assets/words.bin] [--out-dir] [$app/sub/o p] [--name] [--app]" \
            ../bin/bk build ios --out-dir "o p" --bloodkit "$c" --name --app)
    done
    grep -q 'from the clone' "$copy/vendor/bloodkit/src/app.blood" || { echo "FAIL  --bloodkit: the copy has the app's own BloodKit"; return 1; }
    (cd sub; expect "--bloodkit: the app by name" 0 "[$app/assets/words.bin] [--run] [--app] [$copy/set_app]" ../bin/bk run ios --bloodkit "$clone" --app ../set_app)
    (cd sub; expect "--bloodkit: look ios writes where it was asked" 0 "[--out-dir] [$app/build] [--app] [$copy/set_app] [--name] [Set App] [--bundle-id] [com.example.set] [--icon] [$app/assets/icon.png] [--resource] [$app/assets/words.bin] [--out] [$app/sub/s.png]" \
        ../bin/bk look ios --bloodkit "$clone" --out s.png)
    expect "--bloodkit: an app from outside" 1 "the app must be in" ./bin/bk build ios --bloodkit "$clone" --app "$clone/bloodkit"
    find . -type f -not -path './build/*' -exec cksum {} + | sort | diff "$TMP/set/before" - || { echo "FAIL  --bloodkit changed the app"; return 1; }
    echo "ok    --bloodkit leaves the app's files alone"

    # What bk writes and deletes stays in the workspace, whatever links are in the way.
    local outside="$TMP/set/outside" broken="$TMP/set/line
break"
    mkdir -p "$outside/src" "$outside/ios"
    echo mine | tee "$outside/src/state.blood" "$outside/ios/keep" "$outside/.gitignore" "$outside/file" > /dev/null
    find "$outside" -type f -exec cksum {} + | sort > "$TMP/set/outside.sums"
    untouched() {
        find "$outside" -type f -exec cksum {} + | sort | diff "$TMP/set/outside.sums" - || { echo "FAIL  $1 changed something outside"; return 1; }
        echo "ok    $1 leaves what is outside alone"
    }
    rm -r "$copy/set_app/src" "$copy/workspace.blood"
    ln -s "$outside/src" "$copy/set_app/src"
    ln -s "$outside/file" "$copy/workspace.blood"
    ln -s "$outside" "$copy/build"
    ln -sf "$outside/file" build/.local/.gitignore
    expect "--bloodkit: links in the copy" 0 "[$copy/set_app]" ./bin/bk build ios --bloodkit "$clone"
    untouched "--bloodkit with links in the copy"
    [[ ! -L "$copy/set_app/src" && ! -L "$copy/workspace.blood" && ! -e "$copy/build" && ! -L build/.local/.gitignore ]] \
        || { echo "FAIL  --bloodkit kept a link"; return 1; }
    diff set_app/src/state.blood "$copy/set_app/src/state.blood" || { echo "FAIL  --bloodkit: the copy is not the app"; return 1; }
    rm -r build/.local
    for c in build/.local build/.dev build; do
        if [[ "$c" == build ]]; then rm -rf build; fi
        ln -s "$outside" "$c"
        [[ "$c" == build/.dev ]] || expect "--bloodkit: $c is a link" 1 "$app/$c is a link" ./bin/bk build ios --bloodkit "$clone"
        [[ "$c" == build/.local ]] || expect "dev: $c is a link" 1 "$app/$c is a link" ./bin/bk dev mac --once
        untouched "$c as a link"
        rm "$c"
    done
    mkdir -p build/.dev/mac-set_app
    ln -s "$outside" build/.dev/mac-set_app/copy
    expect "dev: the copy is a link" 1 "$app/build/.dev/mac-set_app/copy is a link" ./bin/bk dev mac --once
    untouched "the dev loop's copy as a link"
    rm -r build
    cp workspace.blood "$TMP/set/workspace.blood"
    sed -i '' 's|members: \[|members: ["../clone/*", |' workspace.blood
    expect "--bloodkit: a package from outside" 1 "the package ../clone/* must be in the workspace" ./bin/bk build ios --bloodkit "$clone"
    cp "$TMP/set/workspace.blood" workspace.blood
    printf 'Lock {\n  deps: [\n    LockedDep {\n      name: "bloodkit"\n      commit: "0123"\n    }\n  ]\n}\n' > package.lock
    for c in "$ROOT/bin/bk" ./bin/bk; do expect "a BloodKit of its own, and one from Git" 1 "has two BloodKits" "$c" build ios; done
    rm package.lock
    cp -R "$app" "$broken"
    (cd "$broken"; expect "a line break in the workspace's path" 0 \
        "[--bloodkit-dir] [$broken/build/.local/ios/vendor/bloodkit] [--out-dir] [$broken/build] [--app] [$broken/build/.local/ios/set_app] [--name] [Set App] [--bundle-id] [com.example.set] [--icon] [$broken/assets/icon.png] [--resource] [$broken/assets/words.bin]" \
        ./bin/bk build ios --bloodkit "$clone")

    expect "--bloodkit: nothing there" 1 "there is no BloodKit in $app/sub" ./bin/bk build mac --bloodkit "$app/sub"
    expect "--bloodkit without a folder" 2 "--bloodkit needs the folder" ./bin/bk run mac --bloodkit
    for c in build dev; do expect "$c --bloodkit with an empty one" 2 "--bloodkit needs the folder" ./bin/bk "$c" mac --bloodkit ""; done
    expect "--bloodkit for an archive" 2 "an archive can't be built with --bloodkit" ./bin/bk archive ios --bloodkit "$clone" --version 1.0
}

# An app that has neither BloodKit's folder nor its scripts, only a Git dependency.
test_git_app() {
    local app="$TMP/git/app" sdk="$TMP/git/sdk" kit rev c
    export GIT_ALLOW_PROTOCOL=file BLOOD_CACHE_DIR="$TMP/git/blood-cache"  # its own: the test throws it away
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    mkdir -p "$sdk"
    "$ROOT/scripts/new-app.sh" "Git App" com.example.git "$app" > /dev/null
    mv "$app/vendor/bloodkit" "$sdk/bloodkit"
    cp -R "$ROOT/bin" "$ROOT/scripts" "$ROOT/.gitignore" "$sdk/"
    git -C "$sdk" init -q
    save() {
        git -C "$sdk" -c core.excludesFile=/dev/null add .
        git -C "$sdk" -c user.name=copey02 -c user.email=copey02@users.noreply.github.com -c commit.gpgsign=false commit -q --allow-empty -m "$1"
        rev="$(git -C "$sdk" rev-parse HEAD)"
    }
    save BloodKit
    local first="$rev"
    # The bk of the clone that the app's BloodKit comes from
    bk() { /bin/bash "$sdk/bin/bk" "$@"; }
    cd "$app"
    rm -rf scripts bin vendor
    sed -i '' 's|, "vendor/bloodkit"||' workspace.blood
    sed -i '' "s|name: \"bloodkit\",|name: \"bloodkit\", source: .Git { url: \"file://$sdk\", rev: \"$rev\", path: \"bloodkit\" },|" git_app/package.blood
    export PATH="$HOME/.blood/bin:$PATH"
    expect "Git app: no lock yet" 1 "none from Git in its package.lock" bk build mac
    blood pkg lock > /dev/null 2>&1
    cksum package.lock workspace.blood git_app/package.blood > "$TMP/git/before"
    rm -rf "$BLOOD_CACHE_DIR"
    expect "Git app: version, with nothing fetched yet" 0 "BloodKit:         ${rev:0:12} ($BLOOD_CACHE_DIR" bk version
    kit="$(blood pkg info bloodkit --json | /usr/bin/python3 -c 'import json, sys; print(json.load(sys.stdin)["cache_path"])')"
    find "$kit" -type f -exec cksum {} + | sort > "$TMP/git/cache"
    # A folder that is no package of the workspace
    mkdir -p vendor/bloodkit/src
    cp "$kit/package.blood" vendor/bloodkit/
    echo 'this is no Blood' > vendor/bloodkit/src/stray.blood
    expect "Git app: version, with a folder nobody uses" 0 "BloodKit:         ${rev:0:12} ($BLOOD_CACHE_DIR" bk version
    # Blood checks what a Git package includes with clang's own reports, which BloodKit's cache of compiled hosts must not make up.
    export BK_HOST_CACHE_ROOT="$TMP/git/hosts" BK_HOST_CACHE_TRACE="$TMP/git/trace"
    expect "Git app: build mac" 0 "bundled $app/build/Git App.app" bk build mac
    if ! grep -q "^exec.*-fno-gnu-inline-asm.*bloodkit_metal\.m" "$BK_HOST_CACHE_TRACE" || grep "^hit" "$BK_HOST_CACHE_TRACE"; then
        echo "FAIL  Git app: clang did not check BloodKit's sources itself"; return 1
    fi
    # Another BloodKit's shim is in the cache, though the hosts are all there.
    printf '#!/bin/bash\necho "an old shim" >&2; exit 1\n' > "$BK_HOST_CACHE_ROOT/_shims/bin/bk-host-shim"
    echo old > "$BK_HOST_CACHE_ROOT/_shims/source.sha256"
    expect "Git app: build mac after another BloodKit" 0 "bundled $app/build/Git App.app" bk build mac
    unset BK_HOST_CACHE_ROOT BK_HOST_CACHE_TRACE
    expect "Git app: build ios" 0 "Built sim bundle: $app/build/ios-sim/Git App.app" bk build ios --dev-release
    expect "Git app: the clone fits" 1 "error: --version needs one to three numbers" bk archive ios --version x --build 1
    if bk build ios --version x 2>&1 | grep "warning: the app takes"; then echo "FAIL  Git app: a warning for the right clone"; return 1; fi

    # The scripts of another revision, or changed ones
    clone_is_wrong() {  # clone_is_wrong <name> <text>
        expect "Git app, $1: archive" 1 "the app takes BloodKit $first from Git, but this bk is from $2. An archive needs" bk archive ios --version x --build 1
        expect "Git app, $1: build" 1 "bk: warning: the app takes BloodKit $first from Git, but this bk is from $2. Its build" bk build ios --version x
        expect "Git app, $1: dev" 2 "bk: warning: the app takes BloodKit $first from Git, but this bk is from $2. Its build" bk dev ios --nope
    }
    echo '# changed' >> "$sdk/scripts/doctor.sh"
    clone_is_wrong "changed clone" "revision $first with changes that aren't committed"
    save "Another revision"
    clone_is_wrong "another revision" "revision $rev"
    mv "$sdk/.git" "$TMP/git/dot-git"
    clone_is_wrong "no clone" "$sdk, which has no git revision"
    mv "$TMP/git/dot-git" "$sdk/.git"
    git -C "$sdk" checkout -q "$first"
    expect "Git app: the clone fits again" 1 "error: --version needs one to three numbers" bk archive ios --version x --build 1
    expect "Git app: no shaders to compile" 1 "takes BloodKit from Git" bk shaders
    find "$kit" -type f -exec cksum {} + | sort | diff "$TMP/git/cache" - || { echo "FAIL  Git app: a build changed blood's cache"; return 1; }
    kit="$TMP/git/clone"
    cp -R "$sdk/bloodkit" "$kit"
    echo 'pub fn only_in_the_clone() -> u64 { 7u64 }' >> "$kit/src/app.blood"
    printf 'namespace git_app\n\npub fn seven() -> u64 { bloodkit.only_in_the_clone() }\n' > git_app/src/seven.blood
    expect "Git app: the published BloodKit lacks it" 1 "only_in_the_clone" bk build ios --dev-release
    expect "Git app: a clone in its place" 0 "Built sim bundle: $app/build/ios-sim/Git App.app" bk build ios --dev-release --bloodkit "$kit"
    [[ ! -e build/.local/ios/vendor/bloodkit/src/stray.blood ]] || { echo "FAIL  Git app: the copy has the folder nobody uses"; return 1; }
    cksum package.lock workspace.blood git_app/package.blood | diff "$TMP/git/before" - || { echo "FAIL  Git app: a build changed it"; return 1; }
    echo "ok    Git app: its lock and packages stay as they are"

    # A revision whose shaders were not compiled again: it must not be put right in blood's cache.
    echo '// changed' >> "$sdk/bloodkit/shaders/liquid_glass.metal"
    save "Change the shaders"
    sed -i '' "s|$first|$rev|" git_app/package.blood
    blood pkg lock > /dev/null 2>&1
    kit="$(blood pkg info bloodkit --json | /usr/bin/python3 -c 'import json, sys; print(json.load(sys.stdin)["cache_path"])')"
    blood pkg fetch > /dev/null 2>&1
    find "$kit" -type f -exec cksum {} + | sort > "$TMP/git/cache"
    for c in build archive; do expect "Git app: old shaders, $c" 1 "compiled shaders of BloodKit $rev don't belong" bk "$c" ios --version 1.0; done
    expect "Git app: old shaders, dev" 1 "compiled shaders of BloodKit $rev don't belong" bk dev mac --once
    find "$kit" -type f -exec cksum {} + | sort | diff "$TMP/git/cache" - || { echo "FAIL  Git app: bk changed blood's cache"; return 1; }
    echo "ok    Git app: blood's cache stays as it is"
}

# The contact sheet from made-up pictures, and `bk look ios` with a fake compiler and simulator.
test_look() {
    mkdir -p "$TMP/look dir"
    cd "$TMP/look dir"
    local bad look=(/bin/bash "$ROOT/bin/bk" look ios --entry example.main --name "Look App" --bundle-id com.example.look)
    expect "look without a platform" 2 "say which platform to look for" bk look
    expect "look for a wrong platform" 2 "'windows' is no platform" bk look windows
    expect "run mac --baseline" 2 "only for 'bk look'" bk run mac --baseline old
    expect "look mac --catalyst" 2 "only for 'bk look ios'" bk look mac --catalyst
    expect "audit with a wrong option" 2 "doesn't know '--fast'" bk audit --fast
    expect "audit --app without a value" 2 "--app needs the app's folder" bk audit --app
    (cd "$ROOT"
     expect "look mac for a simulator" 2 "it doesn't know '--udid'" bk look mac --udid A
     expect "look mac --out without .png" 2 "must name a .png file" bk look mac --out sheet.jpg
     expect "look ios --catalyst with a simulator" 2 "takes no UDID" bk look ios --catalyst --udid A
     expect "preview of a missing scene" 2 "there is no scene 'nope'" bk preview nope
     expect "preview --list" 0 "header     the top of a page" bk preview --list
     expect "audit of a missing folder" 2 "there is no folder" bk audit --app nowhere)
    expect "look help names the scene variable" 0 "BK_LOOK_SCENE=NAME" bk look --help
    expect "look help names frameworks and resources" 0 "--framework NAME, --resource PATH" bk look --help
    cp "$ROOT/workspace.blood" .
    mkdir -p scripts bloodkit/ios .blood/bin app/src
    cp "$ROOT/scripts/"{app-metadata.sh,bk_app.py,build-ios.sh,dev_loop.py,bk_dev_ctl.py,look-ios.sh,contact-sheet.m} scripts/
    # These simulator fixtures have no host sources. The fake compiler only touches outputs.
    cat > scripts/bk_host_cache.py <<'PY'
from pathlib import Path
CACHE_ROOT = Path.home()
TARGETS = {}
def host_flags(*args): return []
def main(): return 0
PY
    echo 'name: "bloodkit"' > bloodkit/package.blood
    touch bloodkit/ios/shaders_iossim.metallib
    # bk puts $HOME/.blood/bin first. Keep every run inside the fixture.
    export HOME="$PWD"
    print_arguments .blood/bin/blood
    for bad in --scene --out --out-dir --udid --duo-udid --baseline; do
        expect "look $bad without a value" 2 "$bad requires a value" "${look[@]}" "$bad"
        expect "look $bad with an option as value" 2 "$bad requires a value" "${look[@]}" "$bad" --release
        expect "look $bad with LF" 2 "$bad must not contain" "${look[@]}" "$bad" $'a\nb.png'
        expect "look $bad with CR" 2 "$bad must not contain" "${look[@]}" "$bad" $'a\rb.png'
    done
    for bad in --framework --resource --entitlements; do
        expect "look $bad without a value" 2 "$bad requires a value" "${look[@]}" "$bad"
        expect "look $bad with an option as value" 2 "$bad requires a value" "${look[@]}" "$bad" --release
    done
    expect "look with a wrong UDID" 2 "takes a simulator UDID" "${look[@]}" --udid 'a;b'
    expect "look --out without .png" 2 "must name a .png file" "${look[@]}" --out sheet.jpg
    expect "look for a device" 2 "it doesn't know '--device'" "${look[@]}" --device
    expect "look --catalyst without the app's folder" 2 "--catalyst needs the app's folder" "${look[@]}" --catalyst
    expect "look --catalyst outside of the repository" 1 "only in the BloodKit repository" \
        /bin/bash "$ROOT/bin/bk" look ios --catalyst --app app --name "Look App" --bundle-id com.example.look
    [[ ! -e build ]] || { echo "FAIL  look: a mistake started a build"; return 1; }

    # One color between a white top and bottom, the same with a clock, a blank app, and a display that is off
    /usr/bin/python3 - <<'PY'
import struct, zlib
def png(name, w, h, color):  # without a color: black, in one bit for each pixel
    if color: rows = b"".join(b"\0" + bytes(c for x in range(w) for c in color(x, y)) for y in range(h))
    else: rows = bytes((1 + (w + 7) // 8) * h)
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    with open(name, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, *((8, 2) if color else (1, 0)), 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
white, black, red, green, blue = (255, 255, 255), (0, 0, 0), (255, 0, 0), (0, 255, 0), (0, 0, 255)
png("red.png", 300, 600, lambda x, y: red if 100 <= y < 500 else white)
png("clock.png", 300, 600, lambda x, y: black if y < 10 and x < 10 else red if 100 <= y < 500 else white)
png("speck.png", 300, 600, lambda x, y: (255, 200, 0) if 40 <= x < 60 and 300 <= y < 305 else red if 100 <= y < 500 else white)
png("green.png", 300, 600, lambda x, y: green if 100 <= y < 500 else white)
png("blue.png", 500, 400, lambda x, y: blue if 100 <= y < 300 else white)
png("home.png", 300, 600, lambda x, y: black if y % 100 < 50 else white)
png("blank.png", 300, 600, lambda x, y: black if y < 40 and x > 200 else white)
png("blank-duo.png", 466, 678, lambda x, y: black if 80 < y < 150 and x > 400 else white)
png("drawn-duo.png", 466, 678, lambda x, y: black if 80 < y < 150 and x < 380 else white)
png("lit-edge.png", 466, 678, lambda x, y: white if 80 < y < 150 and x > 400 else black)
png("narrow.png", 1, 10, lambda x, y: black if y == 5 else white)
png("short.png", 10, 1, lambda x, y: black if x == 5 else white)
png("off.png", 300, 600, lambda x, y: black)
open("corrupt.png", "w").write("no picture")
data = open("red.png", "rb").read()
open("cut.png", "wb").write(data[:len(data) // 2])
png("big.png", 12000, 12000, None)
PY
    /usr/bin/xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror scripts/contact-sheet.m -o sheet \
        -framework Foundation -framework CoreGraphics -framework CoreText -framework ImageIO
    expect "sheet: only the status bar is blank" 0 "" ./sheet --blank blank.png
    expect "sheet: only the Duo clock is blank" 0 "" ./sheet --blank blank-duo.png
    expect "sheet: content beside the Duo clock is visible" 1 "" ./sheet --blank drawn-duo.png
    expect "sheet: a lit right edge means the display is on" 1 "" ./sheet --unlit lit-edge.png
    expect "sheet: check the only column" 1 "" ./sheet --blank narrow.png
    expect "sheet: check the only row" 1 "" ./sheet --blank short.png
    expect "sheet: a drawn screen is not blank" 1 "" ./sheet --blank red.png
    expect "sheet: a display that is off" 0 "" ./sheet --unlit off.png
    expect "sheet: a status bar means it is on" 1 "" ./sheet --unlit blank.png
    expect "sheet: a clock is no change" 0 "" ./sheet --same red.png clock.png
    expect "sheet: another color is a change" 1 "" ./sheet --same red.png green.png
    expect "sheet: another size is a change" 1 "" ./sheet --same red.png blue.png
    # 20 x 5 red pixels turn yellow: too few for --same
    expect "sheet: --diff of the same picture" 0 "changed=0 of 180000" ./sheet --diff red.png red.png diff.png
    expect "sheet: --same misses a small change" 0 "" ./sheet --same red.png speck.png
    expect "sheet: --diff counts and places a small change" 1 "changed=100 of 180000 (0.0556%) box=20x5 at 40,300 max-delta=200" ./sheet --diff red.png speck.png diff.png
    [[ -s diff.png ]] || { echo "FAIL  sheet: --diff wrote no picture"; return 1; }
    rm diff.png
    expect "sheet: --diff with a tolerance" 0 "changed=0 of 180000" ./sheet --diff red.png speck.png diff.png --tolerance 200
    expect "sheet: --diff with a wrong tolerance" 2 "takes a number from 0 to 254" ./sheet --diff red.png speck.png diff.png --tolerance 255
    expect "sheet: --diff of two sizes" 1 "size changed from 300x600 to 500x400" ./sheet --diff red.png blue.png diff.png
    expect "sheet: --diff with a corrupt picture" 2 "cannot read the picture corrupt.png" ./sheet --diff red.png corrupt.png diff.png
    expect "sheet: usage" 2 "usage: contact-sheet" ./sheet out.png Title 3 Label
    expect "sheet: missing picture" 2 "cannot read the picture none.png" ./sheet out.png Title 3 Label none.png
    for bad in corrupt cut; do
        expect "sheet: --same with a $bad picture" 2 "cannot read the picture $bad.png" ./sheet --same red.png $bad.png
        expect "sheet: --blank with a $bad picture" 2 "cannot read the picture $bad.png" ./sheet --blank $bad.png
        expect "sheet: --unlit with a $bad picture" 2 "cannot read the picture $bad.png" ./sheet --unlit $bad.png
    done
    for bad in 0 -1 2x "" 101 4294967297 99999999999999999999; do
        expect "sheet: '$bad' columns" 2 "usage: contact-sheet" ./sheet out.png Title "$bad" Label red.png
    done
    expect "sheet: a picture that is too large" 2 "12000 x 12000 is empty or too large" ./sheet out.png Title 1 Label big.png
    local many=() i
    for ((i = 0; i < 400; i++)); do many+=(Label red.png); done
    expect "sheet: a sheet that is too large" 2 "is empty or too large" ./sheet out.png Title 100 "${many[@]}" "${many[@]}"
    expect "sheet: a label that is not UTF-8" 2 "not UTF-8" ./sheet out.png Title 1 $'\xff' red.png
    [[ ! -e out.png ]] || { echo "FAIL  sheet: a mistake left a picture"; return 1; }
    expect "sheet: two rows" 0 "" ./sheet out.png "Title · scène" 2 One red.png Two green.png Three blue.png
    check_sheet() {  # check_sheet <name> <png> <width> <height> <x,y,color...>: a BMP is easy to read
        sips -s format bmp "$2" --out sheet.bmp > /dev/null
        /usr/bin/python3 - "${@:3}" <<'PY' || { echo "FAIL  $1"; return 1; }
import struct, sys
data = open("sheet.bmp", "rb").read()
start, = struct.unpack_from("<I", data, 10)
w, h = struct.unpack_from("<ii", data, 18)
bits, = struct.unpack_from("<H", data, 28)
assert (w, abs(h)) == (int(sys.argv[1]), int(sys.argv[2])), (w, h)
stride = (w * bits // 8 + 3) // 4 * 4
def at(x, y):
    row = y if h < 0 else h - 1 - y
    b, g, r = data[start + row * stride + x * bits // 8:][:3]
    return r, g, b
for spot in sys.argv[3:]:
    x, y, color = spot.split(",")
    got, want = at(int(x), int(y)), dict(red=(255, 0, 0), green=(0, 255, 0), blue=(0, 0, 255))[color]
    assert max(abs(a - b) for a, b in zip(got, want)) < 60, (spot, got)
dark = sum(sum(at(x, y)) < 200 for y in range(104, 150) for x in range(40, 240))
assert dark > 50, "no label above the first picture"
PY
        echo "ok    $1"
    }
    # 40 around and between, 64 for the title and 48 for each row of labels
    check_sheet "sheet: size, places and labels" out.png 920 1280 190,450,red 690,450,green 290,1040,blue

    # A simulator that keeps its settings in files and shows another picture for each
    print_arguments scripts/gen-entry.sh
    print_arguments scripts/compile-metallib.sh
    print_arguments .blood/bin/codesign
    cat > .blood/bin/xcrun <<'EOF'
#!/bin/bash
case "$*" in "--sdk "*) exec /usr/bin/xcrun "$@" ;; esac
cd "$FAKE_SIM"
echo "$*" >> calls
case "$*" in
    "-sdk iphonesimulator clang "*) touch "${!#}" && chmod +x "${!#}" ;;
    "simctl list devices available -j") cat devices.json ;;
    "simctl bootstatus "*) if [[ -e wedge ]]; then echo $$ > wedged.pid; exec sleep 60; fi ;;
    "simctl ui "*)
        if [[ $# -eq 4 ]]; then cat "$3.$4"; exit; fi
        # `fail.<setting>` makes giving it back fail, which is after the app ran: always, or only the first time
        if [[ -e "fail.$4" && -e scene && ! -e "$3.running" ]]; then
            if [[ "$(cat "fail.$4")" == once ]]; then rm "fail.$4"; fi
            exit 1
        fi
        echo "$5" > "$3.$4" ;;
    "simctl launch "*)
        echo "scene: ${SIMCTL_CHILD_BK_LOOK_SCENE-none}" > scene
        touch "$3.running"
        while [[ -e hold ]]; do sleep 0.05; done
        echo "app: $(cat pid)" ;;
    "simctl terminate "*) rm "$3.running" 2>/dev/null ;;
    "simctl io DUO screenshot --display=1 "*) cp off.png "${!#}" ;;
    "simctl io DUO screenshot /"*)
        printf 'Cannot choose between 2 displays. Specify one with --display:\n    --display=1  LCD\n    --display=3  LCD-1\n'
        exit 1 ;;
    "simctl io "*)
        if [[ ! -e "$3.running" ]]; then shot=home
        elif [[ "$(cat "$3.appearance")" == dark ]]; then shot=green
        elif [[ "$(cat "$3.content_size")" == accessibility-* ]]; then shot=blue
        else shot=red; fi
        if [[ -e "bad.$shot" ]]; then shot="$(cat "bad.$shot")"; fi
        cp "$shot.png" "${!#}" ;;
esac
EOF
    chmod +x .blood/bin/xcrun
    cat > devices.json <<'EOF'
{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-28":[
    {"name":"iPhone Duo","udid":"DUO","isAvailable":true,"state":"Shutdown"},
    {"name":"iPhone 18","udid":"PHONE","isAvailable":true,"state":"Booted"}]}}
EOF
    settings() { echo "$(cat PHONE.appearance) $(cat PHONE.content_size) $(cat DUO.appearance) $(cat DUO.content_size)"; }
    echo dark > PHONE.appearance; echo small > PHONE.content_size
    echo light > DUO.appearance; echo extra-large > DUO.content_size
    mkdir tmp tmp2  # the lock is in $HOME, so it is not the one of a real look on this Mac
    export FAKE_SIM="$PWD" TMPDIR="$PWD/tmp" PATH="$PWD/.blood/bin:$PATH"
    print_arguments blood-args
    export BLOOD="$PWD/blood-args"
    echo $$ > pid
    touch wedge
    expect "look: wedged boot" 124 "CoreSimulator did not respond within 1s; try killall -9 com.apple.CoreSimulator.CoreSimulatorService" \
        env BK_SIMCTL_TIMEOUT=1 "${look[@]}" --udid PHONE
    rm wedge
    if kill -0 "$(cat wedged.pid)" 2>/dev/null; then echo "FAIL  look: simctl survived timeout"; return 1; fi
    expect "look: iPhone and Duo" 0 "Contact sheet: $PWD/out dir/both.png" "${look[@]}" --scene "two words" --out "out dir/both.png"
    expect "look: a dev build" 0 "[--opt] [0]" cat build/look/build.log
    expect "look: scene" 0 "scene: two words" cat scene
    expect "look: settings restored" 0 "dark small light extra-large" settings
    [[ ! -e PHONE.running && ! -e DUO.running ]] || { echo "FAIL  look: left the app running"; return 1; }
    check_sheet "look: three poses of two devices" "out dir/both.png" 1260 1480 190,450,red 530,450,green 970,350,blue 190,1130,red
    # Xcode 27.2 reports Small and extra-Small with a capital S.
    echo Small > PHONE.content_size
    : > calls
    expect "look: one device, default place, release" 0 "Contact sheet: $PWD/build/look/contact-sheet.png" \
        env SIMCTL_CHILD_BK_LOOK_SCENE=stale "${look[@]}" --udid phone --release
    expect "look: Small restored" 0 "dark Small light extra-large" settings
    expect "look: a release build" 0 "[--opt] [3]" cat build/look/build.log
    expect "look: no scene" 0 "scene: none" cat scene
    expect "look: --udid leaves the Duo alone" 1 "" grep DUO calls
    sed -i '' 's/"iPhone Duo","udid":"DUO","isAvailable":true/"iPhone Duo","udid":"DUO","isAvailable":false/' devices.json
    echo extra-Small > PHONE.content_size
    expect "look: no Duo available" 0 "Contact sheet:" "${look[@]}"
    expect "look: extra-Small restored" 0 "dark extra-Small light extra-large" settings
    echo small > PHONE.content_size
    # The clock isn't compared, and everything else is
    expect "look: a baseline" 0 "iphone-18-300x600-light.png: kept in base" "${look[@]}" --baseline base
    echo clock > bad.red
    expect "look: a clock is no change" 0 "iphone-18-300x600-light.png: changed=0 of" "${look[@]}" --baseline base
    echo speck > bad.red
    expect "look: a small change ends with exit code 1" 1 "iphone-18-300x600-light.png: changed=100 of" "${look[@]}" --baseline base
    [[ -s build/look/diff/iphone-18-300x600-light.png && -s build/look/contact-sheet.png ]] || { echo "FAIL  look: no picture of the change"; return 1; }
    expect "look: settings restored after a change" 0 "dark small light extra-large" settings
    rm -r bad.red base
    expect "look: unknown UDID" 1 "No available iOS simulator with UDID NOPE" "${look[@]}" --udid NOPE

    # No sheet after a crash, a signal, another look or a failed build, and the settings come back
    rm build/look/contact-sheet.png
    ( exit 0 ) & echo $! > pid; wait $!
    expect "look: a crash" 1 "Look App ended on iPhone 18" "${look[@]}"
    expect "look: settings restored after a crash" 0 "dark small" settings
    echo $$ > pid; rm -f scene
    "${look[@]}" > signal.log 2>&1 & local pid=$! rc=0
    until [[ -e scene ]] || ! kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
    expect "look: one at a time" 1 "another 'bk look' is running" env BK_LOOK_LOCK_WAIT=0 "${look[@]}"
    kill -TERM "$pid"; wait "$pid" || rc=$?
    [[ "$rc" -eq 143 ]] || { echo "FAIL  look: exit code $rc after SIGTERM"; cat signal.log; return 1; }
    expect "look: settings restored after SIGTERM" 0 "dark small" settings

    # A setting that can't be read is never guessed, and nothing is changed
    unread() {  # unread <setting> <what the simulator says> <message>
        local old
        old="$(cat "PHONE.$1")"
        echo "$2" > "PHONE.$1"; : > calls
        expect "look: $1 '$2'" 1 "$3" "${look[@]}"
        expect "look: $1 '$2' changes nothing" 1 "" grep -E 'simctl (ui [^ ]+ [^ ]+ |install|launch|terminate)' calls
        echo "$old" > "PHONE.$1"
    }
    for bad in unknown unsupported ""; do
        unread appearance "$bad" "cannot read the appearance of iPhone 18"
        unread content_size "$bad" "cannot read the text size of iPhone 18"
    done
    mv PHONE.content_size kept
    expect "look: a text size that gives an error" 1 "cannot read the text size of iPhone 18" "${look[@]}"
    mv kept PHONE.content_size

    # When one setting doesn't come back, the other does, it is tried once more at the end, and the look fails
    rm -f scene; echo always > fail.appearance; : > calls
    expect "look: appearance not restored" 1 "could not restore appearance dark on PHONE" "${look[@]}"
    expect "look: text size restored without the appearance" 0 "light small" settings
    # The first is the dark pose
    expect "look: appearance tried again" 0 "3" grep -c "simctl ui PHONE appearance dark" calls
    rm fail.appearance scene; echo dark > PHONE.appearance; echo always > fail.content_size; : > calls
    expect "look: text size not restored" 1 "could not restore content size small on PHONE" "${look[@]}"
    expect "look: appearance restored without the text size" 0 "dark accessibility-extra-extra-extra-large" settings
    expect "look: text size tried again" 0 "2" grep -c "simctl ui PHONE content_size small" calls
    rm scene; echo small > PHONE.content_size; echo once > fail.content_size
    expect "look: restored the second time" 1 "iPhone 18 did not get its settings back" "${look[@]}"
    expect "look: settings restored the second time" 0 "dark small" settings
    # After a signal or an error, the first try is the one at the end, and there is a second one too
    local fail size
    for fail in always once; do
        if [[ "$fail" == once ]]; then size=small; else size=large; fi
        rm scene; echo "$fail" > fail.content_size; touch hold; : > calls; rc=0
        "${look[@]}" > signal.log 2>&1 & pid=$!
        until [[ -e scene ]] || ! kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
        kill -TERM "$pid"; rm hold; wait "$pid" || rc=$?
        [[ "$rc" -eq 143 && "$(cat signal.log)" == *"could not restore content size small"* ]] \
            || { echo "FAIL  look: exit code $rc after SIGTERM and a restore that fails $fail"; cat signal.log; return 1; }
        echo "ok    look: a restore that fails $fail keeps the exit code of SIGTERM"
        expect "look: text size after SIGTERM and a restore that fails $fail" 0 "dark $size" settings
        expect "look: two tries after SIGTERM, fails $fail" 0 "2" grep -c "simctl ui PHONE content_size small" calls
        expect "look: only the text size is tried again after SIGTERM, fails $fail" 0 "1" grep -c "simctl ui PHONE appearance dark" calls
        rm -f fail.content_size; echo small > PHONE.content_size
    done
    rm scene; echo once > fail.content_size; echo corrupt > bad.red; : > calls
    expect "look: a corrupt picture and a restore that fails once" 1 "cannot read a screenshot of iPhone 18" "${look[@]}"
    expect "look: text size restored after a corrupt picture" 0 "dark small" settings
    expect "look: two tries after a corrupt picture" 0 "2" grep -c "simctl ui PHONE content_size small" calls
    rm -f bad.red fail.content_size; echo small > PHONE.content_size

    # A screenshot that can't be read is neither yes nor no, in each place that asks
    local shot
    for shot in home red green blue; do
        echo corrupt > bad.$shot
        expect "look: a corrupt picture in place of $shot" 1 "cannot read a screenshot of iPhone 18" "${look[@]}"
        expect "look: settings restored after a corrupt $shot" 0 "dark small" settings
        rm bad.$shot
    done
    sed -i '' 's/"iPhone Duo","udid":"DUO","isAvailable":false/"iPhone Duo","udid":"DUO","isAvailable":true/' devices.json
    mv off.png kept; cp corrupt.png off.png
    expect "look: a display that can't be read" 1 "cannot read a screenshot of iPhone Duo (contact-sheet --unlit: exit code 2)" \
        "${look[@]}" --udid DUO
    expect "look: Duo's settings restored" 0 "dark small light extra-large" settings
    mv kept off.png

    # One lock for the user, whatever TMPDIR and XDG_CACHE_HOME are
    local lock="$HOME/Library/Caches/bloodkit/look.lock"
    echo kept > "$lock"; rm -f scene; touch hold; rc=0
    env TMPDIR="$PWD/tmp" "${look[@]}" --udid PHONE --out first.png > first.log 2>&1 & pid=$!
    until [[ -e scene ]] || ! kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
    : > calls
    expect "look: one at a time with another TMPDIR" 1 "another 'bk look' is running on PHONE (PID $pid)" \
        env BK_LOOK_LOCK_WAIT=1 TMPDIR="$PWD/tmp2" XDG_CACHE_HOME="$PWD/tmp2" "${look[@]}" --udid PHONE --out second.png
    expect "look: the second one leaves the simulator alone" 1 "" grep -E "simctl (ui|install|launch|terminate|io)" calls
    (sleep 0.5; rm hold) &
    expect "look: waits for a brief overlap" 0 "Contact sheet:" "${look[@]}" --udid PHONE --out queued.png
    wait "$pid" || rc=$?
    [[ "$rc" -eq 0 && -s first.png && ! -e second.png ]] || { echo "FAIL  look: the first of two, exit code $rc"; cat first.log; return 1; }
    expect "look: another TMPDIR after the first is done" 0 "Contact sheet: $PWD/second.png" \
        env TMPDIR="$PWD/tmp2" "${look[@]}" --udid PHONE --out second.png
    expect "look: settings restored after two looks" 0 "dark small" settings
    expect "look: the lock file is not emptied" 0 "kept" cat "$lock"
    expect "look: the lock's folder is private" 0 "700" stat -f %Lp "${lock%/*}"
    rm "$lock"; echo safe > victim; ln -s "$PWD/victim" "$lock"
    expect "look: a lock that is a link" 1 "must not be a link" "${look[@]}"
    expect "look: the link's file is untouched" 0 "safe" cat victim
    rm "$lock"

    # What bk.json gives to a build
    plutil -create xml1 app.entitlements
    expect "look: entitlements and another folder" 0 "Contact sheet: $PWD/other dir/look/contact-sheet.png" \
        "${look[@]}" --udid PHONE --entitlements app.entitlements --out-dir "other dir"
    expect "look: entitlements reach the signer" 0 "[--entitlements] [$PWD/other dir/look/ios-sim/entitlements.plist]" cat "other dir/look/build.log"
    mv scripts/build-ios.sh kept; print_arguments scripts/build-ios.sh
    expect "look: no app from the build" 1 "" "${look[@]}" --framework MediaPlayer --framework StoreKit --resource "a b" --out-dir forwarded
    expect "look: frameworks and resources reach the build" 0 \
        "[--framework] [MediaPlayer] [--framework] [StoreKit] [--resource] [a b] [--dev] [--sim] [--out-dir] [$PWD/forwarded/look]" \
        cat forwarded/look/build.log
    mv kept scripts/build-ios.sh

    expect "look: a failed build" 1 "the build failed" env BLOOD=/usr/bin/false "${look[@]}"
    [[ -z "$(ls build/look/*.png tmp/bk_look.* tmp2/* 2>/dev/null)" ]] || { echo "FAIL  look: left files behind"; return 1; }
}

# Exercise run and dev --once with a fake compiler, signer and simulator inventory.
test_simulators() {
    mkdir -p "$TMP/sims"
    cd "$TMP/sims"
    mkdir -p scripts bloodkit/{dev,ios} .blood/bin examples/rows100k
    cp "$ROOT/scripts/"{app-metadata.sh,build-ios.sh,dev.sh,dev_loop.py,bk_dev_ctl.py,bk_app.py,doctor.sh,bk_doctor.py,bk_warmup.py,diagnostics.py} scripts/
    cp "$ROOT/workspace.blood" .
    # These simulator fixtures have no host sources. The fake compiler only touches outputs.
    cat > scripts/bk_host_cache.py <<'PY'
from pathlib import Path
CACHE_ROOT = Path.home()
TARGETS = {}
def host_flags(*args): return []
def main(): return 0
PY
    echo 'name: "bloodkit"' > bloodkit/package.blood
    echo 'name: "rows100k"' > examples/rows100k/package.blood
    touch bloodkit/dev/{dev_hooks.blood.in,bloodkit_dev.m} bloodkit/ios/shaders_iossim.metallib
    print_arguments scripts/gen-entry.sh
    print_arguments scripts/compile-metallib.sh
    export PATH="$PWD/.blood/bin:$PATH" BLOOD=/usr/bin/true
    print_arguments .blood/bin/codesign
    cat > .blood/bin/xcrun <<'EOF'
#!/bin/bash
case "$*" in
    "-sdk iphonesimulator clang "*) touch "${!#}" && chmod +x "${!#}" ;;
    "simctl list devices available -j") cat devices.json ;;
    "simctl list runtimes"*) echo "iOS 27.0" ;;
    "simctl launch --terminate-running-process "*)
        # Signal the first frame so dev --once can finish.
        touch "$SIMCTL_CHILD_BK_DEV_DIR/ready"
        echo "app: $PPID" ;;
    "simctl "*) echo "$*" ;;
    "--sdk "*) exec /usr/bin/xcrun "$@" ;;
    *) exit 1 ;;
esac
EOF
    chmod +x .blood/bin/xcrun
    cat > devices.json <<'EOF'
{"devices":{
  "com.apple.CoreSimulator.SimRuntime.watchOS-28":[{"name":"Watch","udid":"WATCH","isAvailable":true,"state":"Booted"}],
  "com.apple.CoreSimulator.SimRuntime.tvOS-28":[{"name":"TV","udid":"TV","isAvailable":true,"state":"Booted"}],
  "com.apple.CoreSimulator.SimRuntime.visionOS-28":[{"name":"Vision","udid":"VISION","isAvailable":true,"state":"Booted"}],
  "com.apple.CoreSimulator.SimRuntime.iOS-28":[
    {"name":"BKCheck iPhone","udid":"CHECK","isAvailable":true,"state":"Booted"},
    {"name":"BKAll iPhone","udid":"ALL","isAvailable":true,"state":"Booted"},
    {"name":"Clone 1 of BKCheck iPhone 17","udid":"CLONE","isAvailable":true,"state":"Booted"},
    {"name":"Clone 2 of BKAll iPhone 17","udid":"CLONE2","isAvailable":true,"state":"Booted"},
    {"name":"iPad","udid":"PAD","isAvailable":true,"state":"Booted"},
    {"name":"iPhone Duo","udid":"DUO","isAvailable":true,"state":"Booted"},
    {"name":"iPhone Fold","udid":"FOLD","isAvailable":true,"state":"Booted"}],
  "com.apple.CoreSimulator.SimRuntime.iOS-26-9":[{"name":"iPhone 16","udid":"OLD","isAvailable":true,"state":"Booted"}],
  "com.apple.CoreSimulator.SimRuntime.iOS-26-10":[{"name":"iPhone 17","udid":"NEW","isAvailable":true,"state":"Shutdown"}]
}}
EOF
    # Change just the audio flag while reusing the dev bundle.
    local build=(./scripts/build-ios.sh --entry example.main --sim --dev)
    local plist="build/ios-sim/BloodKitApp.app/Info.plist"
    expect "default iOS build" 0 "Built sim bundle" "${build[@]}"
    expect "no default background modes" 1 "UIBackgroundModes" plutil -extract UIBackgroundModes raw "$plist"
    expect "enable background audio" 0 "Built sim bundle" "${build[@]}" --background-audio
    expect "background audio plist" 0 "OK" plutil -lint "$plist"
    expect "only audio mode" 0 '["audio"]' plutil -extract UIBackgroundModes json -o - "$plist"
    expect "audio mode string" 0 audio plutil -extract UIBackgroundModes.0 raw -expect string "$plist"
    expect "disable background audio" 0 "Built sim bundle" "${build[@]}"
    expect "no cached background modes" 1 "UIBackgroundModes" plutil -extract UIBackgroundModes raw "$plist"

    # Files for the bundle, frameworks for the linker and a layered icon
    local bundle="${plist%/*}"
    mkdir -p extra/sounds extra/more
    echo one > extra/words.txt; echo two > extra/sounds/hit.wav; echo three > extra/more/Words.txt
    expect "build with resources" 0 "Built sim bundle" "${build[@]}" --resource extra/words.txt --resource extra/sounds/
    expect "a file in the bundle" 0 one cat "$bundle/words.txt"
    expect "a folder in the bundle" 0 two cat "$bundle/sounds/hit.wav"
    echo four > extra/words.txt
    expect "build with a changed resource" 0 "Built sim bundle" "${build[@]}" --resource extra/words.txt --resource extra/sounds
    expect "the new file in the bundle" 0 four cat "$bundle/words.txt"
    expect "no folder in the folder" 1 "No such file" cat "$bundle/sounds/sounds/hit.wav"
    expect "build without resources" 0 "Built sim bundle" "${build[@]}"
    expect "no resource left behind" 1 "No such file" cat "$bundle/words.txt"
    expect "missing resource" 2 "there is no resource at extra/nope" "${build[@]}" --resource extra/nope
    expect "two resources with one name" 2 "two resources called 'Words.txt'" "${build[@]}" --resource extra/words.txt \
        --resource extra/more/Words.txt
    cp extra/words.txt extra/info.PLIST
    expect "resource in the place of Info.plist" 2 "can't be called 'info.PLIST'" "${build[@]}" --resource extra/info.PLIST
    cp extra/words.txt extra/bloodkitapp
    expect "resource in the place of the program" 2 "can't be called 'bloodkitapp'" "${build[@]}" --resource extra/bloodkitapp
    expect "framework that is no name" 2 "is no framework name" "${build[@]}" --framework "-lz"
    mkdir -p extra/Drop.icon
    expect "missing layered icon" 1 "there is no icon file" "${build[@]}" --icon extra/Nope.icon
    expect "layered icon without icon.json" 1 "no readable icon.json" "${build[@]}" --icon extra/Drop.icon

    # What the compiler is asked for
    print_arguments blood-args
    build=(env BLOOD="$PWD/blood-args" ./scripts/build-ios.sh --entry example.main)
    expect "iOS release optimization" 0 "[--release] [--opt] [3] [--lto] [off] [--target]" "${build[@]}"
    expect "small iOS optimization" 0 "[--release] [--opt] [z] [--lto] [full] [--target]" "${build[@]}" --small
    expect "dev iOS optimization" 0 "[--release] [--opt] [0] [--target]" "${build[@]}" --dev

    # bk puts $HOME/.blood/bin first. Keep every run inside the fixture.
    local run=(env HOME="$PWD" /bin/bash "$ROOT/bin/bk" run ios --entry example.main)
    local dev=(env HOME="$PWD" /bin/bash "$ROOT/bin/bk" dev ios --app examples/rows100k --once)
    expect_target() {
        local name="$1" id="$2"
        shift 2
        expect "run: $name" 0 "simctl launch $id " "${run[@]}" "$@"
        expect "dev: $name" 0 "($id)" "${dev[@]}" "$@"
    }
    expect_rejected() {
        local name="$1" error="$2"
        shift 2
        expect "run: $name" 1 "$error" "${run[@]}" "$@"
        expect "dev: $name" 1 "$error" "${dev[@]}" "$@"
    }
    expect "run ios without a UDID" 2 "--udid requires" "${run[@]}" --udid
    expect "run ios with an empty UDID" 2 "--udid requires" "${run[@]}" --udid ""
    expect "run ios with an option as UDID" 2 "--udid requires" "${run[@]}" --udid --sim
    expect "dev ios without a UDID" 2 "expected one argument" "${dev[@]}" --udid
    expect "dev ios with an empty UDID" 2 "--udid requires" "${dev[@]}" --udid ""
    expect_target "prefer booted ordinary iPhone over Fold" OLD
    expect_target "explicit iPhone" OLD --udid old
    expect_target "explicit iPad" PAD --udid pad
    expect_target "explicit Duo" DUO --udid dUo
    expect "run: explicit shutdown device" 0 "simctl bootstatus NEW -b" "${run[@]}" --udid new
    expect "dev: no fallback for shutdown device" 1 "NEW is not booted" "${dev[@]}" --udid new
    local id
    for id in CHECK ALL CLONE CLONE2 WATCH TV VISION UNKNOWN; do
        expect_rejected "no fallback for $id" "No available iOS simulator" --udid "$id"
    done
    bk doctor > doctor.log
    grep 'Booted Simulator:' doctor.log | sed 's/.*Booted Simulator: //' > booted
    diff -u - booted <<'EOF'
iPad (PAD)
iPhone Duo (DUO)
iPhone Fold (FOLD)
iPhone 16 (OLD)
EOF
    echo "ok    doctor lists every booted user iOS device"
    sed -i '' -E '/"udid":"(OLD|DUO|FOLD)"/s/Booted/Shutdown/' devices.json
    expect_target "prefer running iPad to booting iPhone" PAD
    expect "doctor warns with only iPad booted" 0 "No iPhone Simulator currently booted" bk doctor
    sed -i '' '/"udid":"PAD"/s/Booted/Shutdown/' devices.json
    expect "doctor recommends newest ordinary iPhone" 0 "available: iPhone 17 (NEW) (Shutdown)" bk doctor
    expect "doctor gives matching boot command" 0 "xcrun simctl boot NEW &&" bk doctor
    expect "run: boot newest ordinary iPhone" 0 "simctl bootstatus NEW -b" "${run[@]}"
    expect "dev: no booted user device" 1 "No booted iOS simulator" "${dev[@]}"
    sed -i '' 's/iPhone 16/iPad/;s/iPhone 17/iPad/' devices.json
    expect_rejected "no ordinary iPhone available" "No booted iOS simulator"
    expect "doctor falls back to Fold" 0 "available: iPhone Fold (FOLD) (Shutdown)" bk doctor

    cat > devices.json <<'EOF'
{"devices":{"com.apple.CoreSimulator.SimRuntime.watchOS-28":[
    {"name":"Watch","udid":"WATCH","isAvailable":true,"state":"Booted"}]}}
EOF
    expect_rejected "watch only" "No booted iOS simulator"
    expect "doctor ignores watchOS" 1 "No available iPhone Simulator device found" bk doctor

    cat > devices.json <<'EOF'
{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-28":[
    {"name":"iPhone 18","udid":"OFF","isAvailable":false,"state":"Booted"},
    {"name":"iPhone 19","udid":"MISSING","state":"Booted"}]}}
EOF
    expect_rejected "no available devices" "No booted iOS simulator"
    expect_rejected "explicit unavailable iPhone" "No available iOS simulator" --udid OFF
    expect "doctor ignores false and missing availability" 1 "No available iPhone Simulator device found" bk doctor
    : > devices.json
    expect "doctor warns on missing JSON" 0 "Cannot read iOS Simulator devices" bk doctor

    # Names can hide the device family or suggest a different model.
    cat > devices.json <<'EOF'
{"devices":{
  "com.apple.CoreSimulator.SimRuntime.iOS-28":[
    {"name":"QA iPhone 99","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPad-Pro","udid":"PAD","isAvailable":true,"state":"Booted"},
    {"name":"iPhone 98","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Duo","udid":"DUO","isAvailable":true,"state":"Booted"}],
  "com.apple.CoreSimulator.SimRuntime.iOS-27":[
    {"name":"iPhone 97","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-16","udid":"OLDER","isAvailable":true,"state":"Booted"},
    {"name":"Garden QA","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","udid":"GARDEN","isAvailable":true,"state":"Booted"}]
}}
EOF
    expect_target "rank renamed phones by device type" GARDEN
    sed -i '' '/"udid":"GARDEN"/!s/Booted/Shutdown/' devices.json
    bk doctor > doctor.log
    grep -q 'Booted Simulator: Garden QA (GARDEN)' doctor.log
    if grep -q 'No iPhone Simulator currently booted' doctor.log; then cat doctor.log; return 1; fi
    echo "ok    doctor recognizes renamed iPhone"
    sed -i '' '/"udid":"GARDEN"/s/Booted/Shutdown/; /"udid":"PAD"/s/Shutdown/Booted/' devices.json
    expect "doctor recognizes renamed iPad" 0 "No iPhone Simulator currently booted" bk doctor
}

print_arguments() {
    printf '#!/bin/bash\nprintf %%s "${0##*/}"; if [[ $# -gt 0 ]]; then printf " [%%s]" "$@"; fi; echo\n' > "$1"
    chmod +x "$1"
}

# None of them shares a workspace with another, so they run at the same time.
PIDS=()
for t in test_usage test_arguments test_settings test_git_app test_simulators test_look test_repo test_app test_app_names test_package_names test_broken_app test_metal_version; do
    ( "$t" ) > "$TMP/$t.out" 2>&1 &
    PIDS+=($!)
done
BAD=0
for pid in "${PIDS[@]}"; do wait "$pid" || BAD=1; done
cat "$TMP"/test_*.out
if [[ "$BAD" -ne 0 ]]; then echo "BK_CLI_FAIL"; exit 1; fi
echo "BK_CLI_PASS"
