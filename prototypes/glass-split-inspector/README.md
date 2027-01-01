# Loom

Loom is an adaptive Clear Glass split view. Resize a library and an inspector
around a document, hide either panel, or press **V** to see the document on
its own. Press **V** again to restore the previous arrangement.

The [Blood component](core/src) owns layout, hit testing, focus, selection and
motion. The [print studio](example/src) supplies five prints, a favorite button
and three adjustments per print. Change a print, switch to another and come
back. The studio keeps those changes in memory for the life of the window.

## Run the prototype

Run these commands from the repository root with Blood 0.0.25 and Python 3.
The Apple targets need Xcode and Metal. The web target needs the Wasm backend.

```sh
python3 -B prototypes/glass-split-inspector/build.py web
open build/glass-split-inspector/Loom.html

python3 -B prototypes/glass-split-inspector/build.py mac
python3 -B prototypes/glass-split-inspector/build.py ios
```

`Loom.html` fills the window. `Inline.html` uses a 556 px stage. Both work
offline. Use `?renderer=canvas` to force the fallback. The sliders button
opens **Customize glass**. Adjust refraction, blur, tint, corners, spring
response and preferred widths, then use **Copy Blood style**.

## Try the controls

| Input | Result |
| --- | --- |
| Drag either vertical grip | Resize one pane. The other keeps its displayed width. Escape cancels the drag. |
| S or ⌃⌘S, I or ⌥⌘I | Toggle the sidebar or inspector. On a phone, a second press closes the drawer. |
| [ and ], Shift with [ and ] | Adjust sidebar width or inspector width in eight-point steps. |
| Click the desktop title or press V | Hide both panels and restore the previous combination. |
| F, G | Toggle the favorite or open glass settings in the studio. |
| Tab, Shift-Tab, F6 | Move between controls or jump to the next pane. |
| Arrows, Home, End | Adjust a focused slider or divider, navigate rows or step through prints. |
| Return or Space | Activate the focused control. |
| Page Up, Page Down | Page through long libraries and inspectors. |
| Drag the inspector up or down | Expand, reduce or dismiss it. The heading also toggles height when there is space. |
| Swipe the sidebar toward the leading edge | Dismiss it. Tapping outside either drawer also dismisses it. |

On a narrow screen, only the active drawer accepts input. A folded Duo uses
the same presentation. When the Duo opens like a book, the library and
inspector sit on opposite displays. The document controls move to the side
with room beside its panel. In the stacked posture the panels share the upper display
and the document controls move below the hinge. Resizing and folding preserve
selection, document values and preferred widths. Reduced motion snaps to the
destination. Increased contrast and reduced transparency use opaque plates.

## Use the Blood component

Run `python3 -B prototypes/glass-split-inspector/build.py stage` to assemble
the standalone packages in `build/glass-split-inspector/source`. Use one
`loomkit.Split` per window. Here is a project list with a single inspector dial.

```blood
let group = sidebar.Section { id: "active", title: "Projects" }
group.items.push(sidebar.Item { id: "notes", title: "Notes" })
group.items.push(sidebar.Item { id: "photos", title: "Photos" })
let model = loomkit.Model {}
model.library.navigation.sections.push(move group)
model.library.content = sidebar.Content { title: "Notes" }
model.library.details = .Some(sidebar.Inspector { heading: "Details" })
model.dials.push(loomkit.Dial { id: "size", label: "Size", value: 42i32 })
let split = loomkit.Split.new(move model)
split.style = loomkit.Style { sidebar: 205.0, inspector: 240.0, tint: 0.14 }
let view = contextmenu.View { width: 990.0, height: 630.0 }
let frame = split.frame(view, 0.0, true)
assert(frame.targets.len() > 0u64)
assert(split.handle(.Activate("item-photos")) == "select")
assert(split.selected() == "photos")
```

