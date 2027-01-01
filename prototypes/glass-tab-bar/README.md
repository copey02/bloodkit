# Harbor

Open **Swell**, then open the tab switcher and mute it. Drag **Shore** past
**Cove**. Middle-click **Cove** and choose **Keep open** to leave its edit
intact. On a phone, pull a tab past the end of the strip to see the name of
the document it will move beside. Release to commit or drag back to cancel.

Harbor is a floating Clear Glass document tab bar. [Cove](../tab-bar/)
supplies the sliding lens and its glass material. [Drift](../popover/)
places the switcher and close confirmation. [Glint](../glass-controls/)
supplies drawing commands and the Metal and web rendering paths. Harbor
adds a pinned group, variable tab widths, drag reordering, overflow and
document state. The prototype lives outside the shipping BloodKit API.

## Run the photo workspace

Use Python 3 and the Blood compiler pinned in the repository's
`workspace.blood`. Run one build at a time from the repository root.
The Apple examples also need Xcode and the Metal toolchain.

```sh
python3 -B prototypes/glass-tab-bar/build.py web
open build/glass-tab-bar/Harbor.html

python3 -B prototypes/glass-tab-bar/build.py mac
python3 -B prototypes/glass-tab-bar/build.py ios
```

`Harbor.html` fills a window. `Inline.html` embeds the same demo at 574 px
high. Both include the photographs, shaders and Wasm, work offline and
fall back from WebGPU to Canvas. Append `?renderer=canvas` to force Canvas.

The photos come from the existing prototype galleries. The heart changes a
favorite. The checkmark saves it in this window and clears the unsaved dot.
A new tab opens a monochrome study. Swell demonstrates audio state and
mute requests without playing sound. The example never writes to Photos,
changes files or persists edits across launches.

The sliders button opens **Customize glass**. Tune the strip and tab widths,
corner radius, tint, blur, refraction, stretch and accent. Choose **Copy Blood
style** to use the current `harborkit.Style` in another workspace.

| Action | Controls |
| --- | --- |
| New tab | + or ⌘T |
| Close a tab | × on the selected tab or in the switcher, middle click, or ⌘W for the active tab |
| Jump to a tab | ⌘1 through ⌘8 by position, ⌘9 for the last tab |
| Select a neighbor | Arrows or Control+Tab and Control+Shift+Tab |
| Select the first or last tab | Home or End |
| Reorder within a group | Drag, Shift+Left/Right, or the switcher's move buttons |
| Pin or unpin | Pin button beside the document in the switcher |
| Switcher | Overlapping squares, then arrows, Page Up/Down and Return |
| Move focus and activate | Tab, Shift+Tab, Space or Return |
| Cancel a drag, dismiss a panel or keep a document open | Escape |
| Save a favorite or customize glass | ⌘S or ⇧⌘G |
| Close the Mac window | ⇧⌘W |

On the web, Ctrl can substitute for ⌘. Browsers and operating systems
reserve some shortcuts. The buttons and switcher remain available.

## Embed the Blood strip

`python3 -B prototypes/glass-tab-bar/build.py stage` creates a workspace
under `build/glass-tab-bar/source`. Depend on `harborkit` and `contextmenu`.
The following code runs in a host's initializer or a Blood test.

```blood
let docs = harborkit.Model { active: "draft" }
docs.tabs.push(harborkit.Tab { id: "map", title: "Map", icon: "mountain.2", pinned: true })
docs.tabs.push(harborkit.Tab { id: "draft", title: "Notes" })
let bar = harborkit.Strip {}
assert(bar.replace(move docs))
bar.style.accent = 0x63E6DDu32
let view = contextmenu.View { width: 760.0, height: 540.0 }
let initial = bar.frame(view)
assert(initial.active == "draft")
assert(bar.set_dirty("draft", true))
assert(bar.request_close("draft") == "confirm")
let warning = bar.frame(view, 16.0, true)
assert(warning.pending == "draft")
let _ = bar.handle(.Key("escape"))
assert(bar.count() == 2u64)
```

