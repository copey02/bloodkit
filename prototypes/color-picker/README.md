# Iris · Clear Glass Color Picker

Drag across the spectrum to pick a color. The loupe grows under the
pointer and magnifies the field without offsetting the selected point.
Use the rainbow rail for hue and the checkerboard rail for opacity.

- Tap **HEX** to cycle through Hex, RGB and OKLCH. Tap the value to copy
  the full CSS color, including alpha. The demo also accepts **⌘C**.
- Tap a swatch to apply it. The clock opens recent colors and the grid
  brings back your palette. On narrow screens, **…** pages through the tray.
- Tap either **Aa** button to see the current ink on that paper. **Adjust to AA**
  and **Adjust to AAA** change the color. Tap the same paper to return.
  **⌘Z** restores the previous selection.
- Use the sliders icon to change the glass, rail width, loupe size and zoom.
  **Copy style** gives you a Blood literal. Drop a photo to try a different backdrop.

## Run it

From the BloodKit root with Blood 0.0.25 on your path, build one host at a time.

```sh
python3 prototypes/color-picker/build.py web
open build/color-picker/ColorPicker.html

python3 prototypes/color-picker/build.py mac
open build/color-picker/native/build/Iris.app

python3 prototypes/color-picker/build.py ios
xcrun simctl install booted build/color-picker/native/build/ios-sim/Iris.app
xcrun simctl launch booted dev.bloodkit.iris
```

Both web pages work offline. `Inline.html` fits an embedded preview.
Use `?canvas` to try the fallback and `?v=2` to open the contrast view.
In the browser paste a hex color with **⌘V** or **Ctrl+V**. On Apple
choose **Color actions → Enter Hex**. The Apple hosts use a native sheet,
photo and file pickers, toolbar, accessibility regions and clipboard.
The hue and opacity rails and the two axes of the spectrum have separate
slider actions for assistive technology. Tab to a slider and use the arrow
keys on Mac or web. In the browser hold Shift for steps of ten.

## Embed the Blood component

The [picker](core/src/picker.blood) owns a single selection and its history.
The host owns the background and side effects. Use one instance per editor.
The model only needs the [Folio](../context-menu/core) geometry and material
package. Run `python3 prototypes/color-picker/build.py stage` to stage
both packages and the Wasm bridge in `build/color-picker/source`.

```blood
let picker = colorpicker.Picker.new(0x7752e8ffu32)
picker.style = colorpicker.Style { width: 370.0, loupe: 60.0 }
let colors: Vec<u32> = Vec.new()
colors.push(0x347aecffu32)
colors.push(0xff6b4380u32)
picker.swatches(move colors)

let view = contextmenu.View { width: 402.0, height: 730.0, touch: true }
let frame = picker.frame(view)
let point = contextmenu.Point {
    x: frame.layout.body.x + frame.layout.field.x + 60.0,
    y: frame.layout.body.y + frame.layout.field.y + 45.0,
}
let _ = picker.point(view, .Down, point)
let _ = picker.point(view, .Up, point)
assert(picker.revision == 1u64)
let css = picker.activate("copy")
assert(css == colorpicker.hex(picker.rgba()))
```

Pass pointer positions in logical points relative to the host's safe leading
and top edges. Capture across the entire drag. Use `.Cancel` for lost
capture, rotation, or a second finger. `color()` gives continuous HSV and
alpha. `rgba()` gives the live straight-alpha `0xRRGGBBAA` value. Watch
`revision` for committed byte changes. A canceled drag leaves history and
revision alone. Recents are local to the instance and hold up to six picks.
Pass the frame's slot count when calling `activate` for a tray action.

Call `frame(view, elapsed_ms, reduce_motion)` after an input or resize,
then while `moving` is true. Its panel is host-relative. Child rectangles
are panel-relative. Supply a hinge rectangle in the same logical coordinate
space. The [layout](core/src/layout.blood) uses the leading or upper segment.
Short landscape windows use two columns. Below the height for both trays
it drops comparison, then swatches. Below the minimum usable size it
returns no targets. The full-screen Duo demo reserves a 12-point strip
around the middle of the long axis when the hinge reports an open posture.