Pass the safe canvas dimensions in points, the text scale and any hinge in the
same coordinate system. Set `split.phone` when the host knows it is a phone,
so intermediate rotation sizes keep the drawer open. The hinge takes priority.
`split.layout.canvas` gives the document its space. `split.backdrop()` gives
the full-bleed image its crop. The default minimum canvas width is 192 points.

Call `frame(view, elapsed_ms, reduced_motion)` after input and while
`frame.moving` is true. Render the ordered lenses, ink and accessibility
targets. Send `.Pointer` in logical coordinates with a timestamp in seconds.
Use `.Cancel` for lost capture and `.Suspend` when leaving the app.
`.Key`, `.Activate`, `.Focus`, `.Set` and `.Adjust` share the same targets.

`handle` returns an action string or an empty string for internal changes.
Handle `select`, `previous`, `next`, `tool-<id>`, `dial-<id>`, `action`,
`style` and `resize` as needed. After selection, supply the current document
with `split.document(content, inspector, dials)`. This preserves pane sizes and
collapsed groups. `split.replace(model)` replaces the whole catalog. Duplicate
or empty IDs within a kind and invalid dial ranges reject the replacement.
The [studio](example/src/studio.blood) shows how to retain per-item values.

## Embed on the web

Serve the generated `Loom.mjs` and `Loom.css` next to your page. The ES module
contains the Wasm. The host element needs a size and a positioning context.

```html
<link rel="stylesheet" href="Loom.css">
<div id="workspace" style="position:relative;height:520px"></div>
<output id="selection">Notes</output>
<script type="module">
  import { mountLoom } from "./Loom.mjs"
  const items = [{id:"notes", title:"Notes"}, {id:"photos", title:"Photos"}]
  const model = {
    library: {
      navigation: {sections:[{id:"active", title:"Projects", items}]},
      details: {heading:"Details"}
    },
    dials: [{id:"size", label:"Size", value:42}]
  }
  const split = mountLoom(document.querySelector("#workspace"), {
    model,
    style: {sidebar:205, inspector:240, tint:0.14},
    onAction({action, snapshot}) {
      if (action === "select") {
        const item = items.find(row => row.id === snapshot.selected)
        document.querySelector("#selection").textContent = item.title
      }
    }
  })
  window.addEventListener("pagehide", e => { if (!e.persisted) split.close() })
</script>
```

Supply `image` for a backdrop that the browser can sample, or use the default
opaque material. Cross-origin images need CORS permission. The studio passes a
map of images instead. `onFrame` receives the visible state. `onAction` and the
bubbling `loomaction` event include the current snapshot. Call `configure(style)`
to replace preferences, `replace(model)` for new content and `update(options)`
for changes such as `rtl`, `touch`, `phone`, `scale` or `hinge: {x,y,w,h}`.
Shortcuts are scoped to the mount unless you opt into `globalKeys`. Call
`close()` when unmounting.

## Implementation and checks

[Vantage](../sidebar-inspector) supplies the navigation model and selection.
[Drift](../popover) handles drawer gestures and detents. [Glint](../glass-controls)
supplies the glass renderer, sliders and accessibility bridge. The Apple host
uses AppKit and UIKit for the window, settings and input, with Metal for the
workspace. The web renderer uses WebGPU with a Canvas fallback. This prototype
stages its adapters in a generated app under `build/glass-split-inspector/`.
It makes no changes to the installed BloodKit API.

```sh
python3 -B prototypes/glass-split-inspector/build.py test
node prototypes/glass-split-inspector/tests/browser.cjs
python3 -B prototypes/glass-split-inspector/build.py apple
cd build/glass-split-inspector/native
blood test loom
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The test target needs Node.js. Browser checks need Playwright and Chrome with
WebGPU. The Wasm sweep checks the actual module for bounds, overlaps, gesture
transitions, hinge clearance and long paged catalogs. Browser checks exercise
both renderers offline, including keyboard, touch, style export, cancellation
and independent mounts.
