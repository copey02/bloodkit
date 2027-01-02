# Mariner

Mariner pairs a collapsible sidebar with a unified glass toolbar. The host supplies
a list of destinations and owns the opaque body of the window. The same Blood
control handles layout, history, search, view selection, focus and motion on
macOS, iOS, iPadOS and the web.

Try **Coastlines**, search for **Italy**, then go back and forward. Drag across
the four view icons to preview a different view. The slider at the foot of the
sidebar changes the glass while the photo stays the same. Its adjacent button
opens **Appearance**. Choose **Copy Blood style** to reuse your settings.

## Run the prototype

Use Python 3 and the Blood version pinned by the repository. Run one build at a
time from the repository root. Apple hosts also need Xcode and its Metal tools.

```sh
python3 -B prototypes/glass-toolbar/build.py web
open build/glass-toolbar/Mariner.html

python3 -B prototypes/glass-toolbar/build.py mac
python3 -B prototypes/glass-toolbar/build.py ios
```

`Mariner.html` fills a browser window. `Inline.html` uses a 574 px stage for
embedding. Both contain the same import-free Wasm module, artwork and rendering
code. Both work offline. WebGPU falls back to Canvas when unavailable. Append
`?renderer=canvas` to try the fallback.

The example has six local photos, a filmstrip, a favorite button, fit and fill,
and four layouts. Photos, place names and albums illustrate the interactions.
All changes last for this window. The demo never reads the system photo library
or writes to Appearance settings.

| Action | Shortcut |
| --- | --- |
| Show or hide the sidebar | ⌥⌘S |
| Focus search | ⌘F or / outside an editor |
| Icons, List, Columns, Gallery | ⌘1 through ⌘4 |
| Back or forward | ⌘[ or ⌘] |
| Customize glass | ⇧⌘G |
| Move between controls | Tab or Shift+Tab |
| Adjust the focused slider or view group | Arrows, Home, End |
| Clear the query, leave search or cancel a drag | Escape |

On the web, Ctrl can substitute for Command. The browser or OS may reserve some
shortcuts. Buttons remain available for every command.

## Use the Blood control

Run `python3 -B prototypes/glass-toolbar/build.py stage` to assemble the workspace
under `build/glass-toolbar/source`. The [core package](core/) has no host
capabilities. Keep one `marinerkit.Toolbar` per window. A host can use the control
without [the photo example](example/src/demo.blood).

```blood
let model = marinerkit.Model { title: "Notes", search: "Search notes" }
model.destinations.push(marinerkit.Destination {
    id: "notes", label: "All Notes", symbol: "doc.text"
})
model.destinations.push(marinerkit.Destination {
    id: "saved", label: "Saved", symbol: "star", color: 0xDE8700u32
})
let bar = marinerkit.Toolbar.new(move model)
bar.style = marinerkit.Style { sidebar: 240.0, tint: 0.42 }

let view = contextmenu.View { width: 1040.0, height: 730.0 }
let appearance = marinerkit.Appearance { lights: true }
let frame = bar.frame(view, appearance)
```

- Validate dynamic input with `model.valid()`. Supply a title, a search hint and
  at least one destination. Each ID must be unique and nonempty, without leading
  or trailing whitespace or a colon. `mode` is 0 through 3 in toolbar order.
  `bar.replace(move model)` returns false for invalid input. A successful
  replacement starts fresh history and preserves the style.
- Draw into `frame.layout.content`. A spanning window can also use
  `frame.layout.auxiliary` when it has positive area. Use logical points from
  the leading edge. Mirror once in the host for right-to-left layouts.
  Set `view.touch` for 44 pt targets and `view.hinge` for a fold exclusion.
- To add controls in the same display list, use `bar.begin` in place of
  `bar.frame`, append ink and targets, then call `bar.end(mut frame)`.
  Give content controls stable IDs without a leading colon. While
  `frame.layout.drawer` is true, keep content inert and omit its controls.
  The [example drawing code](example/src/paint.blood) shows both panes.
- Deliver [events](core/src/input.blood) with `bar.handle`. Use `.Activate(id)`
  for accessibility actions and `.Edit(":search", text)` for committed edits.
  The native or DOM editor owns composition and selection. Pointer timestamps
  are in seconds. Send `.Cancel` on lost capture and `.Suspend` on backgrounding.
- Navigate directly with `bar.navigate(id)`. Read `bar.section()`, `bar.mode`
  and the normalized `bar.query()` to filter and lay out your own data.
  `bar.take_announcement()` consumes a pending spoken update once.
- Supply elapsed milliseconds and the user's Reduce Motion setting as the last
  two arguments to `frame` or `begin`. Redraw on input, resize and appearance
  changes, then only while `frame.panel.moving` is true. The paint list,
  accessibility targets and editor geometry come from the same frame.

