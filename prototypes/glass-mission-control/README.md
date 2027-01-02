# Vantage: Mission Control

Liquid Glass versions of Mission Control, the `⌘Tab` app switcher and App Exposé, over one photograph. The windows, apps, Spaces and badges are samples held in memory. It doesn't control real windows or replace the system shortcuts.

This is a different prototype from the one in `prototypes/sidebar-inspector`, which is also called Vantage. This app's bundle ID is `dev.bloodkit.vantage-spaces`, so both can be installed.

![Mission Control on a live Mac window](captures/native-mac-default.png)

## Controls

The bar at the bottom switches between the three modes, Light and Dark, and Ultra Clear, Regular and Fully Tinted glass.

- **Mission Control.** Click a window to choose it, then click it again to focus it or click a Space to move it there. You can also drag a window onto a Space. `+` adds a Space, up to six. Point at an added Space and use `×` to close it; its windows move to another Space.
- **App Switcher.** Left and Right, Up and Down, or Tab and Shift-Tab change the app. Return opens its windows. `H` hides it and `Q` quits it. Reopen brings back the last app you quit.
- **App Windows.** Shows one app's windows, with its minimized windows on a shelf. Select one on the shelf to restore it. Up and Down change the app.
- Escape steps back. Arrow keys move between windows and Tab reaches every control.

The buttons say `⌘H` and `⌘Q`, but the prototype listens for `H` and `Q` alone. The system and the browser keep the Command versions.

Wide windows show the full strip of live Space thumbnails. Tablets use one large window with the others beside it. Phones, short windows and folded panes use a deck of cards that you swipe, and name the Spaces in a row of pills. Book and tabletop layouts keep clear of the hinge.

[Switcher](captures/webgpu-switcher-dark-regular.png) · [White icons on Light, Fully Tinted](captures/native-mac-light-tinted-switcher.png) · [App windows](captures/native-mac-windows.png) · [iPhone and Duo sizes](captures/native-iphone-host-default.png)

## Glass

Glass samples the photograph only, so a window that passes behind a panel isn't refracted in it. The Spaces strip, switcher, app banner, shelf and control bar are glass. Window miniatures, captions and the status card are opaque. The photograph outside the panels is the same, byte for byte, at every clarity setting.

Text and controls keep a fixed size and don't follow Dynamic Type.

## Embed

Build first. Copy `Vantage.mjs` and `Vantage.css` from `build/glass-mission-control`, and the six photographs from the folders listed below, next to the page. The host needs a position and a height.

```html
<link rel="stylesheet" href="./Vantage.css">
<div id="desktop" style="position:relative;height:720px"></div>
<script type="module">
  import { mountChord } from "./Vantage.mjs"
  const names = ["Stillwater", "Tide", "Switchback", "Pacific", "Coast", "Beacon"]
  const desktop = mountChord(document.querySelector("#desktop"), {
    images: Object.fromEntries(names.map(name => [name, `./${name}.jpg`]))
  })
  addEventListener("pagehide", () => desktop.close())
</script>
```

Stillwater, Tide and Switchback are in `prototypes/sidebar-inspector/art`. Pacific is in `media-transport/art`, Coast in `glass-date-picker/art` and Beacon in `glass-split-inspector/art`.

## Run and verify

Run these from the repository root with the pinned Blood toolchain and Node. The browser tests also need Chrome and the Node modules playwright and pngjs.

```sh
python3 -B prototypes/glass-mission-control/build.py test
(cd build/glass-mission-control/source && BLOOD_NO_VERDICT_CACHE=1 blood test core)
node prototypes/glass-mission-control/tests/browser.cjs
```

Pass `WebGPU` or `Canvas` to the browser script to run one renderer. It writes 72 pictures to `build/glass-mission-control/captures`; a selection is in `captures` here. Open `Vantage.html` in `build/glass-mission-control`. Add `?renderer=canvas` for the software path, or `?fold=book` or `?fold=tabletop` for a simulated hinge. `?scene=` takes the scene names below.

The Wasm sweep checks target sizes, collisions, viewport bounds and the hinge, including while windows are moving.

The native app is staged from `bk new`. Scene names combine `switcher`, `windows`, `full`, `chosen`, `empty`, `light`, `clear` and `tinted`.

```sh
python3 -B prototypes/glass-mission-control/build.py apple
cd build/glass-mission-control/native
for scene in default chosen full empty clear tinted light light-clear light-tinted \
  switcher switcher-clear light-clear-switcher light-tinted-switcher \
  windows windows-clear light-windows light-clear-windows light-tinted-windows; do
  BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk look mac --scene switcher
```

## Live checks

Checked on an unlocked Mac: `bk look mac` at 700 and 1280 points wide, real presses in all three modes, and the macOS accessibility tree that VoiceOver reads.

The iPhone captures come from BloodKit's UIKit host running on the Mac at iPhone and Duo sizes, not from a simulator. Still to do: `bk look ios` on iPhone and Duo simulators, fold transitions, touch on a device, and listening to VoiceOver on both platforms. The book and tabletop captures use a simulated hinge.
