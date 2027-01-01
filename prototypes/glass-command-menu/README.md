# Chord

Chord presents the same commands in a searchable palette and an anchored
context menu. In the print room demo, use **Actions → Color treatment →
Nocturne**, then open the palette. Nocturne now appears under Recent. Undo
restores the print and keeps the command in history.

[Beacon](../command-palette) handles search, grouping and keyboard selection.
[Folio](../context-menu) positions menus, tracks pointer movement and handles
navigation through submenus. [Chord's Blood component](core/src) turns one
catalog into both views. The [print room](example/src) is a replaceable host.

## Run it

From the BloodKit repository root, use the pinned Blood 0.0.25 toolchain.
The Apple examples also need Xcode and Metal. The web build needs Python 3
and Blood with the Wasm target.

```sh
python3 -B prototypes/glass-command-menu/build.py web
open build/glass-command-menu/Chord.html

python3 -B prototypes/glass-command-menu/build.py mac
python3 -B prototypes/glass-command-menu/build.py ios
```

The offline demo includes all three prints. `Inline.html` is the same demo
with a 556 px stage for embedding. Try `?renderer=canvas`, `?mode=context`,
`?mode=idle` or `?q=silver`. The sliders button opens the glass settings.
Adjust the material and geometry, then use **Copy Blood style** for a
`chordkit.Style` literal.

| Input | Result |
| --- | --- |
| ⌘K or tap the search pill | Open the palette. ⌘K again closes it. |
| Type, ↑ or ↓, Return | Filter, select and run a command. Tab and Shift-Tab move between groups. |
| Actions, right-click, Control-click or Shift-F10 on the canvas | Open the context menu. Drag from the pointer to a row and release to run it. |
| Touch and hold the exposed print | Open a context menu after half a second. Lifting in place leaves it open. |
| Hover over a branch, or type its initial and press → | Open the submenu. ← or Escape backs out one level. Directions reverse in RTL. |
| Tap a branch on touch screens | Drill into it. Use the labeled Back row to return. |
| ⇧⌘P, ⇧⌘F, ⌘1 through ⌘3 | Toggle pin, toggle favorite, switch prints. |
| Undo, ⌘Z or ⇧⌘Z | Undo or redo changes. While typing, the editor owns text undo. |

The web host also accepts Control in place of Command. Browsers can reserve
shortcuts, so each command has a pointer and touch route. Desktop flyouts
open after a short hover delay and stay open during diagonal travel. The
layout uses one side of a fold at a time. The print fills the window.

## Use the Blood component

Keep a `Menu` per invocation site. Supply the viewport in logical points,
draw its frame, and dispatch a returned action once from your event handler.
This example invokes the same leaf from both surfaces.

```blood
let catalog = chordkit.Catalog { title: "Library" }
catalog.items.push(chordkit.Command { id: "share", label: "Share" })
catalog.items.push(chordkit.Command {
    id: "link", parent: "share", label: "Copy link", group: "Share",
    aliases: "url", symbol: "link", keys: "⇧⌘C",
})
let menu = chordkit.Menu {}
assert(menu.replace(move catalog))
menu.configure(chordkit.Style { width: 480.0, blur: 4.0 })
let view = contextmenu.View { width: 900.0, height: 620.0 }
menu.show("url")
let _ = menu.frame(view)
assert(menu.handle(.Key("enter")) == "link")
menu.context(contextmenu.Point { x: 90.0, y: 170.0 }, true)
let _ = menu.frame(view)
let _ = menu.handle(.Activate("share"))
let _ = menu.frame(view)
assert(menu.handle(.Activate("link")) == "link")
assert(menu.history().len() == 1u64)
```

- Use unique, stable IDs and nonblank labels. A parent ID turns an item
  into a branch. Branch labels are searchable aliases of their leaves.
  A disabled branch disables every descendant, including its shortcuts.
  `replace` rejects duplicate IDs, missing parents, cycles and conflicting
  shortcuts atomically. The shortcut strings use the glyphs in the table.
  Reserve ⌘K, ⌘Z, ⇧⌘Z and IDs beginning with `:` for the component.
- `frame(view, elapsed_ms, reduced_motion)` returns lenses, drawing
  instructions and accessibility targets in the same coordinate space.
  Request a new frame after input and while `moving` is true.
  `selection()` reflects new input even before a frame has been drawn.
- Handle empty results as navigation. `:focus` requests the search
  editor, `:style` opens host styling when `menu.tools` is enabled, and
  `:undo` / `:redo` request host history. Other results are leaf IDs.
  Present a persistent, dismissible banner with `menu.feedback(text, true)`
  for reversible edits. Read `take_announcement()` once per event.
- `history()` returns up to three distinct leaf IDs. Pass those IDs in
  `Catalog.recent` when rebuilding a catalog or call `restore` to load a
  saved list. An empty query promotes those rows. Typing restores their
  original groups. Invalid and duplicate history entries are ignored.

## Embed on the web

Serve the generated `Chord.css` and `Chord.mjs` beside this page. The
module includes Wasm. Each mount owns independent state.

```html
<link rel="stylesheet" href="./Chord.css">
<section id="library" style="position:relative;height:500px"></section>
<script type="module">
  import { mountChord } from "./Chord.mjs"
  let pinned = false
  function catalog(recent = []) {
    return { title: "Library", recent, items: [
      { id: "pin", label: pinned ? "Unpin" : "Pin", keys: "⇧⌘P",
        checkable: true, checked: pinned, symbol: "pin" }
    ] }
  }
  function toggle() {
    pinned = !pinned
    menu.replace(catalog(menu.snapshot().recent))
  }
  const menu = mountChord(document.querySelector("#library"), {
    catalog: catalog(),
    onCommand(id) {
      if (id !== "pin") return
      toggle()
      menu.feedback(pinned ? "Pinned" : "Unpinned", true)
    },
    onUndo() { toggle(); menu.feedback("Change undone") }
  })
  menu.show()
</script>
```

Use `context(x, y)` for a keyboard-opened menu at a logical point,
`configure(style)` to apply a style, and `close()` when unmounting. Pass
`image` for a local or CORS-enabled photograph, `symbols` for custom 24-point
SVG paths and `onRecent` to persist IDs. With no image the surface is opaque.
Use `globalKeys: true` only if one mount owns the page shortcuts.
`fitKeyboard: true` sizes the menu to the visible viewport. The [adapter](web/menu.js)
uses a native HTML text input, a listbox, menus and a live region.
`createChord(catalog)` exposes the lower-level Wasm bridge for other hosts.

## Implementation and checks

[Apple staging](apple/stage.py) generates an isolated app with AppKit or
UIKit, Quill's native search editor, the system undo manager and a native
settings sheet. Glint's Metal lenses and ink draw the controls. The same
Blood code runs in Wasm with WebGPU and a Canvas 2D fallback. The print
room applies color changes in memory and keeps 32 undo steps. Move to Trash
only changes the demo collection. Only recent IDs persist between sessions,
in Apple defaults or browser storage when available.

Build output and generated host adaptations stay under
`build/glass-command-menu/`. The prototype uses the local Last Lift print
and reuses Water Lilies from [Opal](../glass-color-picker) and The Coast from
[Solstice](../glass-date-picker). The shipping BloodKit package is unchanged.

```sh
python3 -B prototypes/glass-command-menu/build.py test
node prototypes/glass-command-menu/tests/browser.cjs
python3 -B prototypes/glass-command-menu/build.py apple
cd build/glass-command-menu/native
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The test target needs Node.js. The browser test needs Playwright and a
Chrome installation with WebGPU. It runs offline and exercises the WebGPU
and forced Canvas paths, including touch, IME composition, keyboard
navigation, focus return, history, style export and independent embeds.
For native screenshots, set `BK_LOOK_SCENE` to `home`, `filter`, `context`,
`flyout`, `notice`, `idle` or `settings`.
