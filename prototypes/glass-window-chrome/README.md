# Cascade

A desktop window study over the Drift photograph. The window, library and
snap zones live entirely inside the demo. Close, Minimize and Share do not
control system windows, read personal files or transmit data.

![Cascade in Light mode](captures/webgpu-light-regular.png)

## Explore

- Hover the traffic lights to reveal their glyphs. Rest on green for a third
  of a second, or select it, to open **Move & Resize**. Passing over it opens
  nothing. A menu opened by resting closes shortly after the pointer leaves,
  and one opened by a click stays. Point to a layout to preview its destination,
  then select it to apply. Try a half, Fill, Center or any quarter.
  **Return to Previous Size** swaps the last two placements and is
  dimmed until the window has moved. Escape closes the menu, then the search. Close and Minimize hide the sample window until **Reopen**.
- Use the workbench above the window to toggle active state, Light/Dark and
  Ultra Clear, Regular or Fully Tinted glass. Inactive lights are gray.
- Select a sidebar location to reorder the sample collection. Back and
  Forward walk the visited locations. Switch between list
  and grid, or search for **Kyoto**. Share
  says so where the settings sit, and does nothing else.
  The list scrolls by row beneath a fixed toolbar.
- Controls light up as the pointer goes down and act when it comes up. Slide
  off to cancel, slide back to re-arm. A finger scrolls the library by rows.
- Arrow keys move through the layouts, and Return or Space applies one.
- The window, its sidebar and the layout preview glide on critically damped
  springs and can turn around midway. Keyboard changes, Reduce Motion and
  resizing the host skip the movement.
- Compact windows collapse the sidebar and progressively omit lower-priority
  actions. Book and tabletop folds separate the sidebar from the library.
  Placement is relative to each available pane. A minimum window size keeps
  the controls usable when a literal quarter would be too small.

The [Blood state](core/src/studio.blood) shares [placement and preview
geometry](core/src/layouts.blood) across the renderers. The [chrome](core/src/chrome.blood)
uses a 16-point frame radius, 52-point toolbar, 36-point action plates
and 14-point traffic lights on a 23-point pitch. The native adapter groups
the three lights in a single accessibility target for Move & Resize and
uses the pointer location to distinguish each light. The browser exposes
three separate buttons. The popover has its own rendering layer and hit map.

## Build from the repository root

Use the pinned Blood compiler, Python 3 and Node. Staging reads Chord,
Glint, Quill and existing artwork. Generated code and host adaptations
stay under the ignored build directory. The module retains the staging
helper’s export names.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 -B prototypes/glass-window-chrome/build.py test
open build/glass-window-chrome/Cascade.html
```

Both Cascade.html and Inline.html work offline from disk. Append
`?renderer=canvas` to force software rendering and `?fold=book` or
`?fold=tabletop` to try a synthetic hinge. To embed, serve Cascade.css
and Cascade.mjs beside the host page, with the ten JPEGs listed in
[the builder](build.py) in an art directory.

```html
<link rel="stylesheet" href="./Cascade.css">
<div id="stage" style="position:relative;height:900px"></div>
<script type="module">
  import { mountChord } from "./Cascade.mjs";
  const names = "Lift Pond Coast River Willow Summit BlueHour Drift Nettle Trails";
  const images = Object.fromEntries(names.split(" ").map(n => [n, "./art/"+n+".jpg"]));
  const demo = mountChord(document.querySelector("#stage"), { images });
  // Call demo.close() when removing the host.
</script>
```

## Verification

The test build runs Blood check, lint, core tests and the import-free Wasm
geometry sweep. The browser harness uses installed Chrome, Playwright and
pngjs. It opens both demos offline and regenerates the [captures](captures).
For each renderer and appearance it compares the entire opaque Pacific
Drift card across three clarity stops and checks that the sidebar changes.

```sh
tools=$(mktemp -d)
npm install --prefix "$tools" playwright pngjs
NODE_PATH="$tools/node_modules" node prototypes/glass-window-chrome/tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.
python3 -B prototypes/glass-window-chrome/build.py apple
cd build/glass-window-chrome/native
for scene in default clear tinted light light-clear light-tinted grid grid-light \
    inactive inactive-light search search-light left; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

The `menu` scene opens the popover for captures. It is left out above because
the audit flattens the popover and the library beneath it into one layer and
reports them as overlapping.

Native visual verification remains pending. Check `bk look`, VoiceOver,
pointer and touch behavior, thumbnail layering, enlarged text and contrast
on Mac, iPhone, iPad and folded/unfolded Duo in supported orientations.
Browser fold captures and pixel comparisons cover web rendering only.
