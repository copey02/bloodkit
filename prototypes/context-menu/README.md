# Folio · Context Menu

Folio puts a context menu over a photograph. It uses one Blood menu for
AppKit and UIKit with Metal, and for an offline Wasm preview with WebGPU
and Canvas. A separate adapter supports the stock Blood `ui.kit.menu_with`
call. The prototype leaves the installed BloodKit package unchanged.

## Try it

Use Blood 0.0.25. Run the builds one at a time from the repository root.

```sh
python3 prototypes/context-menu/build.py web
open build/context-menu/ContextMenu.html

python3 prototypes/context-menu/build.py mac
open build/context-menu/native/build/Folio.app

python3 prototypes/context-menu/build.py ios
xcrun simctl install booted build/context-menu/native/build/ios-sim/Folio.app
xcrun simctl launch booted dev.bloodkit.folio
```

Substitute a simulator UDID for `booted` when multiple devices are running.
The web build also writes `Inline.html` for an embedded preview. Both pages
contain their own artwork, shaders and Wasm. Append `?canvas` to force the
software path or `?v=2` to start in the album submenu.

- Right-click or Control-click the photo. Release to keep the menu open,
  or drag to an action and release to choose it. Hover over **Add to Album**,
  then move diagonally into the second panel.
- On touch, press and hold for half a second or tap the photo name. Moving
  more than 10 points before the hold completes cancels the gesture. Tap the
  back row to leave a submenu. Tapping outside closes the whole menu.
- Use the arrows, Home, End, Return, Space and Escape. Escape goes back one
  level. On Mac and web, Shift+F10 opens the menu, typing finds a label and
  Tab dismisses it. Try **F** for Favorite and **⌘C** for Copy Name.
- Use **1** and **2** to compare the main menu and the album submenu.
  Try **Label** before and after choosing a color. **Remove Label** becomes
  available once a color is set.
- Open **Customize glass** to change the material, accent, icons, tint, blur,
  refraction, spring, corners, width and row height. **Copy style** exports
  a `contextmenu.Style` expression. Slow playback affects animation only.

Use the photo button to choose a different image, or drop one on the Mac or
web demo. Favorites, albums, labels, Trash and Undo change the example's
in-memory record. Your files and photo library stay untouched.

## Use the Blood component

Add [core](core) to your workspace and depend on `contextmenu`. Keep a
`Menu` per invocation site. A page is an ordered list of actions. A child
names another page. A separator belongs to the next item. The owner receives
a command ID only when someone chooses an enabled leaf.

```blood
let root = contextmenu.Page { id: "photo", title: "Photo" }
root.items.push(contextmenu.Item { id: "save", label: "Save", symbol: "heart" })
root.items.push(contextmenu.Item { id: "send", label: "Send to", child: "people" })
root.items.push(contextmenu.Item { id: "trash", label: "Move to Trash",
    symbol: "trash", destructive: true, separate: true })

let people = contextmenu.Page { id: "people", title: "Send to" }
people.items.push(contextmenu.Item { id: "alex", label: "Alex" })
let pages: Vec<contextmenu.Page> = Vec.new()
pages.push(move root)
pages.push(move people)

let menu = contextmenu.Menu {}
let valid = menu.set(move pages)
let view = contextmenu.View { width: 800.0, height: 540.0 }
if valid {
    let _ = menu.show(contextmenu.Point { x: 124.0, y: 80.0 }, true)
    let _ = menu.key("down")
    let _ = menu.key("forward")
    let frame = menu.frame(view)
    assert(frame.layout.sub.page == "people")
    assert(menu.key("enter") == "alex")
}
```

- Call `set` when the actions or checkmarks change. Invalid pages, duplicate
  IDs within a page and missing children leave the previous menu intact.
  A branch cannot re-enter a page already on the current path.
- Pass pointer positions in points from the leading and top edges. Call
  `point(view, phase, position)` for context clicks, holds, hover, press,
  movement, release and cancellation. Map physical arrows to `forward`
  and `back` using the current writing direction.
- Pass elapsed milliseconds to `frame(view, ms, reduced, speed)`. Schedule
  another frame while `moving` is true. Use the settled rows in `layout`
  for input and accessibility, even while the glass is animating. An enabled
  row can be invoked directly with `pick(panel, index, true)`.
- Supply the safe drawing area in `View`. For a spanning display, supply
  the hinge as an exclusion strip in the same coordinates. A narrow or
  touch layout replaces the parent with a back row. Short menus paginate
  when the actions cannot fit at the minimum row height.

See [the photo actions](example/src/photo.blood) for shortcuts, swatches,
symbols, checked and disabled items, and [the interaction tests](core/src/tests.blood)
for complete event sequences.

## Connect a host

**Apple.** `build.py apple` creates a disposable app under
`build/context-menu/native` with a private copy of BloodKit. The [adapter](apple/input.blood)
receives canvas input and exposes accessible actions. The [Metal pass](apple/surface.blood)
meters the photo beneath each panel and uses the same lens profile as the
web preview. On iOS 27.1 and newer the [hinge observer](apple/hinge.inc)
reports the Duo's fold state. The full-screen demo reserves a 12-point strip
at the midpoint of the longer screen axis while unfolded.

**Web.** [The Wasm bridge](web/bridge.js) creates separate menu handles.
Use `contextEngine(bytes)(pages)` with your own page data. The [controller](web/menu.js)
handles focus, pointer capture, touch and keyboard input. It expects a
stage containing two named `role="menu"` elements, a trigger and host
callbacks like those in [the example](web/demo.js). The example dispatches
a `command` event with the selected ID and photo state. Call `close()`
when removing the controller. The browser draws from the supplied photo.
A different host needs to supply its own backdrop and icon mappings.

**Stock Blood UI.** Add [compat](compat) alongside the core package and
depend on `glass`. Change `ui.kit.menu_with` to `glass.menu_with` to keep
the existing state, entries, config, callback indices and dismissal policy.
Use `glass.menu_styled` with the exported style after the config for a
custom plate. This adapter uses the stock renderer's glass surface and
flat `MenuEntry` list. Use the core API above for nested pages, pointer
tracking and custom optics. See [the headless host](compat/src/tests.blood).

## Verify

```sh
python3 prototypes/context-menu/build.py test
node prototypes/context-menu/tests/browser.cjs

python3 prototypes/context-menu/build.py apple
cd build/context-menu/native
blood test folio
./bin/bk lint
./bin/bk check
./bin/bk audit --engine native --no-cache
./bin/bk audit --engine native --stress --no-cache
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The first command checks Blood, exercises the Wasm layouts and commands,
and compiles the exported style in a stock UI host. Browser tests require
Playwright and Chrome with WebGPU. They run offline against both renderers,
exercise keyboard and touch input, and sample text contrast on the print,
a bright image, a dark image and stripes. The Apple builds require Xcode.