## Renderers and interchange

[WebGPU and Metal](glass/spectrum.wgsl) share the gradient, optical
sampling and edge math. The [build script](build.py) translates the small
WGSL subset into Metal. [Canvas](web/spectrum.js) uses the same ray
equations on each magnifier and rasterizes the large gradients separately.
The clear panel samples the host image through [Drift's glass](../popover).
The demo ships the same [Headlands](../composer/Headlands.jpg) print as the composer.

### Use it on a web page

The web build also writes **Iris.mjs** and **Iris.css**. The module
contains the Wasm and both shaders. Link the stylesheet and supply a
positioned container with a size and a
`<section class="iris" aria-label="Color picker"></section>` inside it.
Here `image` is a decoded, same-origin image filling the container with
`object-fit: cover`. The host supplies its own clipboard feedback.

```js
import {createIris, mountIris} from "./Iris.mjs";

const color = createIris(0x7752e8ff);
color.configure({width: 370, loupe: 60});
color.swatches([0x347aecff, 0xff6b4380]);
const control = mountIris(container, color, {
  backdrop() {
    const {left, top, width, height} = container.getBoundingClientRect();
    return {image, left, top, width, height};
  },
  copy: text => copyToClipboard(text),
  input: rgba => paintPreview(rgba),
  change: rgba => saveColor(rgba)
});
```

Each mount owns an independent [Wasm handle](web/bridge.js). Call
`control.update()` after changing its style or backdrop and
`control.close()` on unmount. The example above uses Canvas. To enable
WebGPU, call `await createGlassRenderer(fallback)` from the module and
upload the decoded image with `await renderer.upload(image)`. Pass
`renderer: () => renderer` and `fallback` to the [mount](web/picker.js).
Return `null` until the upload succeeds and on device loss. Close the
renderer on unmount. The [demo](web/demo.js) shows that lifecycle and
dispatches `colorinput` and `colorchange` with packed colors in `event.detail`.

### Use it on Apple platforms

On Apple, the [canvas adapter](apple/input.blood) exposes `cv.color_picker`
in a generated app under `build/color-picker/native`. [The example](apple/draw.blood)
shows how to wire it into an AppKit or UIKit page. The optional
[stock UI adapter](compat/src/color.blood) converts between this picker
and the pinned `ui.Color` linear channels via `glass.ui_color(picker)` and
`glass.rgba(color)`. The prototype leaves the installed UI package,
BloodKit's native color picker and generated app templates unchanged.

### Color and contrast

Selection and rendering use sRGB. The OKLCH readout converts the exported
bytes using the [CSS Color 4 transforms](https://www.w3.org/TR/css-color-4/#color-conversion-code).
Neutral colors use `none` for the OKLCH hue. The spectrum remembers the
chosen hue through gray and black. The two comparison buttons use solid
white and black paper, independent of the photograph. Iris composites
the selected ink onto each paper, then computes
[WCAG relative luminance and contrast](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html).
Grades use the unrounded ratio. Displayed ratios round down to two decimals.
**Large** means AA for large text only. **Low** falls below that threshold.
Adjustment first tries increasing opacity alone, then changes brightness
or saturation while holding hue, keeping the original opacity when possible.

## Verify

```sh
python3 prototypes/color-picker/build.py test
node prototypes/color-picker/tests/browser.cjs
python3 prototypes/color-picker/build.py apple
cd build/color-picker/native
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache
./bin/bk audit --engine native --stress --no-cache
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The test target checks the Blood model, compiles this example and a
copied style, exercises the stock UI adapter and runs the Wasm sweeps.
The browser suite requires Playwright and Chrome with WebGPU. It mounts
two instances outside the demo with only the generated module and CSS, reads
pixels from both renderers, checks contrast on four backdrops, and
exercises touch, keyboard, history, cancellation, clipboard fallback,
photo replacement, rotation, both fold directions and right-to-left layout.
