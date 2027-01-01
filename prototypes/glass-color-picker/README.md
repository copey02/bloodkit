# Opal

Pick a color, check its contrast and save a swatch. Opal adds a three-mode
picker to the [Iris](../color-picker) color engine. The [Blood model](core/src)
owns selection, keyboard movement, history, hit testing and drawing geometry.
The Apple demo draws in Metal and uses AppKit and UIKit for text editing,
accessibility, undo and the settings sheet. The web demo uses the same Blood
code compiled to Wasm, with WebGPU and a Canvas 2D fallback.

## Run the prototype

From the BloodKit repository root, with the pinned Blood toolchain on PATH,
run any of the following commands.

```sh
python3 -B prototypes/glass-color-picker/build.py web
open build/glass-color-picker/Opal.html
python3 -B prototypes/glass-color-picker/build.py mac
python3 -B prototypes/glass-color-picker/build.py ios
```

The two offline pages are `Opal.html` and a 556 px tall `Inline.html`.
Append `?renderer=canvas` to force the software renderer. The build confines
its generated workspaces, shaders and bundles to `build/glass-color-picker/`.
It stages the existing [Glint](../glass-controls) glass surfaces, the Iris
magnifier and [Quill](../glass-inputs) native field adapter there. The
checked-in BloodKit library and its public API stay unchanged.

## Try it

- **Spectrum** — Hold and drag the loupe. Left to right increases saturation.
  Top to bottom decreases brightness. The two rails set hue and opacity.
  The checkerboard shows transparency.
- **Sliders** — Adjust red, green, blue and opacity. Select **Hex** or **RGB**
  to switch the readout independently. Try `#8ad`, `#A16BF290`,
  `17 78 133` or `rgb(17 78 133 / 50%)`. A valid edit previews immediately.
  Return or blur commits it as one step. Escape and incomplete entries restore
  the color from the start of the edit.
- **Swatches** — Plus saves the current color first. Select a saved color
  to recall it, then use minus to remove it. Undo reverses a color change,
  save or removal. The demos remember up to 60 distinct RGBA values in
  app defaults or local browser storage. The initial 24 colors appear only
  when no valid saved palette exists. An empty palette is valid.
- **Contrast** — Each dot shows the color composited on white or black.
  The grade uses the unrounded ratio for normal text. The thresholds are
  [WCAG AA at 4.5 to 1](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)
  and [AAA at 7 to 1](https://www.w3.org/WAI/WCAG22/Understanding/contrast-enhanced.html).
  Press a badge to adjust toward the next grade on that surface. This can
  raise opacity. Undo restores the previous sample.
- **Customize glass** — Tune refraction, blur, tint, corner radius, settling
  time, width, loupe size and magnification. **Copy Blood style** exports
  a reusable `opalkit.Style` value.

Tab and Shift-Tab move focus. Arrow keys switch modes, navigate the swatch
grid or adjust a channel. On the two-dimensional field the horizontal arrows
control saturation and vertical arrows control brightness. Home and End go
to the limits, and Page Up and Page Down adjust by ten. Outside the editor,
use Command-S to toggle a swatch, Command-Z to undo and Shift-Command-Z to
redo. Web also accepts Control. VoiceOver exposes saturation and brightness
as separate adjustable controls. The settings and action labels are English.

## Embed on the web

Put `Opal.mjs` and `Opal.css` beside the page. The module includes the Wasm
binary. Supply your own same-origin or CORS-enabled image to refract.
An empty image or reduced transparency gives the panel an opaque backing.

```html
<link rel="stylesheet" href="./Opal.css">
<div id="color" style="position:relative;height:556px"></div>
<output id="selection"></output>
<script type="module">
  import { mountOpal } from "./Opal.mjs"
  const output = document.querySelector("#selection")
  let large = false
  const picker = mountOpal(document.querySelector("#color"), {
    label: "Brush color",
    image: "./Pond.jpg",
    model: { rgba: 0xD85A8DFF, swatches: [0x78B4FFFF, 0xA16BF290] },
    onAction({action, css}) {
      output.value = css
      if (action === "copy") navigator.clipboard.writeText(css)
      if (action === "style") {
        large = !large
        picker.configure({loupe: large ? 88 : 64})
      }
    }
  })
  output.value = picker.snapshot().css
  window.addEventListener("pagehide", e => { if (!e.persisted) picker.close() })
</script>
```

Use `onInput(rgba)` for a live preview, `onChange(rgba)` for a committed
selection and `onSwatches(values)` to persist the ordered palette. The same
values bubble in `colorinput`, `colorchange` and `swatchchange` events.
The [demo host](web/demo.js) implements the style dialog, storage and clipboard
fallback. The component leaves those decisions to the host. Call
`picker.replace(model)` to load a complete selection and reset history,
`picker.update({image, hinge, rtl})` to change the environment and
`picker.close()` when unmounting. Use `createOpal(model)` for a headless engine.

## Use the Blood model

```blood
let picker = opalkit.Picker.new(0xD85A8DFFu32)
picker.configure(opalkit.Style { loupe: 72.0, zoom: 2.8 })
let view = contextmenu.View { width: 390.0, height: 700.0, touch: true }
let _ = picker.frame(view)
assert(picker.edit("#78B4FF") == "input")
assert(picker.finish() == "color")
assert(picker.handle(.Activate("save")) == "palette")
assert(picker.rgba() == 0x78B4FFFFu32 && picker.saved())
let saved = picker.palette()
let second = opalkit.Picker.new()
assert(second.restore_palette(saved) && second.count() == 1u64)
```

Colors are unsigned sRGB `0xRRGGBBAA` values. Keep a picker per instance.
Pass `frame(view, elapsed_ms, reduced_motion)` the available content rectangle
and draw its lenses, the picker's ramps and the frame's ink, in that order.
Schedule another frame only while `moving` is true or on input. Deliver
`glasscontrols.Event` through `handle` and consume `take_announcement()`
once per event. [The Apple demo](apple/state.blood) shows how to connect
`system_undo` to the platform undo manager. Local history holds 32 steps.
An editable color is separate from its saved swatches.

Allow 256 × 374 points for the full stack or 522 × 236 for two panels.
When less space remains above a keyboard, the editor and its Done action
have priority. A vertical or horizontal `hinge` box in local coordinates
keeps the picker and its readout on separate sides when both fit.

## Verify

```sh
python3 -B prototypes/glass-color-picker/build.py test
node prototypes/glass-color-picker/tests/browser.cjs
python3 -B prototypes/glass-color-picker/build.py apple
cd build/glass-color-picker/native
blood test opal
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
```

The browser suite expects Playwright and Chrome with WebGPU available.
It opens the generated files offline. The Apple build needs Xcode with the
Metal toolchain and the iOS simulator SDK. The water lily painting in
[the demo](art/Pond.jpg) was generated for this prototype.
