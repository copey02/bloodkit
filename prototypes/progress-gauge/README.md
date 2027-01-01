# Halo

Halo is a set of Clear Glass progress indicators for macOS, iOS and the web.
One Blood model drives linear bars, single rings, concentric activity rings,
orbital spinners and liquid gauges. Downlink, the example, simulates a
three-gigabyte satellite transfer. It runs locally and sends no data.

## Try it

Run these from the BloodKit root with the pinned Blood compiler, Python 3
and Node on your path. Apple builds also need Xcode and the Metal toolchain.

```sh
python3 -B prototypes/progress-gauge/build.py web
open build/progress-gauge/Progress.html

python3 -B prototypes/progress-gauge/build.py mac
python3 -B prototypes/progress-gauge/build.py ios
```

**Resume** connects for 1.4 seconds, then advances the three channels.
**Pause** keeps the current bytes. The crossed-out signal simulates a
failure. **Retry** resumes at the same amount. Skip to completion with
the end button or return to zero with the reset arrow.

Choose **Rings**, **Liquid** or **Orbit** to change only the presentation.
Orbit previews the indeterminate animation even when the example is
paused. The sliders button opens **Customize glass**. Adjust the material,
color, dimensions or timing and choose **Copy Blood style**. The preview
pauses during editing. Settings live in memory.

Tab and Shift-Tab move between controls. Arrow keys, Home and End select a
view. Space and Return activate a button. On touch screens you can press
one segment, slide to another and release. The example fits a 240 × 238
point viewport. A short window can switch between the dial and the
controls. On an open Duo it places each section in a separate pane.

## Use an indicator in Blood

The `core` package, `halokit`, depends only on Folio's `contextmenu`
package for geometry and material types. Keep one `Indicator` per task
in view state. Update its target when work changes, then request frames
while `frame.moving` is true.

```blood
let progress = halokit.Indicator.new(halokit.Model {
    label: "Upload", kind: "gauge", value: 0.32,
})
let style = halokit.Style { accent: 0x4DD7FFu32, width: 14.0 }
let view = contextmenu.View { width: 220.0, height: 220.0 }
let _ = progress.set(0.68)
let frame = progress.frame(view, 16.0, style, false)
```

`frame` takes the available view in points, elapsed milliseconds, the
style and a Reduce Motion flag. It contains lenses, foreground marks,
read-only accessibility targets and a pending announcement. Each call
consumes the announcement once. For a custom composition, call `tick`
once per indicator per frame and `paint` into a shared `halokit.Frame`
with unique IDs and local bounds. In that case use `take_announcement`
for the pending message.

| Model kind | Behavior |
| --- | --- |
| `bar` | A capsule fills in reading order. A busy bar moves back and forth. |
| `ring` | A single stroke starts at twelve o'clock. |
| `activity` | One to four labeled `Band` values, outside in. The center shows their mean. |
| `spinner` | The arc changes length and speed within each orbit. A paused spinner holds its phase. |
| `gauge` | The filled area of the disk represents the fraction. The waterline reacts to changes in velocity. |

All values are fractions. Finite inputs clamp to 0–1. Set `caption: false`
to supply your own center label. Call `set(value, state)` for a single
value or `update(move model)` to replace an entire set of bands. A band
can supply its own RGB color or inherit the style's accent. An invalid
update returns false and preserves the current model. `Model.valid()`
checks the kind, state, labels and band count before construction.

- `active` follows the latest value. `paused` holds the current job state.
- `busy` denotes an unknown duration. Ring and gauge hosts show an orbit.
- `error` preserves the value and adds a failure cue. `complete` fills
  every band and seals the end of the arc. Set the state explicitly to
  distinguish a measured 100% from an acknowledged finish.

`Style` exposes `accent`, `width`, `gap`, `track`, `glow`, `refraction`,
`blur`, `tint`, `response` and `period`. Dimensions are points, spring
response is in milliseconds and orbit period is in seconds. Use
`style.resolved()` for the bounded settings and `style.literal()` for
pasteable Blood. Rings scale together when their widths exceed the space
available around the center.

## Embed on the web

`Progress.html` fills the window and `Inline.html` uses a 556 px stage.
Both are self-contained and work offline. Append `?renderer=canvas` to
force software rendering. For an app, use `Halo.mjs` and `Halo.css`
from the same build. The module contains the Wasm bytes, with no demo
photographs. The host needs dimensions and a positioning context.

```html
<link rel="stylesheet" href="./Halo.css">
<div id="meter" style="position:relative;width:220px;height:220px"></div>
<script type="module">
  import { mountHalo } from "./Halo.mjs";
  const meter = mountHalo(document.querySelector("#meter"), {
    model: { label: "Upload", kind: "gauge", value: 0.32 },
    style: { accent: 0x4dd7ff, glow: 0.55 }
  });
  meter.set(0.68);
  window.addEventListener("pagehide", event => {
    if (!event.persisted) meter.close();
  });
</script>
```

Use `update(model)` for a new model, `configure(style)` to replace style
overrides, `viewport({ rtl, scale, hinge, reduced, opaque })` to update
the environment and `close()` to release the instance. Omitting `model`
opens the Downlink example. A host can supply a same-origin or CORS-enabled
`image` for the refracted backdrop. Without one, Halo samples a neutral
dark texture. It cannot read arbitrary DOM pixels under the canvas.
`createHalo(model)` exposes the same Wasm state without mounting a DOM view.

## Rendering and accessibility

The shared `glass/flow.wgsl` functions describe the glass wall, meniscus,
refracted sample and lighting. The Apple adapter translates this restricted
WGSL subset to Metal. Both backends use Relay's optics and Vantage's panel
treatment. Canvas mirrors the math when WebGPU is unavailable. The
Daybreak and Twilight backgrounds were created with OpenAI image generation.

`build.py apple` creates an isolated BloodKit app under
`build/progress-gauge/native`. It reuses Glint's input routing and Folio's
hinge observer. Only the generated copy gets the renderer and accessibility
hooks. AppKit and UIKit own the window, scene and settings form.

The semantic value tracks the requested fraction during interpolation.
Downlink announces state changes and quarter marks. Reduce Motion removes
the spring, orbital motion, slosh and terminal pulses while the underlying
task continues. Increase Contrast or Reduce Transparency requests opaque
surfaces. The example adapts to Dynamic Type and mirrors the controls in
right-to-left layouts.

## Check it

```sh
python3 -B prototypes/progress-gauge/build.py test
node prototypes/progress-gauge/tests/browser.cjs
python3 -B prototypes/progress-gauge/build.py apple
cd build/progress-gauge/native
blood test halo
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The browser suite uses Playwright with Chrome and a WebGPU-capable
environment. It opens both pages offline, checks touch and keyboard input,
mounts independent components and compares rendered pixels. The Wasm sweep
checks geometry, hit regions, off-center folds and tiny standalone hosts.
