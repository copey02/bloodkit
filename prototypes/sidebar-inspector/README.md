# Vantage

A floating sidebar and optional inspector over a five-photo library. Switch between
Shared and Road Trips, open the inspector, then drag the sidebar edge. Use the
sliders button to tune the glass and copy a Blood style.

## Run from the repository root

Use the pinned Blood compiler, Python 3 and Node. The Apple targets also need
Xcode and its Metal toolchain.

```sh
python3 -B prototypes/sidebar-inspector/build.py web
open build/sidebar-inspector/Sidebar.html
python3 -B prototypes/sidebar-inspector/build.py mac
python3 -B prototypes/sidebar-inspector/build.py ios
```

The standalone HTML works offline. It prefers WebGPU and falls back to Canvas.
Append `?renderer=canvas` to exercise the fallback. `Inline.html` embeds the
same example in a 540 px tall stage.

## Interact

- On a wide display, drag the sidebar grip or adjust it with the keyboard or
  accessibility controls. The available content space limits the width.
- On a phone, use the buttons or swipe in from either edge. Tap outside or drag
  a drawer away to close it. Selecting a destination returns to the photo.
- On an open Duo, navigation and content occupy opposite sides of the fold.
  Rotation changes the split axis. When space is tight, use the page controls
  for additional rows and fields.
- Collapse a section, clear a badge by opening its collection, favorite a photo
  or copy its six colors from the inspector. Example state lasts for the session.

| Key | Action |
| --- | --- |
| S / I | Toggle sidebar / inspector |
| Up / Down, Home / End | Move focus through enabled rows |
| Left / Right | Move to a group, collapse or expand it, or enter a row. On the photo, change images |
| Return / Space | Activate the focused control |
| Tab / Shift-Tab | Move between controls, staying inside an open modal drawer |
| Escape | Dismiss the inspector or compact sidebar |
| [ / ] | Narrow or widen the sidebar |
| F | Toggle the current favorite |

## Reuse the component

`core` is the Blood package `sidebar`. It uses the geometry and glass types from
`../context-menu/core`. The photo library in `example` is a separate host.
Create a control once per window and keep its state between frames.

```blood
let nav = sidebar.Navigation { title: "Mail" }
let group = sidebar.Section { id: "mail", title: "Folders" }
group.items.push(sidebar.Item { id: "inbox", title: "Inbox", unread: 3u32 })
group.items.push(sidebar.Item { id: "sent", title: "Sent" })
nav.sections.push(move group)
let control = sidebar.Control.new(sidebar.Model {
    navigation: move nav, selected: "inbox",
    details: .Some(sidebar.Inspector { title: "Message" })
})
control.style = sidebar.Style { width: 244.0, radius: 26.0 }
```

Use stable, nonempty IDs unique within each kind across the model. Call
`control.frame(view, elapsed_ms, reduced)` with a `contextmenu.View` measured
in points. Draw the returned lenses and ink, expose its targets to accessibility
and schedule another frame while `moving` is true. Forward pointer events in
local coordinates with timestamps in seconds, keyboard actions and accessible
activations to `control.handle(event)`. On `"select"`, read `control.selected()`.
The host handles `"previous"`, `"next"`, `"action"` and `"tool-<id>"`. Use
`control.select(id)` for a programmatic selection and `control.replace(model)`
for a data change. Omit `details` to remove the inspector.

The web build also produces `Vantage.mjs` and `Vantage.css`. Include the CSS
and mount into a positioned element with a nonzero width and height.

```js
import { mountSidebar } from "./Vantage.mjs"

const sidebar = mountSidebar(document.querySelector("#mail"), {
  model: {
    navigation: { title: "Mail", sections: [
      { id: "mail", title: "Folders", items: [
        { id: "inbox", title: "Inbox", unread: 3 },
        { id: "sent", title: "Sent" }
      ] }
    ] },
    selected: "inbox",
    details: { title: "Message", action: "Reply" }
  },
  image: "/lake.jpg",
  onSelect(id) { console.log(id) },
  onCommand({ action }) { if (action === "action") console.log("Reply") }
})

sidebar.configure({ width: 244, radius: 26 })
```

Use `sidebar.update({ model })` to replace the host data and `sidebar.close()`
on teardown. For your own renderer, `createSidebar(model)` exposes the Wasm
state machine through `view`, `send` and `frame`. Supply a same-origin or
CORS-readable photo for refraction. The renderer samples that image. Missing
images and reduced transparency use a solid surface. Hosts can supply an
explicit `hinge` rectangle in local coordinates.

## Verification

```sh
python3 -B prototypes/sidebar-inspector/build.py test
# Requires Playwright and Chrome
node prototypes/sidebar-inspector/tests/browser.cjs
python3 -B prototypes/sidebar-inspector/build.py apple
cd build/sidebar-inspector/native
blood test vantage
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The Apple stage installs the input, accessibility, fold and Metal hooks only
in the generated workspace under `build/sidebar-inspector`. AppKit and UIKit
own the shell and settings sheet. The Duo adapter uses the observed posture
and reserves a centered crease. Verify the inset on physical hardware before
shipping. The web and Apple builds share Relay's optics and use Prism's build
helpers. This prototype adds no installed BloodKit API.

Stillwater, High Tide, Switchback and Blue Hour are original ImageGen illustrations.
Pacific Run comes from the Cadence prototype. Locations and metadata are sample data.
