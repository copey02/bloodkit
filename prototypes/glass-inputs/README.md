# Quill

Quill is a Clear Glass search pill, single-line field, multiline editor and
tag input for macOS, iOS and the web. Each works on its own. **Field notes**
puts them together in a small birding notebook. Drafts, saved notes and glass
settings live in memory for the current session.

## Try it

From the BloodKit root, use the pinned Blood compiler, Python 3 and Node.
Apple builds also need Xcode and the Metal toolchain.

```sh
python3 -B prototypes/glass-inputs/build.py web
open build/glass-inputs/Inputs.html

python3 -B prototypes/glass-inputs/build.py mac
python3 -B prototypes/glass-inputs/build.py ios
```

- Open the magnifying glass and type **river**. Up and Down move through
  results, Return opens one and Escape closes search. The search looks for
  every word across the title, observation and tags.
- Choose **New**, then **Save note** to see the required title. Return in
  Title advances to Observation, where Return inserts a line break.
- Paste `Willow, Heron; Blue jay` into Tags. Commas, semicolons, line breaks
  and tabs split a batch. Spaces belong to the tag. A duplicate is skipped.
  If the batch exceeds a limit, the entire edit stays available for correction.
- With the tag editor empty, Backspace selects the last tag. Arrows move
  the selection. A second Backspace removes the selection. Escape returns to
  typing. Press a tag to remove it directly or the ellipsis to see more tags.
- Open **Customize glass** to change the focus color, glow, label position,
  radius, refraction, blur, tint or settling time. **Copy Blood style** gives
  you a `quillkit.Style` literal.

## Use a field in Blood

Keep one `quillkit.Editor` per field in view state. The core package depends
only on Folio's `contextmenu` package for geometry and glass types.

```blood
let tags = quillkit.Editor.new(quillkit.Model {
    kind: "tokens", label: "Locations", placeholder: "Add place",
    tag_limit: 32u64, capacity: 8u64,
})
let change = tags.handle("input", quillkit.Event {
    kind: "paste", id: "input", text: "Avon, North Bank",
})
let style = quillkit.Style { accent: 0x78EAD5u32, glow: 0.7 }
let view = contextmenu.View { width: 360.0, height: 96.0 }
let frame = tags.frame(view, 16.0, style, false)
```

`kind` can be `field` (the default), `area`, `tokens` or `search`. Give each
model a nonempty label. The optional `limit` and `tag_limit` count grapheme
clusters. Use `model.valid()` to check initial data, `editor.replace` to
replace the model and `editor.validate()` to request inline validation.

Send the full value after each committed edit or paste. Leave composition,
selection and unhandled keys with the platform editor. A handled change can
request focus by ID or use `-` to end editing. Standalone fields use the
ID `input`. For a form, call `tick` and `paint` for each field with its own
ID and rectangle, as in [the notebook](example/src/paint.blood).
Pass elapsed milliseconds, reschedule while `frame.moving` is true and
consume each accessibility announcement once.

The frame separates lens geometry, ink, actions and text editors. Position
a real editor in `field.box` and forward taps in the surrounding `field.hit`
after checking button targets. [The Apple example](apple/draw.blood) uses
`Page.quill_field` and `CanvasScope.quill` with AppKit and UIKit editors.
`build.py apple` stages those adapters in a generated app under
`build/glass-inputs/native`. The installed BloodKit API stays unchanged.

## Embed on the web

The web build produces two self-contained offline demos, `Inputs.html`
and the shorter `Inline.html`. To embed a single control, load the adjacent
`Quill.css` and `Quill.mjs` from your app. The module embeds Wasm and the
renderer. The kingfisher artwork belongs to the demos.

```html
<link rel="stylesheet" href="./Quill.css">
<div id="places" style="position:relative;width:100%;height:108px"></div>
<script type="module">
  import { mountQuill } from "./Quill.mjs"
  const places = mountQuill(document.querySelector("#places"), {
    model: { kind: "tokens", label: "Locations", tags: ["Avon"] },
    style: { tint: 0.22, accent: 0x78ead5 },
    onChange(change) {
      if (change.action === "edit") console.log(places.state.model)
    }
  })
</script>
```

Give the host a size and a positioning context. Pass an optional same-origin
or CORS-enabled `image` URL for the refracted backdrop. Quill uses a dark
neutral background by default. Use `focus()`, `update(model)`,
`configure(style)` and `close()` to manage an instance. `createQuill(model)`
exposes the same Wasm engine without a DOM host. Omit the model to start
the notebook. The notebook needs at least 204 × 146 points in a usable pane.

Metal and WebGPU share Relay's optics, Vantage's panel treatment and
[Quill's focus rim](glass/focus.wgsl). Append `?renderer=canvas` to a demo
URL to try the CPU fallback. The web host uses native input, textarea
and button elements. Both hosts support reduced motion, higher contrast,
larger text and a compact layout when the keyboard leaves little room.
Text scaling is capped at 1.55× in this prototype.

## Verify

```sh
python3 -B prototypes/glass-inputs/build.py test
node prototypes/glass-inputs/tests/browser.cjs
python3 -B prototypes/glass-inputs/build.py apple
cd build/glass-inputs/native
blood test quill
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The browser tests need Playwright available to Node and an installed Chrome
with WebGPU. They run offline. The tests cover independent hosts,
composition, selection, validation, navigation, paste, layout, hinge
clearance and rendered pixels. The two kingfisher images in `art/` were
generated for this example.
