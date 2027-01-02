# Vesper

Vesper is an isolated presentation experiment. A flight planner edits a draft over
an opaque balloon photograph. Save the plan, then select the map at the trailing
end of the launcher to inspect the launch site, check-in and duration. The trash
action offers Archive, Delete and Cancel. Return starts on Archive. No booking
or file is changed.

The prototype adapts Aloft's presentation, host and accessibility adapters and
reuses Drift's projected drag and rubber banding, Folio's viewport and the
post-#122 toast optics for Metal, WebGPU and Canvas. Only generated copies of
BloodKit under the ignored build directory get the prototype hooks. These are
experimental canvas surfaces. The browser uses a real dialog for modality and
the Apple tuner uses a native sheet.

## Run from the repository root

Use Blood 0.0.25, Python 3 and Node. The browser tests use Playwright with local
Chrome and pngjs. Apple builds need Xcode and its Metal component.

```sh
p=prototypes/glass-sheet-dialog
python3 -B "$p/build.py" test
node "$p/tests/browser.cjs"
node "$p/tests/captures.cjs"
python3 -B "$p/build.py" apple
cd build/glass-sheet-dialog/native
./bin/bk check
./bin/bk audit
./bin/bk audit --stress
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Open Sheet.html or Inline.html in build/glass-sheet-dialog offline. Use
`?popover`, `?alert`, `?large` or `?renderer=canvas`. The sliders icon opens
Appearance & Physics. Tint ranges from Ultra clear (0) through Regular (0.45)
to Fully tinted (1). Copy Blood initializer returns the resolved style.
The spring response is in seconds. High contrast or reduced transparency
uses solid materials. The Apple scene names are alert, large, closed, popover
and settings.

## Embed

Place Vesper.mjs and Vesper.css beside this page. Supply a local or CORS-enabled
image. Without an image the surface falls back to opaque. A host must have a
nonzero size. Call close when removing the host.

```html
<link rel="stylesheet" href="./Vesper.css">
<div id="photo" style="position:relative;height:560px"></div>
<script type="module">
import {mountModal} from "./Vesper.mjs";
const view = mountModal(document.querySelector("#photo"), {
  image: "./photo.jpg", open: "sheet",
  model: {
    sheet: {title:"Export", primary:"Export",
      rows:[{id:"quality",title:"Quality",options:["Standard","High"]}],
      details:[{id:"size",title:"Size",value:"2 MB"}]},
    alert:{title:"Remove export?",primary:"Archive",destructive:"Delete"}
  },
  onCommand({action,sheet}) {
    if (action === "submit") console.log(sheet.rows[0].number);
  }
});
</script>
```

The import-free Wasm module exposes one state per createModal handle. mountModal
owns a handle, paints the frame and maps physical coordinates into reading
order. From closed state call open(), confirm() or inspect(x,y) in host points.
Use update({hinge:{x,y,w,h},rtl:true}) after a posture change. The inspector
flips and shifts within the anchor pane and shows up to three read-only facts.
The sheet defaults to the trailing pane. A compact drawer can stop at compact,
medium or full height when space permits. Short panes page through rows.

The same Blood spec can be used directly. This example is compiled in the
example package tests.

```blood
fn export_control() -> vesperkit.Control {
    let sheet = vesperkit.Sheet { title: "Export", primary: "Export" }
    let quality = vesperkit.Row { id: "quality", title: "Quality" }
    quality.options.push("Standard")
    quality.options.push("High")
    sheet.rows.push(move quality)
    sheet.details.push(vesperkit.Row { id: "size", title: "Size", value: "2 MB" })
    let alert = vesperkit.Alert { title: "Remove export?", primary: "Archive", destructive: "Delete" }
    vesperkit.Control.new(vesperkit.Model { sheet: move sheet, alert: .Some(move alert) })
}
```

Use distinct nonempty row IDs. Tab and Shift-Tab cycle through live targets.
Escape cancels a drag or closes one clean layer. After an edit, Escape,
a backdrop press or a dismiss gesture emits unsaved and retains the draft.
Explicit Cancel restores the original sheet. The host owns persistence and
must handle submit, primary and destructive. Only use non-destructive actions
as primary. The demo keeps its changes in memory.

## Evidence

The captures directory contains both browser renderers in both appearances.
The capture test compares every pixel of the opaque photo with overlays
hidden, then checks composited pixels more than 64 points outside the panel
against that photo. The margin excludes shadow. It also asserts the glass
changes with tint. This is a browser pixel test. It does not measure Metal
output or certify VoiceOver behavior. The native audit is a separate check.
