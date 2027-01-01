# Popover and Drawer

Drift uses one [Blood panel](core/src/motion.blood) for a popover attached
to a source rectangle and a drawer with three resting heights. Tap a pin
on the [Headlands print](../composer/Headlands.jpg), save the stop and
open **Stops**. Fold the phone or narrow the browser. The selected place,
bookmarks and expansion state stay with the same panel.

| Presentation | Shortcut | Behavior |
| --- | --- | --- |
| Auto | **1** | Uses a drawer on a compact phone and tries a popover elsewhere |
| Popover | **2** | Tries the chosen edge, its opposite and both perpendicular edges |
| Drawer | **3** | Follows a drag on the grip or heading and settles at peek, medium or full |

If no edge fits, the panel uses the drawer. Tap the grip to change height,
or pull down past peek to dismiss. The arrow keys move between places
and heights. Escape cancels a drag or dismisses the panel. On the web,
**Home** and **End** request peek and full, and **R** replays the opening.
Choose or drop a local image to try the material on a different background.

## Run Drift

From the repository root, use Blood 0.0.25, Python 3 and `wasm-ld`.
Apple builds also need Xcode and its Metal toolchain.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 prototypes/popover/build.py web
open build/popover/Popover.html

python3 prototypes/popover/build.py mac
open build/popover/native/build/Drift.app

python3 prototypes/popover/build.py ios
# Set UDID to a booted simulator listed by ./bin/bk doctor.
xcrun simctl install "$UDID" build/popover/native/build/ios-sim/Drift.app
xcrun simctl launch "$UDID" dev.bloodkit.drift
```

`Popover.html` and the 558 px tall `Inline.html` embed the image, Wasm,
shader and software renderer. Both work offline. Use `?v=2` for Popover,
`?v=3` for Drawer, or `?canvas` to force software rendering. The build
uses the toolbar assets from [Composer](../composer) and [Segments](../segments)
and the rendering code in [Relay](../toast).

## Use the panel

Add [core](core) to the workspace and depend on `floatpanel`. Keep one
`Panel` per independent presentation. The host supplies its usable area
after safe insets, the rectangle to point at, and heights for its own content.
Coordinates are local points measured from the upper left.

```blood
let panel = floatpanel.Panel {
    style: floatpanel.Style { side: .Bottom, width: 300.0, drawer_width: 436.0 },
}
let view = floatpanel.View { width: 390.0, height: 720.0, compact: true }
let anchor = floatpanel.Box { x: 80.0, y: 300.0, w: 24.0, h: 24.0 }
let heights = floatpanel.Heights { peek: 100.0, medium: 154.0, full: 310.0 }
let _ = panel.show(.Medium)
panel.advance(view, anchor, heights, 0.0)
let _ = panel.input(.Down, 570.0, 0.0)
let _ = panel.input(.Move, 430.0, 100.0)
panel.advance(view, anchor, heights, 16.0)
let _ = panel.input(.Up, 430.0, 120.0)
panel.advance(view, anchor, heights, 1000.0)
assert(panel.detent is .Full && !panel.moving)
```

- Pass **elapsed** milliseconds to `advance` and **absolute** event time
  in milliseconds to `input`. Route the entire captured pointer sequence
  to the panel, including `.Cancel`. A new press can catch a moving panel.
- Render from `panel.frame`. Its body, radius, pointer side, offset, height
  and opacity are the current geometry. `panel.layout` is the destination.
  Redraw after an input or layout change and while `panel.moving` is true.
- Use `show(.Closed)` for dismissal, `step(true)` or `step(false)` for
  keyboard actions and `view.reduced` for reduced motion. The grip remains
  interactive when transitions are disabled.
- The [trail example](example/src/guide.blood) owns the place names, saved
  stops and control layout. It reveals each complete row as the drawer
  grows. On very short screens, three labeled symbol buttons take its place.

## Customize the glass

Open the sliders and choose Clear (5% tint and 1.5 pt blur), Regular
(20% and 9 pt) or Tinted (28% and 4 pt). Adjust the tint, blur, color,
refraction, motion, corner radius, pointer and inset. Popover and drawer
widths are independent upper bounds. **Copy style** produces a
`floatpanel.Style` expression. Explicit zero overrides survive a round
trip. Playback speed and appearance belong to the preview.

The [pointer](glass/pointer.wgsl) bends the edge of the same surface as the
body. Its tip slides along the straight edge to avoid the rounded corners.
[Relay’s optics](../toast/GLASS.md) supply refraction and edge lighting.
The foreground follows the sampled image. Reduced transparency or increased
contrast switches to a solid surface.

## Connect a host

- [Apple](apple/draw.blood) uses an AppKit or UIKit shell, native toolbar,
  file picker and settings sheet. The [canvas attachment](apple/surface.blood)
  draws the panel and exposes separate labeled controls. The builder stages
  Metal and photo sampling hooks in `build/popover/native`. The installed
  BloodKit package is unchanged.
- [Web](web/panel.js) puts a WebGPU or Canvas surface under DOM content.
  The [Wasm bridge](web/bridge.js) returns an independent handle per call
  to the factory. Use `frame(view, anchor, heights, ms)` for your own
  content or `guide(view, photo, ms)` for the example. The demo samples
  a static image. A host showing live content must refresh that backdrop.
- [Stock Blood UI](compat/src/panel.blood) supports replacing
  `ui.kit.popover` and `ui.kit.drawer` with `glass.popover` and
  `glass.drawer` at the same call sites. The styled variants take a
  `floatpanel.Style` after the stock config or spec. These adapters use
  the stock renderer and placement rules. The pointing glass, animated
  detents and live dragging require the Apple or web host.

## Verify

```sh
python3 prototypes/popover/build.py test
# Requires Playwright and a local Chrome installation with WebGPU.
node prototypes/popover/tests/browser.cjs

python3 prototypes/popover/build.py apple
cd build/popover/native
blood lint drift
./bin/bk lint && ./bin/bk check
./bin/bk audit --engine native --no-cache
./bin/bk audit --engine native --stress --no-cache
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The test build exercises the shared model, the trail, the Wasm bridge
and both stock adapters. It also compiles a style exported by Wasm.
The browser suite checks interactions offline and compares the pixels
under the heading on sea, sky, bright, dark and striped backgrounds.
