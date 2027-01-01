# Ledger

Change **Brightness**, enable **Bold text**, then choose **Apply**. Use **Undo**
to restore both values. Try searching for `font`, or set **Dim after** to
**5 min** in Battery and apply it to see a cross-field error.

Ledger is a settings form for a glass surface. [Glint](../glass-controls/)
supplies switches, sliders, segmented selections and the renderer.
[Quill](../glass-inputs/) handles single-line input and validation.
[Loom](../glass-split-inspector/) supplies the usable panes around a fold.
Ledger adds sections, grouping, search, steppers, validation across rows
and a draft shared by all sections.

The example previews display settings on an alpine photograph. It keeps
changes in the current window and never changes device preferences.
The prototype is isolated from the shipping BloodKit API.

## Run the example

From the repository root, use Python 3 and the Blood version pinned in
`workspace.blood`. Apple builds require Xcode and the Metal toolchain.

```sh
python3 -B prototypes/glass-form-settings/build.py web
open build/glass-form-settings/Ledger.html

python3 -B prototypes/glass-form-settings/build.py mac
python3 -B prototypes/glass-form-settings/build.py ios
```

`Ledger.html` fills a window. `Inline.html` fits an embedded preview. Both
work offline, with the image, Wasm and shaders included. The web renderer
uses WebGPU where available. Append `?renderer=canvas` to try the software
path. The sliders button opens **Customize glass**. Adjust the width,
radius, accent, refraction, blur, tint and motion, then choose **Copy Blood
style** for a `glasscontrols.Style` literal.

| Task | Keyboard |
| --- | --- |
| Find a setting | ⌘F on Apple, ⌘F or Ctrl+F on the web, or / outside an editor |
| Move to the first search result | Return |
| Move between controls | Tab and Shift+Tab |
| Choose a segment, adjust a slider or step a number | Arrow keys, Home and End |
| Activate a control | Space or Return |
| Move between pages when space is limited | Page Up and Page Down, or the on-screen arrows |
| Save a valid draft | ⌘S on Apple, ⌘S or Ctrl+S on the web. Return in a profile field also applies. |
| Restore the last saved values | Reset, or ⇧⌘R on Apple |
| Undo an edit, Reset or Apply | Undo, ⌘Z or Ctrl+Z on the web. Text editors retain their native undo while typing. |
| Leave search, sections or a confirmation | Escape |

## Use the Blood form

`python3 -B prototypes/glass-form-settings/build.py stage` creates an
isolated workspace under `build/glass-form-settings/source`. Depend on
`ledgerkit` for the form and `contextmenu` for its portable viewport and
points. The [example model](example/src/summit.blood) is a separate
package. A minimal form can be created in a host's state initializer.

```blood
let model = ledgerkit.Model { title: "Preferences" }
let audio = ledgerkit.Section { id: "audio", title: "Sound", symbol: "speaker.wave.2" }
audio.rows.push(ledgerkit.Row { id: "mute", label: "Mute audio", kind: "switch" })
audio.rows.push(ledgerkit.Row { id: "volume", label: "Volume", kind: "slider",
    min: 0.0, max: 100.0, steps: 100u32, value: 64.0, unit: "%" })
model.sections.push(move audio)
let form = ledgerkit.Form.new(move model)
form.style.accent = 0x6FE4FFu32
let view = contextmenu.View { width: 820.0, height: 610.0 }
let initial = form.frame(view)
assert(initial.results == 2u64)
let _ = form.handle(.Activate("mute"))
assert(form.dirty() == 1u64)
let _ = form.handle(.Key("apply"))
assert(form.revision == 1u64 && form.committed()[0u64].number == 1.0)
```

- Keep one `Form` per editing session. Use unique, nonempty section IDs
  and globally unique row IDs. The colon is reserved for commands and
  subcontrols. Check `model.valid()` before construction. `form.replace`
  rejects an invalid model without discarding the current draft.
- Use `switch` with 0 or 1, `slider` with a range and optional step count,
  `stepper` with integer bounds, `segments` with two to four choices and
  a zero-based value, or `text` with a hint, required flag and grapheme
  limit. Adjacent rows with the same `group` share a plate. Search uses
  section and row labels, choices and optional `keywords`.
- Add `ledgerkit.Order { lower, upper, hint }` for a strict numeric
  inequality. Apply checks all sections, reveals the first invalid setting
  and keeps saved values intact. Text errors appear on blur or Apply and
  clear as the user repairs them.
- Read `draft()` for pending edits and `preview(id)` during a drag.
  Persist `committed()` only when `revision` advances. Reset rolls the draft
  back to the last Apply. Undo after Apply restores the previous saved
  snapshot and advances the revision again. History holds up to 32 steps.
- Call `frame(view, elapsed_ms, reduce_motion)` after input or a size change.
  Paint `panel.lenses` in order, then `panel.ink`. Use `panel.targets` for
  accessibility and `fields` for real text editors. Advance animation while
  `panel.moving` is true. Send `.Pointer` in logical coordinates with seconds
  for timestamps, `.Activate` or `.Adjust` for accessibility, and `.Edit`
  with the full string after composition. Read `take_announcement()` once
  per event. A host can mirror geometry and invert horizontal input for RTL.
- Pass the actual safe viewport and any hinge rectangle in the same units.
  When both panes fit, the section list occupies the leading or upper pane.
  Small screens expose sections through the sidebar button. Very short
  windows page by whole rows. Allow at least 254 × 212 points for the
  complete controls. During transient keyboard compression an editor can
  remain open in a shorter pane and Return can still apply its value.

The core declares no host capabilities. Its display list can be consumed
by another Blood renderer, including a future BloodOS adapter. The two
hosts here are the generated AppKit/UIKit Metal app and the browser.
`build.py apple` stages the native app under `build/glass-form-settings/native`.
All platform hooks are applied only to the generated copy.

## Embed on the web

Load `Ledger.css` and import `Ledger.mjs` next to it. Give the host element
a size and `position: relative`. Pass a model to use your own settings.
Omitting the model selects the interactive display example.

```js
import { mountLedger } from "./Ledger.mjs";

const form = mountLedger(document.querySelector("#settings"), {
  model: { title: "Preferences", sections: [
    { id: "audio", title: "Sound", symbol: "speaker.wave.2", rows: [
      { id: "mute", label: "Mute audio", kind: "switch" },
      { id: "volume", label: "Volume", kind: "slider", max: 100,
        steps: 100, value: 64, unit: "%" }
    ] }
  ] },
  style: { accent: 0x6fe4ff },
  onCommit(values, event) {
    console.log(event.revision, values);
  }
});
form.configure({ radius: 24 });
```

Pass `image` for a same-origin or CORS-enabled backdrop. The component
uses solid plates when no source is available or increased contrast is
requested. Configure only the tokens you want to change. Use `snapshot()`
for draft and saved values, `replace(model)` for a fresh session,
`update({ hinge, rtl, scale })` for host changes and `close()` on unmount.
`createLedger(model)` exposes the same Wasm engine without a DOM mount.

## Verify

```sh
python3 -B prototypes/glass-form-settings/build.py test
node prototypes/glass-form-settings/tests/browser.cjs
python3 -B prototypes/glass-form-settings/build.py apple
cd build/glass-form-settings/native
blood test ledger
./bin/bk lint
./bin/bk check
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The portable tests require Node. The offline browser tests additionally
require Playwright and Chrome with WebGPU. The Apple app accepts
`BK_LOOK_SCENE` values `edit`, `invalid`, `search`, `profile` and `settings`
for repeatable captures. The bundled alpine photograph was generated
for this example.
