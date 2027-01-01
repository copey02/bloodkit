# Prism Clear

Drag the lens across **Original**, **Edits** and **Mono**. The photo follows the
preview. Release to commit, or drag away to return to the previous treatment.
Edits combines two adjustments, saturation and contrast. Open Customize glass
to hide the count, disable Edits, change the optics or copy a Blood style.

This prototype reuses [Prism](../segments)'s rail, gesture tracking and
critically damped springs. One Blood control drives Metal on AppKit and UIKit
and Wasm on the web. The glass and the foreground use separate passes.
A moving lens can cover part of a letter, icon or badge.

## Run

From the BloodKit checkout with the pinned Blood compiler and Node on PATH,
run `python3 prototypes/segmented-control/build.py web`. Open
`build/segmented-control/Segments.html` directly. `Inline.html` is the fixed
height version for embedding. Each HTML file includes its photo, shaders and
import-free Wasm module. No server or network is needed. Chrome uses WebGPU
when available. Append `?renderer=canvas` to exercise software rendering.

On a Mac with Xcode and the Metal toolchain, use the same script with
`mac` or `ios` to run. The `apple` target only stages the app and compiles the
three shader libraries. The generated project is in
`build/segmented-control/native`. Put any source changes here in the prototype
directory because staging replaces the generated code.

Use the arrow keys to move through enabled choices, Home or End to jump,
and Escape to cancel a drag. Keys 1–3 select icons with labels, labels alone,
or icons alone. In the web demo, R replays a preview without committing.
Drop an image onto the demo or use the photo button to change the background.

## Blood

```blood
let entries = Vec.new<clearsegs.Item>()
entries.push(clearsegs.Item { label: "Inbox", symbol: "tray", count: 12u32 })
entries.push(clearsegs.Item { label: "Later", symbol: "clock", disabled: true })
entries.push(clearsegs.Item { label: "Sent", symbol: "paperplane" })
let picker = clearsegs.Control.new(move entries)
picker.mode = .Both
picker.style = clearsegs.Style { blur: 1.5, tint: 0.08, response: 255.0 }
let view = contextmenu.View { width: 390.0, height: 120.0, touch: true }
let layout = picker.prepare(view, 48.0)
assert(layout.hit(1u32).w >= 44.0)
assert(picker.handle(.Next) == .Some(2u32))
let frame = picker.frame(16.0, false)
assert(frame.active && frame.choice == 2u32)
```

Keep the control in per-window state. Measure the widest label at
`clearsegs.label_size(view.scale)` and pass the width to `prepare`.
`layout.body` is relative to the host. Hit boxes and pointer events are in
points from the rail's leading edge. The adapters mirror them for RTL.
Call `handle` once per event. Only a changed selection emits a value.
`preview()` is reversible. A disabled target cannot start or accept a drag.
Crossing it keeps the lens under the pointer. An empty or fully disabled set
has no selection. Replacing items preserves a valid index without sending
a user change. Every item needs an accessible label even in icons mode.

`frame(elapsed_ms, reduced)` advances the spring. Schedule frames only while
`lens.moving` is true. Width zero fits the content. Padding and blur are in
points, response in milliseconds. Tint, refraction and elasticity range
from 0 to 1. For the complete Apple adapter, see [draw.blood](apple/draw.blood)
and [state.blood](apple/state.blood).

Prism's existing `glass.segments` matches the stock `ui.kit.segments` call.
Pass a copied style through `style.prism()` to its `glass.styled_segments`
overload. The stock `ui.View` renderer provides its own labeled plate. Use
the staged Metal or web adapter for the refracted glyphs, counts and disabled
items. This experiment leaves the installed packages and templates alone.
In the native settings sheet, Done keeps live changes and Cancel restores
the previous settings and selection.

## Web component

Import the built `PrismClear.mjs` and include `PrismClear.css`. Give the
mount element a positioned box, for example 400 by 120 CSS pixels. The
optional backdrop is a decoded, same-origin or CORS-enabled image displayed
with centered `object-fit: cover`. Without a photo the control uses solid
surfaces. The demo's gallery, toolbar and settings are separate from the module.

```js
import { mountPrism } from "./PrismClear.mjs";

const picker = mountPrism(document.querySelector("#filters"), {
  label: "Filter",
  items: [
    { label: "All" },
    { label: "Unread", count: 12 },
    { label: "Saved", disabled: true }
  ],
  mode: 1,
  selected: 0,
  onChange(index) { console.log(index) }
});

picker.update({ style: { tint: 0.16, elasticity: 0.5 } });
// Call picker.close() when the view unmounts.
```

Modes 0, 1 and 2 are both, labels and icons. For a custom symbol, supply
`drawIcon(ctx, symbol)` and return true after drawing a white mask on the
24-point square. Missing symbols switch the row to labels. `update` accepts
items, selected index, style, mode, image and appearance. The adapter owns
roving radio focus, pointer capture and the animation clock. Call `update()`
if the backdrop moves independently of its host.

## Rendering and limits

- [Relay](../toast) supplies the optical profile and filtered photo sampling.
  [Cove](../tab-bar) supplies the two-line contrast band.
  [Folio](../context-menu) provides the glass palette and hinge-safe lane.
- [ink.wgsl](glass/ink.wgsl) describes the inverse lens in the subset shared
  by WebGPU and Metal. Canvas uses the same equation with bilinear sampling.
  The browser rasterizes the label mask when geometry changes. Metal samples
  the existing glyph atlas, with a tagged transform confined to this build.
- Native accessibility targets stay fixed and expose the committed state.
  Counts above 99 read as 99+ on screen, with the full count in the name.
  The row stacks when space is tight. Badges yield first. A host too small
  for 44-point targets receives an empty layout and should offer more space
  or another presentation. The prototype caps type scaling at 1.55× before
  fitting. Reduced motion removes spring throw, stretch and glyph bending.
  Increased contrast and reduced transparency both use opaque faces.
- Photo sampling reads the app's image. It cannot capture another app or
  arbitrary HTML underneath. AppKit and UIKit supply the shell around
  the custom Metal material.

## Verification

```sh
python3 prototypes/segmented-control/build.py test
node prototypes/segmented-control/tests/browser.cjs
python3 prototypes/segmented-control/build.py apple
cd build/segmented-control/native
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/Headlands.jpg"
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The browser test uses local Playwright and Chrome with WebGPU. It mounts
two standalone controls, checks the refracted mask pixel by pixel and drives
both offline pages with keyboard, pointer and touch. The Blood
test target also exercises the unmodified Prism core, the guide example,
a literal copied out of Wasm and the stock UI adapter.
