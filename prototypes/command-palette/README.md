# Beacon · Command Palette

Beacon opens a searchable list over a photo. Try **nt**, press **Tab** to
select **Night Drive.png** and press **Return** to change the photo. Open
the palette again with **⌘K**. The checkmark follows the current file.
The blue highlight follows your selection.

The standalone [Blood component](core/src/palette.blood) uses the command
engine from [the composer's command menu](../command-menu/core), the fold
geometry and material from [Folio](../context-menu/core), and the glass
renderers from [Drift](../popover). The [photo example](example/src/demo.blood)
owns the files, favorites and actions. Everything builds under
`build/command-palette/`. The installed BloodKit package stays unchanged.

## Try it

Use Blood 0.0.25 and run one build at a time from the repository root.
The Apple apps also need Xcode and the Metal toolchain.

```sh
python3 prototypes/command-palette/build.py web
open build/command-palette/CommandPalette.html

python3 prototypes/command-palette/build.py mac
open build/command-palette/native/build/Beacon.app

python3 prototypes/command-palette/build.py ios
xcrun simctl install booted build/command-palette/native/build/ios-sim/Beacon.app
xcrun simctl launch booted dev.bloodkit.beacon
```

Use a simulator UDID in place of `booted` if several devices are running.
Both `CommandPalette.html` and the embedded `Inline.html` include their
Wasm, shaders and pictures. They work offline. Append `?canvas` to force
Canvas or `?v=2` to open the search example. The style panel reports the
active web renderer.

| Input | Behavior |
| --- | --- |
| ⌘K or the command button | Toggle the palette. The web example also accepts Ctrl+K. |
| Type in the search field | Filter on labels and aliases. Try `ngd`, `png` or `heart`. |
| ↑ or ↓ | Move through enabled results, wrapping at the ends. |
| Tab or Shift+Tab | Jump to the next or previous group. Within a single group, move one result. |
| Return or Run | Invoke the highlighted command once. |
| Escape or tap outside | Dismiss without invoking a result. The × clears a nonempty query. |
| Swipe or scroll | Reveal more results without wrapping. Tap the footer arrows to step one at a time. |

Use **Open photo…** or the photo toolbar to try your own image. The Mac
and web demos also accept a dropped image. Favorites apply to the current
photo for this session. The demo keeps one imported image at a time and
leaves your original files alone.

**Customize glass** adjusts material, tint, blur, refraction, spring,
accent, icons, width, corners and row height. **Copy style** exports a
`palette.Style` expression. Playback speed belongs to the preview. If the
browser denies clipboard access, it selects the text for manual copying.

## Supply a catalog

`python3 prototypes/command-palette/build.py stage` creates a private
workspace with the `commands`, `contextmenu` and `palette` packages, the
example and the Wasm host. Edit the files in this prototype. Staging
refreshes the generated copies.

```blood
let p = palette.Palette {}
let items: Vec<commands.Item> = Vec.new()
items.push(commands.Item { id: "open", label: "Open photo…", group: "Commands", keys: "⌘O" })
items.push(commands.Item { id: "night", label: "Night Drive.png", group: "Files", aliases: "image" })
assert(p.set(move items))

let view = contextmenu.View { width: 680.0, height: 540.0 }
p.show()
p.filter("nt")
let _ = p.key("tab")
let f = p.frame(view, 0.0, true)
assert(f.rows.len() == 2u64 && p.active() == "night")
assert(p.key("enter") == "night" && !p.opened)
```

- Keep one `Palette` per mount. Call `set` when the catalog changes. A
  duplicate or blank ID, blank label or nested page rejects the replacement
  and leaves the old catalog intact. Use the command menu for submenus.
- Pass committed text to `filter`. Matching favors exact words and prefixes
  over substrings, aliases and ordered letters. The best match determines
  group order. Each visible row carries its original label as grapheme-safe
  runs. An alias-only match leaves the label unmarked.
- Pass `key` the names `up`, `down`, `home`, `end`, `tab`, `backtab`,
  `clear`, `enter` or `escape`. Send pointer phases to `point`, wheel steps
  to `scroll` and accessibility activations to `pick`. Dispatch only a
  nonempty returned ID. The host registers shortcuts and confirms any
  destructive action. A row's `keys` string only supplies the badges.
- Supply the usable width and height in points after safe areas and the
  keyboard. Coordinates start at the leading and top edges. Pass a hinge
  rectangle in the same space. A palette stays in a single segment.
  Scrolling keeps targets at least 44 points tall. The footer and headings
  yield space as the viewport shrinks.
- Pass elapsed milliseconds, the reduced-motion preference and optional
  playback speed to `frame`. Request another frame while `moving` is true.
  Use the settled row positions for input and accessibility. Render the
  selection with `pill` and the opening with `progress`. Resolve the
  surface with `style.glass` and export settings with `style.literal()`.

## Connect a host

**Apple.** [The example](apple/draw.blood) uses native toolbars, a native
text editor, photo and file pickers, and a settings sheet. The
[canvas adapter](apple/input.blood) maps keyboard, pointer and VoiceOver
events to the component. [Metal](apple/surface.blood) draws the surface,
selection, thumbnails, badges and match emphasis. The [build script](build.py)
stages these hooks in a disposable `bk new` app. It uses Folio's fold observer
and reserves 12 points across the middle of the longer display axis on
the unfolded Duo. The full-screen demo assumes a centered crease.

**Web.** Call `paletteEngine(bytes)(items)` with an array of command objects
for an independent Wasm handle. Omitting the array selects the photo demo.
The [controller](web/palette.js) mounts into the [dialog and trigger](web/index.html).
The host supplies the backdrop, style, icons and callbacks as shown in
[the demo](web/demo.js). The editor keeps its selection and IME session
across result changes. The demo dispatches a `command` event with the
chosen ID and photo state. Call `close()` on unmount. Both renderers
sample the supplied image under the panel. The host must provide a
backdrop for other content.

**Stock Blood UI.** The pinned toolkit has no standalone palette control.
The optional [adapter](compat/src/entries.blood) accepts the entries for
`ui.kit.menu_with`. Call `glass.open_palette(mut p, entries.view_of())`,
then use `glass.menu_index(entries.view_of(), chosen)` to recover the
original callback index, including section headers and separators. Supply
a renderer and dispatch the action in your host.

## Verify

```sh
python3 prototypes/command-palette/build.py test
node prototypes/command-palette/tests/browser.cjs

python3 prototypes/command-palette/build.py apple
cd build/command-palette/native
blood test beacon
./bin/bk lint
./bin/bk check
./bin/bk audit --engine native --no-cache
./bin/bk audit --engine native --stress --no-cache
./bin/bk build ios --device --resource "$PWD/Headlands.jpg" \
  --resource "$PWD/night-drive.png" --resource "$PWD/low-tide.png"
```

The test build checks the core, example, stock adapter, Wasm bridge,
geometry and a copied style compiled back into Blood. The offline browser
tests require Playwright and Chrome with WebGPU. They exercise keyboard,
touch, IME, focus, image replacement and fold geometry. They compare
rendered pixels and sample label contrast on four backgrounds with the
default style. Recheck contrast after changing the accent or material.