The [Apple adapter](apple/) uses an AppKit window with its own standard window
buttons and drag areas, or a UIKit scene with safe areas and keyboard insets.
BloodKit hosts the native search field and Appearance sheet. Metal draws the
navigation surfaces and the photo example. The staging script changes only the
generated app and its private copy of BloodKit under `build/glass-toolbar/native`.
This is an isolated prototype outside the shipping BloodKit API.

## Embed on the web

The web build emits `Mariner.css` and `Mariner.mjs` alongside the demos.
Use a sized, positioned host. The module embeds Wasm and has no runtime imports.

```html
<link rel="stylesheet" href="./Mariner.css">
<div id="notes" style="height:540px;position:relative"></div>
<script type="module">
  import { mountMariner } from "./Mariner.mjs"
  const toolbar = mountMariner(document.querySelector("#notes"), {
    model: {
      title: "Notes", search: "Search notes",
      destinations: [
        { id: "notes", label: "All Notes", symbol: "doc.text" },
        { id: "saved", label: "Saved", symbol: "star", color: 0xde8700 }
      ]
    },
    style: { sidebar: 240, tint: 0.42 },
    onChange: render
  })
  function render(state) {
    toolbar.content.textContent = state.section === "saved" ? "Saved" : "All Notes"
  }
  render(toolbar.snapshot())
</script>
```

- Pass `image` for a wallpaper URL available to the renderer. Without a
  backdrop the glass samples solid paper. The separate `images` map in
  [demo.js](web/demo.js) supplies the example's photo content.
- `toolbar.content` and `toolbar.auxiliary` accept application DOM. An
  unavailable auxiliary pane is hidden. `toolbar.update({ hinge, rtl })`
  accepts a physical hinge rectangle and the current direction. `window: false`
  lets the containing app clip its own corners. `lights: true` reserves the
  leading window controls. The demo supplies those buttons separately.
- `onChange(snapshot, result)` reports committed revisions. `onAction(result)`
  also reports actions such as `style` that the host presents. `onFrame(scene)`
  includes transient material and geometry. `toolbar.configure({ tint: 0.7 })`
  changes just that token. `toolbar.state.literal` holds the current Blood
  initializer after the next frame.
- The host scopes shortcuts to its controls by default. The standalone demo
  opts into `globalKeys`. For a custom renderer use `createMariner(model)`,
  `view`, `frame` and `send` from [the bridge](web/bridge.js). Call `close()`
  on each instance when removing it.

## Geometry and material

Apple's [AppKit session](https://developer.apple.com/videos/play/wwdc2026/289/),
[toolbar guidance](https://developer.apple.com/design/human-interface-guidelines/toolbars)
and [material guidance](https://developer.apple.com/design/human-interface-guidelines/materials)
inform the edge-to-edge sidebar, grouped controls and Regular material for
text-bearing navigation.

A unified AppKit window measured on macOS 27.2 had a 52 pt title area with
36 pt groups inset 8 pt vertically. Its 14 pt window buttons were centered at
x = 26, 49 and 72 pt, y = 26 pt. Mariner reserves that space on Mac. The
220 pt sidebar, 32 pt desktop rows, 20 pt symbol slots, 18 pt capsule radius,
four 36 pt view targets and 16 pt web window corners are prototype defaults.
AppKit owns the Mac window outline.

When space runs out, search collapses to a magnifier and expands in place on
focus. Navigation becomes a drawer on a compact phone. Short panes page through
destinations. An open Duo can show a large preview above the fold with a
contact sheet below, or separate navigation and detail horizontally.

[Style](core/src/style.blood) controls tint, diffusion, refraction, sidebar
width, web window radius, accent and spring response. The slider runs from
Ultra clear through Regular at 50% to Fully tinted. Reduce Transparency and
Increase Contrast use solid surfaces. The sidebar and controls use separate
materials over the wallpaper and paper. Glass stays out of the photo surface.

The prototype reuses [Glint](../glass-controls/), [Quill](../glass-inputs/),
[Loom](../glass-split-inspector/) and [Ledger](../glass-form-settings/).
[build.py](build.py) lists the seven existing gallery assets used for the
wallpaper and sample photos.

## Verify

```sh
python3 -B prototypes/glass-toolbar/build.py test
node prototypes/glass-toolbar/tests/browser.cjs

python3 -B prototypes/glass-toolbar/build.py apple
cd build/glass-toolbar/native
./bin/bk lint
./bin/bk check
./bin/bk audit --no-cache
./bin/bk audit --no-cache --stress
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The test target checks and lints the workspace, runs the control, example and
reuse tests, builds both pages and probes Wasm layout, hit testing and handle
isolation with Node. The browser tests need Playwright and WebGPU-capable
Google Chrome. They exercise both renderers offline, compare photo pixels
across tint settings and test independent mounts, keyboard input, composition,
touch, drag cancellation and custom content. The Apple host accepts
`BK_LOOK_SCENE` values `sidebar`, `closed`, `clear`, `tinted`, `icons`, `list`,
`columns`, `search` and `settings` for repeatable captures.
