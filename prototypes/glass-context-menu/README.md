# Loom

A photo context menu, pull-down and nested album and label menus share one
Blood model. The example extends Folio’s interaction model and uses the
post-#122 optics through the Drift and Relay builders. It reads Headlands.jpg
from the composer prototype. It needs no Vesper or Atlas files. Apple host
changes are applied only inside the disposable generated app.

![Regular dark menu with the album cascade](captures/webgpu-dark-submenu.png)

## Try it

Run from the BloodKit root with Blood 0.0.25, Python 3 and Node. Browser
checks need local Chrome, Playwright and pngjs. Apple builds need Xcode
with the Metal component.

```sh
p=prototypes/glass-context-menu
python3 -B "$p/build.py" test
node "$p/tests/browser.cjs"
node "$p/tests/proof.cjs"
python3 -B "$p/build.py" apple
cd build/glass-context-menu/native
./bin/bk check
./bin/bk build mac
./bin/bk build ios --resource "$PWD/Headlands.jpg"
for scene in menu submenu checked labels focused trash closed settings \
  menu-clear menu-regular menu-tinted submenu-clear submenu-regular submenu-tinted trash-tinted; do
  BK_LOOK_SCENE="$scene" ./bin/bk audit
  BK_LOOK_SCENE="$scene" ./bin/bk audit --stress
done
```

The web outputs are in build/glass-context-menu. Open ContextMenu.html or
Inline.html offline. Add `?canvas` for software rendering or `?v=2` for
the open album submenu. Right-click, Control-click, hold for half a second
on touch, or use the photo-name trigger. Hover over Add to Album and cross
the neighboring actions diagonally. A mouse opens the trigger menu on the press,
so one press, drag and release picks an action. Letting go where it started
leaves the menu open. The pointer trajectory projects onto
the near edge of the child panel. A pause over another action expires the
corridor after 220 ms. Touch and narrow panes drill into the next page.

Use arrows, Home, End, Return, Space and Escape. Type a label prefix to
select it. Repeating the same letter cycles matches. The demo reserves F
for Favorite and 1 and 2 for the example states. The four quick actions
reuse the same command IDs as Copy Name, Share, Favorite and Move to Trash.
The photo record is in memory. Trash is reversible. Share, Save As and Get
Info show previews, with no external sharing or file writes. Copy Name
writes the name to the clipboard.

The sliders button opens Appearance & Physics. Change tint, diffusion,
refraction, spring, accent and layout, then use Copy Blood initializer.
Regular follows system appearance. Clear and tinted glass meter the photo
to choose ink. Increased contrast uses solid plates.

## Blood

Depend on the core package named loomkit. The following function also runs
in the example tests.

```blood
fn file_menu() -> loomkit.Menu {
    let root = loomkit.Page { id: "file", heading: "Document" }
    root.items.push(loomkit.Item { id: "copy", label: "Copy", symbol: "doc.on.doc", keys: "⌘C", quick: 1u32 })
    root.items.push(loomkit.Item { id: "save", label: "Save As…", keys: "⇧⌘S" })
    let pages: Vec<loomkit.Page> = Vec.new()
    pages.push(move root)
    let menu = loomkit.Menu {}
    let _ = menu.set(move pages)
    move menu
}
```

Give pages unique IDs and items unique IDs within their page. Set child to a
page ID, checked and checkable for a toggle, separate for a divider, and
destructive for a destructive action. A page heading never receives focus.
Use distinct quick slots 1 through 4 for leaf actions with symbols. They
collapse before paging. Keyboard focus remains on the corresponding labeled
row. Use show with a logical anchor or center, send point and key events,
and call frame with elapsed milliseconds until moving becomes false.
The host performs the returned command and supplies updated state.

## Web embed

Copy Loom.css and Loom.mjs beside your page. Supply a decoded, opaque,
same-origin or CORS-enabled image cropped with object-fit cover. Give the
positioned host a real size and keep the trigger outside it.

```html
<link rel="stylesheet" href="./Loom.css">
<button id="actions">Actions</button>
<div id="photo" style="position:relative;height:540px">
  <img src="./Headlands.jpg" alt="Headlands" style="width:100%;height:100%;object-fit:cover">
</div>
<script type="module">
import {mountLoom} from "./Loom.mjs";
const host = document.querySelector("#photo");
const pages = [{id:"file",heading:"Document",items:[
  {id:"copy",label:"Copy",symbol:"doc.on.doc",keys:"⌘C",quick:1},
  {id:"save",label:"Save As…",keys:"⇧⌘S"}
]}];
const menu = await mountLoom(host, document.querySelector("#actions"),
  host.querySelector("img"), pages, {onCommand: event => console.log(event.id)});
</script>
```

The module includes import-free Wasm. Call menu.close() on unmount or
before changing the source photo. A host can supply a hinge function that
returns an exclusion box in logical leading-edge stage coordinates. The
keys field displays shortcut glyphs. Register app-specific shortcuts in
the host. Use createLoom(pages) directly for a custom renderer.

## Evidence and limits

The Wasm sweep checks viewport and hinge containment, row targets and
diagonal movement in both cascade directions. The browser suite checks
the demo and independent module, keyboard behavior, RTL, touch, contrast and
rendering. The [captures](captures) include both browser renderers and
appearances at three clarity settings, with a submenu open and with a named
control, 20 in all. The proof measures every line of menu text against the
real pixels behind it, at least 4.5:1, disabled actions aside. The proof
compares the full host with the menu hidden, then every composited pixel
outside a 48 px shadow allowance against that host. It also requires each
clarity change to alter the rendered scene. The browser comparison does
not establish Metal pixel identity. Native visual verification is pending.
