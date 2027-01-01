# Glint

Glint brings toggles, switches, checkboxes, radio pills and sliders together
in a Clear Glass panel. A Blood model drives the same controls on Mac,
iPhone and the web. The example uses a pair of underwater images so you
can see the color and detail through a moving thumb.

## Try it

From the BloodKit root, use the pinned Blood compiler, Python 3 and Node.
The Apple builds also need Xcode and the Metal toolchain.

```sh
python3 -B prototypes/glass-controls/build.py web
open build/glass-controls/Controls.html

python3 -B prototypes/glass-controls/build.py mac
python3 -B prototypes/glass-controls/build.py ios
```

`Controls.html` fills the window. `Inline.html` fits a 556 px stage. Both
open offline. Add `?renderer=canvas` to exercise the software path.

- Tap **Enhance**, or drag the switch halfway and reverse. Drag **Vibrance**
  quickly and watch the thumb stretch. Move **Exposure** one stop at a
  time and follow the tick marks through the lens.
- Slide across **Cool**, **Natural** and **Warm**. **Mono** disables both
  color controls and remembers their settings. **Fade** lifts the shadows.
- The eye toggles the original image. The reset arrow returns the image to
  neutral. The sliders button opens **Customize glass**. Change the accent,
  shape, refraction, blur, tint or motion, then choose **Copy Blood style**.
- The editor is a local preview. It keeps edits in memory, uses bundled
  artwork and has no upload or export step.

## Use the Blood controls

`core` contains the `glasscontrols` package. `example` is a separate
consumer named `seaglass`. A model can have a single field, several rows
and up to three optional icon buttons in `tools`. Tool kinds are `button`
and `toggle`. Give each tool a symbol and an accessible label.

```blood
let model = glasscontrols.Model { title: "Playback" }
model.fields.push(glasscontrols.Field { id: "loop", label: "Loop", kind: "switch" })
let source = glasscontrols.Field { id: "source", label: "Source", kind: "radio" }
source.choices.push(clearsegs.Item { label: "Mic" })
source.choices.push(clearsegs.Item { label: "Line" })
model.fields.push(move source)
model.fields.push(glasscontrols.Field { id: "gain", label: "Gain", kind: "slider",
    min: -12.0, max: 12.0, steps: 24u32, unit: " dB" })
let kit = glasscontrols.Kit.new(move model)
kit.style = glasscontrols.Style { accent: 0x82D8FFu32, thumb: 24.0 }
```

| Field kind | Value and behavior |
| --- | --- |
| `toggle` | A persistent pressed button, 0 or 1 |
| `switch` | Tap or drag between 0 and 1 |
| `checkbox` | Independent 0 or 1. Adjacent boxes can share a row |
| `radio` | Zero-based index into one to five labeled choices. Disabled items are skipped |
| `slider` | `min` to `max`. `steps` counts intervals, 0 gives continuous input. `digits` displays up to two decimals before `unit` |
| `button` | Reports an action without retaining a value |

Use unique, nonempty IDs without colons. `Model.valid()` also checks
labels, ranges and choices. `kit.replace(move model)` returns false and
leaves the old panel intact on invalid input.

Keep one kit per view. Call `kit.frame(view, elapsed_ms, reduced)` at
layout, after input and while `frame.moving`. The frame contains glass
geometry, ink and accessibility targets in the same coordinate space.
Pass a `contextmenu.View` with the available size in points, text scale,
touch mode and optional hinge rectangle. An available pane of at least
240 × 180 points fits the example. A short pane uses inline tracks or
pages with whole rows. Rotation, folding and style changes cancel a grab.

Feed `kit.handle` pointer positions in local reading order and timestamps
in seconds. Use `.Focus`, `.Key`, `.Activate` and `.Adjust` for keyboard
and accessibility input. `kit.preview(id)` follows the pointer. `kit.get(id)`
reads the committed value. A changed release yields the field ID once and
increments `revision`. `kit.current(id)` resolves the visible, enabled target
for that field, including the selected radio option. Page navigation uses
reserved IDs starting with `:`. `.Cancel` reverts a drag and `.Suspend`
also clears hover. Update host-owned state silently with `kit.set(id, value)`
or `kit.enable(id, enabled)`.

## Embed on the web

Build `web` first. Copy `Glint.css` and `Glint.mjs` from
`build/glass-controls`. The module includes Wasm. Supply a positioned
host with a size. The image is optional and must be readable by the
browser for canvas sampling. With no image the panel uses a solid finish.

```html
<link rel="stylesheet" href="./Glint.css">
<div id="playback" style="position:relative;height:340px"></div>
<script type="module">
  import { mountGlint } from "./Glint.mjs"
  const kit = mountGlint(document.querySelector("#playback"), {
    model: { title: "Playback", fields: [
      { kind: "switch", id: "loop", label: "Loop" },
      { kind: "radio", id: "source", label: "Source",
        choices: [{ label: "Mic" }, { label: "Line" }] },
      { kind: "slider", id: "gain", label: "Gain", min: -12, max: 12, steps: 24, unit: " dB" }
    ] },
    style: { accent: 0x82d8ff, thumb: 24 },
    onChange({ action, number }) { console.log(action, number) }
  })
  kit.set("gain", -3)
  kit.enable("gain", true)
</script>
```

`configure(style)` resolves a new style from defaults. `update` accepts
an image URL, `rtl`, `hinge`, `scale`, `touch`, `reduced` or `opaque`.
`symbols` takes SVG path data on a 24-unit grid at mount. Use `onFrame`
for live previews, `onChange` for commits, `replace(model)` to swap the
fields and `close()` when unmounting. Omit `model` only to run the photo
example. The lower-level `createGlint(model)` exposes the Wasm engine
without creating a DOM tree.

## Interaction and rendering

Tab and Shift-Tab move between controls. Radio groups take one tab stop.
Arrows scrub radio choices or nudge sliders by an interval or one percent.
Home and End select the extremes. Page Up and Page Down move a slider by
ten increments. Space and Return activate buttons. Escape cancels a drag.

Apple hosts expose canvas accessibility regions and adjustable values.
The web host aligns real form controls with the same hit boxes. The
layout adapts to larger type up to 1.6×. Increased contrast or reduced
transparency selects a solid material. Reduced motion settles immediately.

Lumen supplies slider tracking, fine adjustment and spring motion. Prism
Clear supplies radio selection, disabled choices and material settings.
Glint builds on Relay and Vantage for the glass surface. The shared
`glass/drop.wgsl` computes the optical shift and samples the track a
second time under the droplet. The build translates this small set of
functions into Metal. WebGPU uses the WGSL directly. Canvas implements
the same effect when a GPU device is unavailable.

`apple/stage.py` generates a private `bk new` workspace under
`build/glass-controls/native` and installs the canvas, input and shader
hooks there. AppKit and UIKit own the window, accessibility bridge and
style sheet. These prototype hooks are local to the generated app. The
installed BloodKit API and the repository's compiled shaders stay unchanged.

## Verify

Run builds serially in each workspace. The browser test uses Playwright
with the Chrome channel and exercises both offline pages on both renderers.

```sh
python3 -B prototypes/glass-controls/build.py test
node prototypes/glass-controls/tests/browser.cjs
python3 -B prototypes/glass-controls/build.py apple
cd build/glass-controls/native
blood test glint
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```
