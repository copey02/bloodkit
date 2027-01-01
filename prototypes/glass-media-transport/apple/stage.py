"""Extend Cadence's generated BloodKit host. Never edit the source library."""
from pathlib import Path
import json
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-media-transport/native"
BASE = HERE.parent / "media-transport"
CADENCE = runpy.run_path(str(BASE / "apple/stage.py"))
replace = CADENCE["replace"]


def host(kit, audio):
    # The Cadence hooks install the fold observer, safe-area bleed, AX
    # bridge, lens shader, play morph, simulator probe and window cleanup.
    # Redirect this private runpy instance to the Mini staging directory.
    CADENCE["geometry"].__globals__["NATIVE"] = NATIVE
    for hook in ("geometry", "hardware", "controls", "playback", "metal"):
        CADENCE[hook](kit)

    # Like Loom, hide the status-bar tap helper's scroll indicator from
    # VoiceOver. The one-point view still handles scroll-to-top taps.
    root = kit / "ios/private/22_root_controller_and_scene.inc"
    marker = "    _scrollToTopSentinel.isAccessibilityElement = NO;"
    replace(root, marker, marker + "\n    _scrollToTopSentinel.accessibilityElementsHidden = YES;")
    keys = kit / "src/ui_runtime_events.blood"
    marker = '    else if kc == 43u32 { "," }'
    replace(keys, marker, marker + '\n    else if kc == 47u32 { "." }\n    else if kc == 29u32 { "0" }')
    hid = kit / "ios/private/20_control_sync_and_events.inc"
    marker = "                case UIKeyboardHIDUsageKeyboardV: code = 9; break;"
    codes = [("E", 14), ("S", 1), ("J", 38), ("K", 40), ("Period", 47), ("Comma", 43), ("0", 29)]
    replace(hid, marker, "\n".join(f"                case UIKeyboardHIDUsageKeyboard{k}: code = {n}; break;"
                                  for k, n in codes))
    # UIKit routes hardware shortcuts through the app menu first. Map
    # Blood's names to real key inputs there, keeping its focus checks.
    menu = kit / "ios/private/16_context_menus_and_keyboard.inc"
    marker = "        UIKeyModifierFlags mods = bk_key_mods(c.mods);"
    replace(menu, marker, """        NSString *navigation = @{
            @"left": UIKeyInputLeftArrow, @"right": UIKeyInputRightArrow,
            @"up": UIKeyInputUpArrow, @"down": UIKeyInputDownArrow,
            @"home": UIKeyInputHome, @"end": UIKeyInputEnd, @"space": @" "
        }[key];
        if (navigation) key = navigation;
""" + marker)
    replace(menu, "            k.wantsPriorityOverSystemBehavior = NO;",
            "            k.wantsPriorityOverSystemBehavior = navigation != nil;")
    replace(kit / "mac/bloodkit_audio.m", (BASE / "apple/audio.inc").read_text(), audio)
    marker = "pub extern service BkHost {"
    replace(kit / "src/ffi.blood", marker, marker + '\n    fn cadence_rate(id: u32, rate: f32) = "bk_cadence_rate"')
    old = (BASE / "apple/input.blood").read_text()
    replace(kit / "src/deck_input.blood", old, old[:old.index("@derive(Eq)")] + (SRC / "input.blood").read_text())

    target = kit / "src/deck_surface.blood"
    old = (BASE / "apple/surface.blood").read_text()
    symbols = old[:old.index("priv fn deck_timeline")]
    replace(target, old, symbols + (SRC / "surface.blood").read_text())
    replace(target, "radius: f32, lift: f32)", "radius: f32, lift: f32, opacity: f32 = 1.0)")
    replace(target, "z: UI_MODE_LIQUID_GLASS, w: 1.0", "z: UI_MODE_LIQUID_GLASS, w: opacity")


def stage(packages, target, audio):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "CadenceMini", "dev.bloodkit.cadencemini", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "cadence_mini"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    track = json.dumps((BASE / "art/Pacific.json").read_text(), ensure_ascii=False)
    (app / "src/recording.blood").write_text("namespace cadence_mini\n\nfn recording() -> str { " + track + " }\n")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "transport", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "transport" }, Dep { name: "mini" }'
    replace(app / "package.blood", "deps: [", "deps: [" + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    media.mkdir(exist_ok=True)
    for name in ("Original.mp3", "Air.mp3", "Pacific.jpg"):
        shutil.copy2(BASE / "art" / name, media)
    shutil.copy2(HERE / "art/BlueHour.jpg", media)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    host(kit, audio)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
