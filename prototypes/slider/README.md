# Glass slider

Lumen is a small photo editor for trying one Blood slider on Mac, iOS and the web. The [Headlands print](../composer/Headlands.jpg) reacts while you drag. You can also open or drop a local photo. The editor leaves the source file untouched.

| Mode | Try it |
| --- | --- |
| Continuous | Adjust exposure and saturation. Hold Shift or drag 64 points above the track to scrub at one fifth of the usual speed. |
| Stepped | Move the temperature by 250 K per tick. A small dead band keeps it steady between ticks. On iOS each new tick requests a haptic. |
| Range | Move the black or white point over the source histogram, or grab the selected span to move both. The handles stay at least 48 levels apart. |

Changes carry between modes. The demo starts at levels 14–241 so the selection can move in either direction. Reset adjustments returns to 0–255 and neutral exposure, saturation and temperature. Customize glass changes the control independently. Copy style returns a `slider.Style` literal, including the accent.

## Run

Start at the repository root with Python 3 and the Blood compiler pinned in [workspace.blood](workspace.blood). Apple builds also need Xcode and the Metal toolchain.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 prototypes/slider/build.py web
open build/slider/Slider.html

python3 prototypes/slider/build.py mac
open build/slider/native/build/Lumen.app

python3 prototypes/slider/build.py ios
# Set UDID to a booted simulator listed by ./bin/bk doctor.
xcrun simctl install "$UDID" build/slider/native/build/ios-sim/Lumen.app
xcrun simctl launch "$UDID" dev.bloodkit.slider
```

The full-window `Slider.html` and compact `Inline.html` run offline. Each contains the Wasm module, shader and artwork. Use `?v=2` or `?v=3` to open on Stepped or Range. The web tuner shows the active renderer and includes slow playback. If clipboard access is unavailable, Copy style selects the text for manual copying.

On Mac and web, 1, 2 and 3 switch modes. Tab to a thumb and press an arrow to adjust it. Escape cancels the current gesture. The web preview also supports Home, End, Page Up, Page Down and R to replay a drag without keeping the change.

## Use the shared core

Keep a [State](core/src/input.blood) and a [Motion](core/src/motion.blood) per slider. The core has no platform dependencies. Specify equal intervals with `steps`, or leave it at zero for continuous values. `min_gap` uses the same units as the bounds and rounds up to a whole interval for stepped ranges.

```blood
let spec = slider.Spec { max: 255.0, steps: 255u32, range: true, min_gap: 48.0 }
let state = slider.State.new(spec, slider.Values { low: 14.0, high: 241.0 })
let motion = slider.Motion {}
let style = slider.Style { thumb: 26.0, track: 6.0, accent: 0x007AFFu32 }
let rail = slider.measure(370.0, style)
let _ = state.handle(rail, .Down(slider.Point { x: 40.0 }))
let _ = state.handle(rail, .Move(slider.Point { x: 90.0 }))
let frame = slider.frame(mut motion, state, rail, style, 16.67, false)
let changed = state.handle(rail, .Up(slider.Point { x: 90.0 }))
```

- Positions are in points relative to the 48-point rail, measured from the leading edge. Mirror coordinates once in a right-to-left host. Use raw positions outside the rail for elastic ends and fine adjustment.
- Draw `state.preview` during a gesture. `state.value` changes on commit. A true return from `handle` signals one changed value. Send `.Cancel` on interruption and `.Nudge(.High, 1i32)` for a one-step upper-thumb increment.
- Pass elapsed milliseconds and the reduced motion preference to `slider.frame`. The thumb position follows input directly. Only request another animation frame while `frame.moving` is true.
- A range needs enough space for two accessible targets. The Apple example allocates two adjustable regions at least 44 points wide. Each has its own label and committed value.

### Apple

[The app](apple/draw.blood) uses AppKit or UIKit for the shell, menus, image selection and settings. [The canvas adapter](apple/surface.blood) passes the shared frame to [Metal](apple/lens.metal). The shader evaluates the track at the refracted sample point, so the fill and ticks bend under the thumb. The histogram samples decoded pixels once per image texture. Reduced transparency and increased contrast use solid surfaces and outlined handles.

`build.py apple` generates a disposable `bk new` workspace under `build/slider/native` and runs the shader compiler. It stages the adapter, texture hook, accessibility events and shader changes in that copy. Edit the files here and rerun the builder. The installed packages and generated app templates stay unchanged.

### Web

[The Wasm bridge](web/bridge.js) holds an independent instance of the control state per rail. [mountSlider](web/slider.js) handles pointer capture, cancellation, keyboard events and one native range input per thumb. Its `paint` callback receives the measured frame. [The editor](web/editor.js) supplies a WebGPU renderer and a Canvas fallback for viewers without WebGPU. The cutoff histogram, file picker and photo adjustments belong to the example.

### Stock Blood UI

Add the `core` and `compat` packages to a workspace and depend on `slider` and `glass` alongside `ui`. The [compatibility adapter](compat/src/glass.blood) accepts the same arguments as the pinned `ui.kit.slider`. It preserves the action key, 24-point height, rounding, keyboard bindings and disabled state.

```blood
let spec = ui.kit.SliderSpec { max: 100.0, step: 5.0, width: 240.0 }
glass.slider(mut v, "gain", "Gain", gain, spec, .Dark) { n => .SetGain(n) }
```

Use `glass.styled_slider` with a copied style for a 48-point row and a wider thumb.

```blood
glass.styled_slider(mut v, "gain", "Gain", gain, spec, .Dark,
    slider.Style { thumb: 28.0, refraction: 0.75, accent: 0xEF702Fu32 }) { n => .SetGain(n) }
```

The stock single-value callback sends changes as they happen and uses Blood UI's glass material. The shared core and Apple and web adapters support separate preview and commit, dragging the interval and the custom refracting lens.

## Verify

```sh
python3 prototypes/slider/build.py test
python3 prototypes/slider/build.py compat
# Optional browser checks need installed Chrome and Playwright resolvable by Node.
node prototypes/slider/tests/browser.cjs

python3 prototypes/slider/build.py apple
cd build/slider/native
./bin/bk lint
./bin/bk test
./bin/bk check
./bin/bk audit --notes
./bin/bk audit --stress --notes
./bin/bk look mac --scene range
./bin/bk look mac --scene settings --surface sheet
CODESIGN_IDENTITY=- ./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The test target checks the portable Blood workspace, builds both web pages and exercises the Wasm interface with Node. The compatibility target runs paired stock and glass calls in headless UI scenes. Apple scene names are `continuous`, `stepped`, `range` and `settings`.
