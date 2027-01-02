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
- Select Light or Dark and Ultra Clear, Regular or Fully Tinted in the browser. Open the sliders for the individual optics, geometry, accent and motion controls. The Apple app follows system appearance and uses continuous Tint and Blur sliders. Its Progress slider applies on confirmation. Cancel keeps the current transfer.
- The demo does not use a microphone or network. Storage, signal levels and timing are synthetic.

## Isolation

The builder imports Halo's staging functions and copies the original packages into the ignored build tree. It applies Gauge's Blood and adapter changes there. The Metal, WebGPU and Canvas renderers reuse the existing glass optics. No generated application, shader library or Wasm binary belongs in source control. The native package retains its internal name `halo` with display name Gauge and bundle identifier `dev.bloodkit.gauge`.

## Reproduce the checks

```sh
python3 -B build.py test
npm install --prefix ../../build/glass-progress-gauge/tools playwright pngjs
export NODE_PATH="$PWD/../../build/glass-progress-gauge/tools/node_modules"
node tests/browser.cjs
```

The test build checks and lints the staged workspace, runs core and example tests, verifies zero Wasm imports and sweeps geometry, semantic targets and fold clearances. Chrome must be installed with WebGPU available. The browser suite opens the full demo offline on each backend, compares the complete opaque host with overlays hidden, samples the exposed edge with overlays visible and checks that the panel changes between presets and appearances. It regenerates [36 PNGs](captures/) including phone and simulated book and tabletop layouts.

```sh
python3 -B build.py apple
cd ../../build/glass-progress-gauge/native
./bin/bk check
./bin/bk lint
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
```

The native adapter uses the unfolded trait and estimates a 12-point fold at the viewport midpoint. Web hosts can supply the hinge rectangle. The stress audit checks layout and controls without reporting text measurements. Native screen inspection with bk look, actual fold and rotation transitions, Metal pixel comparisons and VoiceOver traversal still require an unlocked session.
