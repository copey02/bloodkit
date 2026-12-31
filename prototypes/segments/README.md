# Glass segmented control

Scrub through Original, Vivid and Mono on the Headlands print from the [composer](../composer). A press previews a treatment. Release to keep it, drag away to restore the previous treatment, or move back over the track to continue. The labels stay put as the glass moves.

The same Blood code handles selection, measurement, motion and style export on Mac, iPhone, iPhone Duo and the web. This prototype is isolated from the installed BloodKit package.

## Run it

Use the repository root, Python 3 and the Blood toolchain pinned in [workspace.blood](workspace.blood). The Apple builds also need Xcode and the Metal toolchain.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 prototypes/segments/build.py web
open build/segments/Segments.html

python3 prototypes/segments/build.py mac
open build/segments/native/build/Prism.app

python3 prototypes/segments/build.py ios
# Set UDID to the target simulator from ./bin/bk doctor.
xcrun simctl install "$UDID" build/segments/native/build/ios-sim/Prism.app
xcrun simctl launch "$UDID" dev.bloodkit.segments
```

The two HTML files include the Wasm, shader and artwork. Open them directly, including offline. `Inline.html` fits a compact embedded preview. Use `?v=2` for icons or `?v=3` for both. The sliders show the active renderer and offer slow playback. The photo button or a dropped image replaces the print locally.

| Try | Result |
| --- | --- |
| Labels, Icons or Both | The current selection survives the change. Icons move above text when space is short. |
| Drag across the rail | Preview follows the moving glass. A small dead band avoids repeated changes at a boundary. |
| Pull away, release outside or press Escape | The previous treatment returns. A stale release cannot commit it again. |
| Arrow keys with the web group focused | Selection and focus move together, including in right-to-left layouts. Home and End jump to the ends. |
| 1, 2, 3 on Mac or the web | Switch the arrangement. On the web, R replays a scrub without saving it. |
| Customize glass | Tune refraction, tint, blur, elasticity, padding, corner radius and response. Copy style produces a Blood literal. |

## Use it in Blood

[Core](core/src) has no native or browser dependencies. Keep one `segments.State` and one `segments.Motion` per control. Measure the widest label at the host's type size. Coordinates are in points from the leading edge.

```blood
let state = segments.State.new(3u32, 0u32)
let motion = segments.Motion {}
let style = segments.Style { blur: 10.0, response: 255.0 }
let rail = segments.measure(segments.Measure {
    count: state.count, available: 360.0, widest: 58.0, format: .Both,
}, style)
let _ = state.handle(rail, .Down(segments.Point { x: rail.center(1u32), y: 26.0 }))
let preview = state.preview
let choice = state.handle(rail, .Up(segments.Point { x: rail.center(1u32), y: 26.0 }))
let lens = segments.frame(mut motion, state, rail, style, 16.0, false)
```

Use `preview` for reversible drawing. Send lasting changes only when `handle` returns `.Some(index)`. Supply `.Cancel` for interrupted drags. Drive `frame` with elapsed milliseconds and the system Reduce Motion preference. Stop requesting frames when `moving` is false.

### Apple

[Prism](apple/draw.blood) uses AppKit and UIKit for the window, toolbar, file and photo pickers, settings and accessibility. Its canvas uses [a Blood adapter](apple/surface.blood) to draw a frosted track, refracting lens and fixed SF Symbols and labels. A single adjustable accessibility element exposes the committed treatment. An increment advances by one item. The image shader applies each preview without reloading the photograph.

`build.py apple` generates a disposable app with `bk new` in `build/segments/native` and compiles three Metal libraries there. Edit the [Apple sources](apple) and rerun the builder. It adds canvas and shader hooks only to the generated copy. `BK_LOOK_SCENE` supports `labels`, `icons`, `both`, `vivid`, `mono` and `settings`.

### Web

[The Wasm bridge](web/bridge.js) shares a single module across independent handles. [The DOM adapter](web/segments.js) and [its styles](web/segments.css) provide a radio group, roving tab stop, pointer capture and keyboard navigation. Pass a dedicated root, labelled items, a paint callback and optional change and preview callbacks. Call `resize` when the host changes size and `close` on unmount.

[WebGPU](web/glass.wgsl) samples the same photograph and crop as the page. [Canvas](web/canvas.js) uses small cached crops and a per-pixel lens in embedded views without WebGPU. Both renderers use an explicit image backdrop. The demo cannot sample arbitrary DOM content behind the canvas.

### Stock Blood UI

The optional [adapter](compat/src/glass.blood) targets the pinned `ui.kit.segments` signature. Add the `core` and `compat` packages to a Blood workspace and depend on `segments` and `glass` alongside the app's existing `ui` dependency. Keep unique labels within a row.

```blood
glass.segments(mut v, "look", ["Original", "Vivid", "Mono"], choice, 322.0, .Dark) { i => .Pick(i) }
```

This preserves the stock 30-point height, selection plate and item key paths. For the roomier control, pass a copied `segments.Style` before the callback.

```blood
glass.styled_segments(mut v, "look", ["Original", "Vivid", "Mono"], choice, 322.0, .Dark,
    segments.Style { radius: 14.0, padding: 6.0, response: 220.0 }) { i => .Pick(i) }
```

The stock API accepts a committed selection and a pick callback. Its own view renderer handles the glass rim, overlay frost where available, and plate transition after release. For continuous preview and a lens that follows the finger, use the Apple or web adapter above.

## Verify

```sh
python3 prototypes/segments/build.py test
python3 prototypes/segments/build.py compat
# Optional offline browser tests require Playwright resolvable by Node and installed Chrome.
node prototypes/segments/tests/browser.cjs

python3 prototypes/segments/build.py apple
cd build/segments/native
./bin/bk lint
./bin/bk test
./bin/bk check
./bin/bk audit
./bin/bk audit --stress
./bin/bk look mac --scene vivid
CODESIGN_IDENTITY=- ./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The first target checks the core, builds the web preview and runs the Wasm contract tests. The optional compatibility target resolves Blood's own UI package in a separate workspace and exercises the stock and glass calls in headless scenes.
