# Harbor

An offline desktop workbench over the Blue Hour photograph. The Dock and
menu bar control sample apps inside the canvas. They never launch software,
open personal files, change the Mac’s Dock or empty the system Trash.

![Dock magnification](captures/webgpu-wave.png)

## Explore

- Hover an icon and it swells with its neighbors. The sides of their hit
  targets stay fixed and the tops follow the icons up. Its name appears after half a second, then the neighbors
  answer at once. Select Mail or Chat to clear its badge. An app that was
  not running bounces as it opens. Downloads and Trash are simulated.
- Menus open as the mouse button goes down. Let go on a command to pick it
  in one motion, or click and then choose. An open menu follows the pointer
  along the menu bar. Resting on **File → Open Recent** opens it, and
  crossing another row on the way over does not close it. A narrow window
  shows one menu at a time and offers **Back**.
- Use **View → Magnification** to switch the wave off. The appearance and
  clarity pills cycle Light/Dark and Regular, Fully Tinted and Ultra Clear.
  The first menu quits the sample app and returns to Harbor.
- Controls light up as the pointer goes down and act on release. Slide off
  to cancel and back on to take the press again.
- Tab, Shift-Tab and arrows move between controls. In a menu, up and down
  choose, left and right change menu or enter the submenu, Return picks and
  Escape closes one level. Keyboard changes land at once.
- Magnification, menus and labels ride critically damped springs that turn
  around from wherever they are. Reduce Motion removes them and the bounce.
- The clock uses local time. Wi-Fi and battery are decorative. Shortcut
  hints follow desktop conventions. System shortcuts such as ⌘Q remain
  owned by the host. Use the on-screen menu for the simulated Quit command.

The [state model](core/src/desktop.blood), [Dock](core/src/dock.blood) and
[menus](core/src/menubar.blood) produce a shared frame and accessibility
targets. Narrow layouts drop lower-priority menu titles and Dock icons to
preserve 44-point controls. A book fold puts the Dock to the right. A
tabletop fold puts it below the hinge. Short landscape views hide the
Dock while a menu is open if both cannot fit.

## Run from the repository root

Use the pinned Blood compiler, Python 3 and Node. The staging helper reads
Chord, Glint and the existing Blue Hour artwork. It writes only to the
ignored build directory. The generated Apple adapter caps SF Symbol size
to keep optical overshoot inside its 44-point clip. Package names and web
exports retain Chord's staging conventions.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 -B prototypes/glass-dock-menubar/build.py test
open build/glass-dock-menubar/Harbor.html
```

Harbor.html and Inline.html open offline. Use `?renderer=canvas` for
software rendering and `?fold=book` or `?fold=tabletop` for synthetic folds.
To embed, serve the generated module and stylesheet alongside a local JPEG.

```html
<link rel="stylesheet" href="./Harbor.css">
<div id="desktop" style="position:relative;height:760px"></div>
<script type="module">
  import { mountChord } from "./Harbor.mjs";
  const desktop = mountChord(document.querySelector("#desktop"), {
    images: { BlueHour: "./BlueHour.jpg" }
  });
  // Call desktop.close() on removal to release the renderer and timer.
</script>
```

## Verification

The test target runs Blood check, lint, core tests and the import-free Wasm
sweep, including fixed hit boxes, magnification, bounce and fold bounds.
The Chrome harness needs installed Chrome, Playwright and pngjs. It runs
offline and regenerates the [captures](captures). In each appearance and
renderer it compares the full opaque Blue Hour card across the three clarity
stops and separately verifies that the Dock glass changes. It also measures
the menu bar, where a shade keeps white text at 4.5:1 or better.

```sh
tools=$(mktemp -d)
npm install --prefix "$tools" playwright pngjs
NODE_PATH="$tools/node_modules" node prototypes/glass-dock-menubar/tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.
python3 -B prototypes/glass-dock-menubar/build.py apple
cd build/glass-dock-menubar/native
for scene in default clear tinted light light-clear light-tinted wave \
    wave-light file file-light submenu submenu-light view about about-light; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Pending on an unlocked Mac are native `bk look`, VoiceOver, keyboard
interaction, bounce and pointer tracking, contrast and enlarged text
on Mac, iPhone, iPad and folded/unfolded Duo in supported orientations.
Browser captures and pixel comparisons only cover web rendering.
