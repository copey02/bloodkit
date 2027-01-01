# Cairn

A sortable Clear Glass table for macOS, iOS and the web. Try sorting the trail
library by distance, checking a couple of rows and filtering to Hard. The
floating bar counts everything selected and tells you how many rows the
filter hid. Scroll to see the photos and type bend through the fixed lenses.

## Try it

From the BloodKit checkout, with the compiler pinned in `workspace.blood` on
your path, run any of these commands.

```sh
python3 -B prototypes/glass-table/build.py web
open build/glass-table/Table.html
python3 -B prototypes/glass-table/build.py mac
python3 -B prototypes/glass-table/build.py ios
```

`Table.html` fills the window. `Inline.html` is a 556 px example for embedding.
Both work offline and use WebGPU when available. Add `?renderer=canvas` to try
the Canvas fallback. Open the sliders next to the bookmark to change the
material, timing, density and accent. **Copy Blood style** gives you a
`cairnkit.Style` literal for the same settings.

| Action | Result |
| --- | --- |
| Press a column heading | Ascending, descending, then original order. Equal keys retain source order. |
| Click a row or press Return on it | Replace the selection with that row. |
| Toggle a check, Command-click, or press Space on a row | Add or remove one row. Ctrl-click also works on the web. |
| Shift-click or Shift + ↑ / ↓ | Extend from the anchor in the current display order. Hold Command as well to keep the earlier selection. |
| Press the leading header check | Toggle the filtered rows. Hidden selections survive. |
| Command-A / Command-C | Select all visible results / copy all selected rows as tab-separated text with headings, in source order. |
| Tab, arrows, Home, End, Page Up / Down | Navigate controls and rows. Use ← / → in the filter group. |
| Escape | Clear selection or dismiss feedback, then clear filters. |

Save adds missing bookmarks. When everything selected is saved, the same
button removes those bookmarks. Undo reverses just the changes from the
last batch. The example keeps state in memory per window. Its trail names,
measurements and generated artwork are illustrative.

## Use the Blood model

The [core](core/src/model.blood) owns state and layout. It depends on Folio's
`contextmenu` package for geometry. `build.py stage` copies both into
`build/glass-table/source`. The [sample data](example/src/data.blood) lives in
a separate package.

```blood
let columns: Vec<cairnkit.Column> = Vec.new()
columns.push(cairnkit.Column { label: "Item" })
columns.push(cairnkit.Column { label: "Stock", numeric: true, trailing: true })
let model = cairnkit.Model { title: "Inventory", columns: move columns, rows: Vec.new() }
let cells: Vec<cairnkit.Cell> = Vec.new()
cells.push(cairnkit.Cell { text: "Notebook" })
cells.push(cairnkit.Cell { text: "12 units", number: 12.0 })
model.rows.push(cairnkit.Row { id: "notebook", cells: move cells })
let table = cairnkit.Table.new(move model)
let action = table.handle(cairnkit.Event { kind: "press", id: "sort:1" })
let view = contextmenu.View { width: 890.0, height: 510.0 }
let frame = table.frame(view, 0.0, 16.0, cairnkit.Style {}, false)
```

- Supply one to five named columns and one cell per column. The first cell
  names the row. Use `detail` for a second line and `short` for a compact
  heading. Numeric columns sort on `number` independently of the displayed text.
  Text columns compare lowercase strings. Each row needs a unique stable ID.
- Supply up to three exact text matches in `filters`, with a zero-based
  `filter_column` (default 1). All and Saved are built in. `model.valid()`
  checks the shape. `table.replace(move next)` rejects invalid updates and
  preserves selection by ID. The incoming rows own their bookmark values.
- Pass the viewport, native scroll offset in points, elapsed milliseconds,
  style and Reduce Motion preference to `frame`. The frame gives the host the
  total scroll extent and a one-shot `jump` with the new offset. It emits only
  the rows needed for the viewport and the glass above it. Draw again while
  `moving` is true. Consume `table.take_announcement()` once per change.
- Use `table.selection()` for IDs and `action.text` on a `copy` action. The
  [Apple adapter](apple/state.blood) shows how to route these effects.

## Embed on the web

Give the host a size and load the two files from `build/glass-table`.
`Cairn.mjs` includes the Wasm and shaders. You can supply your own images.

```html
<link rel="stylesheet" href="./Cairn.css">
<div id="inventory" style="height:520px"></div>
<script type="module">
  import { mountCairn } from "./Cairn.mjs"
  const table = mountCairn(document.querySelector("#inventory"), {
    model: {
      title: "Inventory",
      columns: [{label: "Item"}, {label: "Stock", numeric: true, trailing: true}],
      rows: [
        {id: "notebook", cells: [{text: "Notebook"}, {text: "12 units", number: 12}]},
        {id: "pencil", cells: [{text: "Pencil"}, {text: "6 units", number: 6}]}
      ]
    },
    style: {accent: 0x9cf2d3, compact: true},
    onChange(change) {
      if (change.action === "selection") console.log(table.snapshot().selected)
    }
  })
</script>
```

Use `update(model)`, `configure(style)`, `snapshot()` and `focus(id)` on the
returned table. Call `close()` when removing it. Snapshots include selected,
saved and visible IDs. `onCopy(text)` lets your app own clipboard handling.
`background` and `atlas` accept image URLs with canvas access. The atlas is a
4 × 4 grid indexed by `row.photo` from 1 to 16 in reading order. Zero hides
the thumbnail. Omit the model to try the included trail data. For a custom
host, `createCairn(model)` exposes the lower-level Wasm interface.

## Rendering and accessibility

The [Apple stage](apple/stage.py) installs the adapter in a generated app in
`build/glass-table/native`. It leaves the shipping framework and workspace
unchanged. AppKit and UIKit handle scrolling, gestures, menus, accessibility
and the settings sheet. The [web host](web/table.js) uses a native scrolling
element, a grid with real buttons and a live region.

Both hosts reuse Relay's optics and Vantage's glass treatment. A first pass
draws the glass backing and scrolling content. A second pass samples those
pixels through the stationary filters, headings and batch bar. The parts of
a row beneath those controls are excluded from hit testing.

Use a pane of at least 280 × 216 points. Narrow panes switch to cards. With a
hinge the controls fit in the larger pane. Reflow keeps your place in the
list as the row height changes. Larger type can also trigger cards
and additional metric lines. This prototype caps scaling at 1.55×. Increase
Contrast and Reduce Transparency use solid surfaces. Reduce Motion skips
the sort and batch animations.

## Verify

```sh
python3 -B prototypes/glass-table/build.py test
node prototypes/glass-table/tests/browser.cjs
python3 -B prototypes/glass-table/build.py apple
cd build/glass-table/native
blood test cairn
blood lint cairn
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The browser test uses Playwright and an installed Chrome with WebGPU. It runs
both pages offline on both renderers, compares pixels before and after a
scroll, and mounts two independent tables with custom data. The Wasm sweep
checks sizes, folds, hit targets and a 10,000-row model.
