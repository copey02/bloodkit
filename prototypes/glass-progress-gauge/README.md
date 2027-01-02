# Gauge

A local satellite downlink dashboard built on the [Halo progress prototype](../progress-gauge/README.md). Terrain, weather and infrared each occupy 1 GB of the simulated 3 GB buffer. The segmented strip shows the share stored by each channel and the capacity still available.

![Dial and live signal on dark glass](captures/webgpu-dark-live.png)

## Try it

Run these commands from this directory with Blood 0.0.25, Node and Python 3 on PATH.

```sh
python3 -B build.py web
open ../../build/glass-progress-gauge/Progress.html
open ../../build/glass-progress-gauge/Inline.html
```

Both pages run offline. Append `?renderer=canvas` to force software rendering. The build also produces Halo.mjs and Halo.css for the original host API.

- **Rings** compares three channels. **Dial** tracks the aggregate through a 270° arc with highlighted end caps and fixed-width digits. The pill beneath it displays simulated signal levels. **Orbit** previews continuous motion.
- Scrub the buffer to seek and pause. **Resume** shows indeterminate bars while connecting, then streams simulated telemetry. Pause, interrupt the link, retry, finish or reset without leaving the dashboard.
- Point at a control to brighten it. It lights more while pressed, acts on release and cancels when you slide off. The charts cross-fade while one center plate and number travel between them. The bars glide into the connecting sweep and back out. All of it can turn around midway.
- A symbol without a caption shows its name after half a second, then at once for its neighbors. With the keyboard it shows at once.
- Tab moves between controls. Arrows, Home and End change the chart. Return or Space activates a button and Escape leaves it. Keyboard changes land at once, and Reduce Motion removes the travel.
- Select Light or Dark and Ultra Clear, Regular or Fully Tinted in the browser. Open the sliders for the individual optics, geometry, accent and motion controls. The Apple app follows system appearance and uses continuous Tint and Blur sliders. Its Progress slider applies on confirmation. Cancel keeps the current transfer.
- The demo does not use a microphone or network. Storage, signal levels and timing are synthetic.

## Dynamic Type

The dashboard follows the text size. Up to the largest standard size it keeps its layout and every text grows, the number in the ring too. At the accessibility sizes, or where the dashboard has no room, the gauge gets a card of its own with the value and caption beside or beneath it. A second card holds everything else in full-size text: the status, the three channels, the views and every action by name. Swipe or use the two arrow buttons to turn its pages. Wide windows put the cards side by side and folds put them on either side of the hinge. In a small window the gauge moves into the pages. The default size looks exactly as before, and smaller text only makes the text smaller.

## Isolation

The builder imports Halo's staging functions and copies the original packages into the ignored build tree. It applies Gauge's Blood and adapter changes there. The Metal, WebGPU and Canvas renderers reuse the existing glass optics. No generated application, shader library or Wasm binary belongs in source control. The native package retains its internal name `halo` with display name Gauge and bundle identifier `dev.bloodkit.gauge`.

## Reproduce the checks

```sh
python3 -B build.py test
npm install --prefix ../../build/glass-progress-gauge/tools playwright pngjs
export NODE_PATH="$PWD/../../build/glass-progress-gauge/tools/node_modules"
node tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.
```

The test build checks and lints the staged workspace, runs core and example tests, verifies zero Wasm imports and sweeps geometry, semantic targets and fold clearances. Chrome must be installed with WebGPU available. The browser suite opens the full demo offline on each backend, compares the complete opaque host with overlays hidden, samples the exposed edge with overlays visible and checks that the panel changes between presets and appearances. It also covers press, slide-off, names, cross-fades and keys, and measures text contrast at 4.5:1 or better. It regenerates [44 PNGs](captures/) including phone and simulated book and tabletop layouts.

```sh
python3 -B build.py apple
cd ../../build/glass-progress-gauge/native
./bin/bk check
./bin/bk lint
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
for scene in default default-clear default-tinted dial dial-clear dial-tinted \
    orbit error complete connecting name name-clear settings; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --stress --no-cache --notes
done
```

The native adapter uses the unfolded trait and estimates a 12-point fold at the viewport midpoint. Web hosts can supply the hinge rectangle. The stress audit checks layout and controls without reporting text measurements. Native screen inspection with bk look, actual fold and rotation transitions, Metal pixel comparisons and VoiceOver traversal still require an unlocked session.
