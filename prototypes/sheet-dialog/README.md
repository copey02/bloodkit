# Aloft

A Clear Glass sheet and confirmation alert driven by one Blood control.
The example edits a sunrise balloon flight. Change the departure time or
guest count, then open **Flight details** to see the new check-in time.
The trash button opens **Remove this plan?**. Archive keeps a copy you can
restore. Delete resets the example. Cancel returns to the draft.

## Try it

Run these commands from the BloodKit root with the pinned Blood compiler,
Python 3 and Node on your path. The Apple targets need Xcode and Metal.

```sh
python3 -B prototypes/sheet-dialog/build.py web
open build/sheet-dialog/Sheet.html
python3 -B prototypes/sheet-dialog/build.py mac
python3 -B prototypes/sheet-dialog/build.py ios
```

Both HTML pages work offline. `Sheet.html` fills the viewport and opens a
document-modal dialog. `Inline.html` confines the demo to a 556 px stage.
Append `?alert` or `?large` for a specific initial state. Add
`?renderer=canvas` to force the software path.

- On iPhone and folded Duo, tap the grip or drag the sheet. A short flick
  changes detents. Pull down past halfway from medium to dismiss. A cancelled
  drag springs back to its last stop.
- Mac windows keep the sheet centered. On open Duo, rotation moves it between
  the lower and trailing panes. In short panes use the arrows to page through
  complete rows. **Flight details** jumps to the first new row.
- Tap the sliders to adjust width, corner radius, refraction, blur, tint
  and accent. **Copy Blood style** gives you the resolved `glassmodal.Style`.
- Closing the sheet discards unsaved edits. The example uses local memory
  only. It sends no requests and makes no bookings.

| Key | Action |
| --- | --- |
| Tab / Shift-Tab | Cycle within the active presentation |
| Left / Right | Move focus in reading order |
| Up / Down | Expand or collapse the sheet, or move between alert actions |
| Return / Space | Activate focus. The alert starts on Archive |
| Delete | Ask for confirmation |
| Escape | Cancel a gesture, return from the alert, or dismiss the sheet |

## Use the Blood control

`core` builds the `glassmodal` package. It uses Folio's `contextmenu.View`
and glass materials, and Drift's `floatpanel.Panel` for the detents, projected
release velocity and rubber banding. Keep one `Control` per host. The
`itinerary` package contains the sample data and draft policy.

```blood
fn export_control() -> glassmodal.Control {
    let sheet = glassmodal.Sheet { title: "Export", primary: "Export" }
    let quality = glassmodal.Row { id: "quality", title: "Quality" }
    quality.options.push("Standard")
    quality.options.push("High")
    sheet.rows.push(move quality)
    sheet.rows.push(glassmodal.Row { id: "copies", title: "Copies",
        minimum: 1i32, maximum: 10i32, number: 1i32 })
    sheet.details.push(glassmodal.Row { id: "format", title: "Format", value: "PNG" })
    let prompt = glassmodal.Alert { title: "Remove export?", primary: "Archive",
        destructive: "Delete", cancel: "Keep editing" }
    glassmodal.Control.new(glassmodal.Model { sheet: move sheet, alert: .Some(move prompt) })
}
```

Use unique, nonempty row IDs. An options row stores a zero-based index in
`number`. A row with a numeric range is a stepper. The remaining rows and all
`details` are read-only. Omit the alert to hide the removal button, or omit
`destructive` for a two-action confirmation. Keep titles and action labels short.
Use a newline for a second message line. Visual labels truncate to their slot,
while the accessibility tree carries the full strings.

Call `control.handle(.Open)` for a sheet or `control.handle(.Confirm)` for a
standalone alert. Feed `.Pointer` local points and a monotonic time in seconds.
Use `.Key` and `.Activate` for keyboard and accessibility events. Render
`control.frame(view, elapsed_ms, reduced)` on input and while `frame.moving`.
A nonempty `frame.modal` blocks the background through the exit animation.
The frame includes glass plates, ink, focus and enabled hit targets. See
[the Apple host](apple/draw.blood) for event and rendering integration.

`handle` returns an empty string for no command. Commit the current draft on
`submit`, restore your saved data on `dismiss`, and handle `primary` and
`destructive` separately. `cancel` leaves the underlying draft intact.
`change-<row id>` reports a value edit. The other commands are `open`,
`alert`, `page`, `detent` and the optional `style`. Use `control.replace`
to load a new model and invalidate pending presses.

## Mount on the web

Copy `Aloft.mjs` and `Aloft.css` from `build/sheet-dialog`. The module
includes Wasm and both rendering paths. It contains no photographs.

```html
<link rel="stylesheet" href="./Aloft.css">
<div id="export" style="position:relative;height:550px"></div>
<script type="module">
  import {mountModal} from "./Aloft.mjs"
  const modal = mountModal(document.querySelector("#export"), {
    model: {
      sheet: {title:"Export", primary:"Export", rows:[
        {id:"quality", title:"Quality", options:["Standard","High"]}
      ]},
      alert: {title:"Remove export?", primary:"Archive", destructive:"Delete"}
    },
    open: true,
    image: "./landscape.jpg",
    onCommand({action, sheet}) {
      if (action === "submit") console.log(sheet.rows[0].number)
    }
  })
</script>
```

Supply a positioned host with a nonzero size. Set `open:"alert"` to start
with a confirmation. Use `modal.open()`, `modal.confirm()`, `modal.dismiss()`
and `modal.update({model})` as the host changes. `modal.configure(style)`
takes a complete style with defaults for omitted fields. Read the current
frame and style literal from `modal.state`. Call `modal.close()` to release
the Wasm handle, observers and rendering resources. `createModal(model)`
exposes the same engine without a DOM host.

The backdrop is an image the renderer can sample. Use a same-origin or
CORS-enabled URL. Without a photo the panel is solid. The renderer also
respects reduced transparency, contrast and motion preferences. Set
`symbols` to a map of 24-point SVG paths to extend the web glyphs.
Use `rtl`, `scale`, `touch` or a local `hinge:{x,y,w,h}` to override host
geometry. Set `touch:false` for a centered sheet even in narrow windows.
`model.leading` selects the opposite pane. Use `inline:true` only
for an isolated preview where surrounding page controls must remain available.

## Verification

```sh
python3 -B prototypes/sheet-dialog/build.py test
# Requires Playwright and Chrome with WebGPU
node prototypes/sheet-dialog/tests/browser.cjs
python3 -B prototypes/sheet-dialog/build.py apple
cd build/sheet-dialog/native
blood test aloft
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The build installs input, accessibility and renderer hooks only in the
generated workspace. AppKit and UIKit own the shell and glass settings.
The prototype shares Relay's optics and Vantage's rendering helpers. It
adds no installed BloodKit API. The Duo adapter observes posture and
reserves a centered 12-point crease. Check the inset on physical hardware
before shipping. Dawn and Ascent are original ImageGen artwork.