Keep one `Strip` for each workspace. IDs must be unique, stable and
nonempty. Give each tab a single-line title and put pinned tabs first.
Omit `active` to select the first document. Invalid replacements leave the
previous state intact. Use `add`, `select`, `pin`, `reorder` (zero-based),
`set_dirty` and `set_audio` (`.Silent`, `.Playing`, `.Muted`) as documents change.
All close requests pass through `request_close`. A pending confirmation
binds to the document ID, including for a background tab.

1. Supply a usable viewport in logical points. Set `touch`, `scale`, `hinge`
   and `bar.dark` from the host. Keep at least 174 × 144 points in a usable
   pane after safe insets and the viewport margins. Below that size the
   strip returns no controls. The larger pane gets the entire strip.
2. Call `bar.frame(view, elapsedMilliseconds, reducedMotion)` before the
   first event and after input, resizing or a model change. Render
   `frame.panel.lenses` with `bar.material(opaque, frame.lift)` followed by
   `frame.panel.ink`. Schedule another frame only while `frame.panel.moving`.
3. Feed `bar.handle` keyboard, activation and pointer events. Use logical
   coordinates throughout. Mirror once in a right-to-left host, including
   the hinge and pointer. Send `.Cancel` on capture loss and `.Suspend` on
   backgrounding. A drag updates the order only on release.
4. Publish `frame.panel.targets`, their selected and disabled states and
   `frame.panel.focus` to accessibility. Read `bar.take_announcement()` after
   input. While a panel is open its controls own focus.
5. Watch `bar.revision` and read `bar.snapshot()` on a change. Use the event
   result to handle `new`, `close` and `audio` in the host. Add optional
   `harborkit.Tool` entries to `bar.tools` for workspace actions. The strip
   returns `tool:<id>` for those actions.

The [core](core/) has no platform capabilities. The [photo workspace](example/)
owns the sample documents and edits. The [Apple adapter](apple/) stages
AppKit, UIKit, Metal, shortcuts and accessibility in a generated app under
`build/glass-tab-bar/native`. A Linux or Wayland host can use the same
commands and state machine. This prototype ships Apple and web adapters.

## Embed the web component

Use `Harbor.css` and `Harbor.mjs` from `build/glass-tab-bar`. The module
includes the Wasm bytes. Give the host a size and a positioning context.

```html
<link rel="stylesheet" href="./Harbor.css">
<div id="tabs" style="position:relative;height:380px"></div>
<script type="module">
  import { mountHarbor } from "./Harbor.mjs"
  const bar = mountHarbor(document.querySelector("#tabs"), {
    model: { active: "draft", tabs: [
      { id: "map", title: "Map", icon: "mountain.2", pinned: true },
      { id: "draft", title: "Notes", dirty: true }
    ] },
    style: { accent: 0x63e6dd, tab: 144 },
    onChange(model, result) { console.log(result.action, model.active) }
  })
  // Call bar.close() when removing the workspace.
</script>
```

Pass a model even for an empty workspace (`{tabs: []}`). Omitting it loads
the photo example's model. Supply `image` as a URL or a function of the
current frame for a glass backdrop. Without a decoded image, the strip
uses an opaque material. Use `symbols` to add SVG paths by name.

Use `bar.configure({tint: 0.15})` to patch the style and `bar.update({dark: true})`
to change host preferences. `bar.replace(model)` accepts an entire model and
`bar.snapshot()` returns the current one. `bar.send("key", "new")` routes an
external command. Keyboard input is scoped to the control unless the host
opts into `globalKeys`. For a custom renderer, `createHarbor(model)` provides
the lower-level `view`, `frame` and `send` interfaces without a DOM mount.

## Verify

```sh
python3 -B prototypes/glass-tab-bar/build.py test
node prototypes/glass-tab-bar/tests/browser.cjs

python3 -B prototypes/glass-tab-bar/build.py apple
cd build/glass-tab-bar/native
blood test harbor
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --no-cache --notes --stress
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The test target needs Node for the Wasm sweep. It checks and lints the
isolated workspace, tests Harbor, the example, Cove and Drift, builds both
demos and exercises the compiled Wasm. The browser suite needs Playwright
and a WebGPU-capable Google Chrome. It runs both renderers offline, including
touch, keyboard, focus, drag cancellation and multiple independent mounts.
Use `BK_LOOK_SCENE=menu`, `dirty`, `confirm`, `pin` or `settings` for repeatable
Apple capture states. A device build requires signing.
