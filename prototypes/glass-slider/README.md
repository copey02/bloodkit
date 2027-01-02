# Dial

Dial is an isolated photo editor and trim-control prototype. It extends Lumen's Blood slider model with a switch, a center detent, two precision levels and a pressed glass lens. The editor changes a local preview. Trim demonstrates a timeline around a zero point and does not encode media.

## Run offline

From this directory, use the workspace's Blood 0.0.25 compiler, Python 3 and Node.

```sh
python3 -B build.py test
open ../../build/glass-slider/Slider.html
```

The build writes full-window Slider.html and compact Inline.html. Both include the Wasm, artwork and shader. Add `?canvas` to force software drawing or `?v=4` to start on Trim. Drop a local photo or choose one from the toolbar.

- **Continuous** adjusts exposure and saturation. Exposure snaps to the midpoint within five points. Fine scrubbing releases that detent.
- **Stepped** adjusts temperature in 250 K intervals. A dead band at each step prevents repeated feedback near a boundary.
- **Range** edits black and white points on a histogram of the source. Drag between handles to translate the whole interval.
- **Trim** adjusts a bipolar interval, brightness and the switch that previews the original photo. The switch has a 54 × 24 pt track on desktop and 64 × 28 pt on touch, inside a 48 pt high interaction region.

Wide steps and a pointer reset glide on a critically damped spring. Keys always land at once. The ends give up to 18 points and settle back. A switch forgives a wobbly click, and a press that slides off above or below it changes nothing. Controls without a caption show their name after 500 ms, and at once for their neighbors or with the keyboard.

Press and drag to expand a white thumb into a lens. Hold Shift or move at least 64 pt vertically away from the track for one-fifth speed. At 128 pt the speed drops to one-twentieth. Use arrows for one increment, Shift with arrows for ten, Home or End for the accessible bounds, and Escape to cancel. Reduced Motion follows the pointer without stretching. The web tuner offers three clarity presets, custom optics, spring timing, accent and **Copy Blood initializer**.

## Embed in Blood

Add core as a workspace member and `Dep { name: "dialkit" }` to the app package. The following example runs in core/src/tests.blood.

```blood
test "embed a bipolar trim control" {
    let spec = dialkit.Spec { min: -30.0, max: 30.0, range: true, min_gap: 12.0 }
    let state = dialkit.State.new(spec, dialkit.Values { low: -18.0, high: 15.0 })
    let style = dialkit.Style { refraction: 0.9 }
    let rail = dialkit.measure(344.0, style)
    let motion = dialkit.Motion {}
    let _ = state.handle(rail, .Down(dialkit.Point { x: 82.0 }))
    let f = dialkit.frame(mut motion, state, rail, style, 100.0, false)
    assert(f.low.lift > 0.5)
}
```

Keep one State and Motion per control. Feed local leading-edge points to handle. Draw preview during capture and persist value on a true return. Pass Cancel on interruption. Supply elapsed milliseconds to frame until moving becomes false. Use switch_rail with a toggle spec for the binary case.

## Embed on the web

Link the generated Dial.css and bundle Dial.mjs. The module includes import-free Wasm. Place a rail host over a readable, centered, object-fit cover image.

```js
import {mountDial} from "./Dial.mjs";
const dial = await mountDial(document.querySelector("#rail"), document.querySelector("img"), {
  label: "Exposure",
  spec: {min: -2, max: 2, low: 0, center: true},
  format: n => n.toFixed(2) + " EV",
  onChange: frame => console.log(frame.savedLow)
});
// Call dial.close() when removing the control.
```

Pass a second accessible label as upperLabel for a range. Use a toggle spec with low set to 0 or 1 for a switch. The adapter observes element size and appearance. Call resize after changing layout direction, and remount after replacing the image.

## Reproduce verification

Install Chrome and make Playwright and pngjs available to Node. The Apple steps require Xcode and its Metal toolchain.

```sh
node tests/browser.cjs
node tests/proof.cjs
python3 -B build.py apple
cd ../../build/glass-slider/native
./bin/bk check
./bin/bk build mac
./bin/bk build ios --resource "$PWD/Headlands.jpg"
for scene in "" stepped range trim settings \
  continuous-clear continuous-tinted stepped-clear stepped-tinted range-tinted trim-clear trim-tinted \
  continuous-held stepped-held range-held trim-held; do
  BK_LOOK_SCENE="$scene" ./bin/bk audit
  BK_LOOK_SCENE="$scene" ./bin/bk audit --stress
done
```

The builder reads the shared #122 optics source for WGSL and Metal. Canvas evaluates the bevel, refraction, tint and reflection in JavaScript. The adapters sample the photo and track at displaced coordinates. The spring constants and lens magnification are prototype tuning choices. No Apple runtime behavior was measured for exact parity.

The proof suite measures captions (4.5:1) and both halves of each rail (3:1) on real pixels in Light and Dark at every clarity stop. It also compares decoded pixels with the adjustment panel hidden across all clarity presets and checks the exterior of the visible composite. It also compares the active lens against zero refraction, checks idle white, increased contrast, the standalone module, switch and trim input, and simulated viewport segments. The captures directory contains Chrome results. Native hooks are staged only in the disposable bk new app. Apple builds and audits do not establish on-device rendering, haptics or VoiceOver behavior. Mac visual capture is pending screen unlock. The native Duo adapter estimates the fold at the unfolded canvas midpoint.
