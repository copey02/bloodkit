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
for scene in sheet large alert popover closed settings sheet-clear sheet-tinted large-clear \
  alert-clear alert-tinted popover-clear popover-tinted closed-clear closed-tinted; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --stress --no-cache --notes
done
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Open Sheet.html or Inline.html in build/glass-sheet-dialog offline. Use
`?popover`, `?alert`, `?large` or `?renderer=canvas`. The sliders icon opens
Appearance & Physics. Tint ranges from Ultra clear (0) through Regular (0.45)
to Fully tinted (1). Copy Blood initializer returns the resolved style.
The spring response is in seconds. High contrast or reduced transparency
uses solid materials. The Apple scene names are sheet, alert, large, closed,
popover and settings, each with an optional `-clear` or `-tinted`. A named scene
is drawn in place, because the audit's clock stands still and would never see a
surface that is still on its way in.

## Feel

- A press answers at once, sinks to 97% and runs on release. Sliding off lets
  go of it and sliding back arms it again.
- The popover grows from the button that opened it. Dialogs grow from their
  center. Leaving is quicker than arriving, nothing overshoots, and everything
  can turn around midway.
- A phone sheet follows the finger and gives a little past its full height. It
  closes on a throw of 500 points a second, or once a quarter of its compact
  height is gone. Pulling back 10 points keeps it.
- Keys and reduced motion land at once.
- In the browser, controls that only show a symbol name themselves after
  500 ms, at once for a neighbor within 300 ms, and at once with the keyboard.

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
changes with tint. Every label and symbol is measured against the pixels behind it, at
4.5:1 or better for text and 3:1 for symbols and the outline of the chosen
option, in all three clarity settings. This is a browser pixel test. It does not measure Metal
output or certify VoiceOver behavior. The native audit is a separate check. It
does not judge text over a picture, and its stress run covers controls only.
