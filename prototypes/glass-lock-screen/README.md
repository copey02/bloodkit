# Horizon

Horizon is a lock-screen design study over the Summit photograph. It has
no connection to macOS login, PAM, Keychain or the device lock screen.
Use the four on-screen demo buttons. Never enter a personal code.

![Horizon glass clock](captures/webgpu-dark-regular.png)

## Try it

- The top controls switch between Glass and Solid, cycle Thin, Bold and
  Heavy, change Light and Dark appearance and select Ultra Clear, Regular
  or Fully Tinted glass.
- The clock and date use local time. Weather, the avatar, messages and
  Now Playing are fixtures. Play and pause control a simulated progress
  indicator without audio. Select the message stack to fan it out. Where
  there is room the player moves up to make space for the older message.
- Choose **Unlock demo**. Tap **1 2 3 4** to reach **Demo unlocked**, then
  **Lock again** to reset. Four taps on **1** show the [retry animation](captures/webgpu-retry.png).
  The model keeps only a count and whether the sequence still matches.
  There is no editable credential field, persistence or network request.
- Controls light up as the pointer goes down and act on release. Slide off
  to cancel and back on to take the press again.
- Tab, Shift-Tab and the arrow keys move between controls, Return and Space
  press them, and Escape closes the keypad, then the messages. The browser
  pages also accept the digits 1 to 4.
- The unlock button grows into the keypad, and the clock changes weight, on
  critically damped springs that turn around from wherever they are. Keyboard
  changes land at once. Reduce Motion removes the travel and the retry shake.
- Short landscape views separate the clock and unlock area horizontally.
  A book fold places them on opposite pages. A tabletop fold puts the
  clock above the hinge. Compact layouts omit the media and preview if
  there is insufficient room. Wide desktops add the Summit host card.

## Rendering

The [Blood model](core/src/screen.blood) supplies the time, state and
[geometry](core/src/horizon.blood) to Apple and Wasm. Each clock glyph
carries a digit identifier and signed stroke width in the staged lens
parameters. [The outline generator](digits.py) flattens quadratic strokes
and supplies the same segments to Metal, WGSL and Canvas. Each pixel uses
the nearest stroke to calculate distance and the direction of refraction.
The silver clock material keeps more wallpaper detail than the controls.
Solid uses the same outlines with an opaque face.

The builder reads existing Chord, Glint and Summit inputs. It stages a
private workspace, shader adaptations and generated Apple host under
`build/glass-lock-screen/`. The generated module retains Chord's export
names. No shipping packages are modified.

## Run from the repository root

Use the pinned Blood toolchain, Python 3 and Node.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 -B prototypes/glass-lock-screen/build.py test
open build/glass-lock-screen/Horizon.html
```

Horizon.html and Inline.html open offline from disk. Append
`?renderer=canvas` to force software rendering or `?fold=book` or
`?fold=tabletop` to exercise synthetic folds. For embedding, serve the
generated stylesheet and module with a local JPEG.

```html
<link rel="stylesheet" href="./Horizon.css">
<div id="screen" style="position:relative;height:840px"></div>
<script type="module">
  import { mountChord } from "./Horizon.mjs";
  const demo = mountChord(document.querySelector("#screen"), {
    images: { Summit: "./Summit.jpg" }
  });
  // Call demo.close() when removing the host.
</script>
```

## Verification

The test build runs Blood check, lint, core tests, a zero-import Wasm
assertion and layout sweeps. The browser harness uses installed Chrome,
Playwright and pngjs. It opens both pages offline and refreshes the
[captures](captures). In each renderer and appearance it compares all
pixels of the opaque Summit card across the three clarity stops and
checks that the clock region changes. The retry capture fixes the test
clock briefly to sample the shake. It also measures the pixels around the
date, where a shade keeps white text at 4.5:1 or better over the sky.

```sh
tools=$(mktemp -d)
npm install --prefix "$tools" playwright pngjs
NODE_PATH="$tools/node_modules" node prototypes/glass-lock-screen/tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.
python3 -B prototypes/glass-lock-screen/build.py apple
cd build/glass-lock-screen/native
for scene in default clear tinted light light-clear light-tinted solid \
    entry entry-light messages messages-light open open-light-clear; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Pending on an unlocked Mac are native `bk look`, VoiceOver, animation,
clock legibility, enlarged text and contrast checks on Mac, iPhone, iPad
and folded/unfolded Duo in supported orientations. Pixel comparisons and
synthetic fold captures cover the web renderers only.
