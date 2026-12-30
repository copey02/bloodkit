# Glass command menu

One Blood menu powers the model and effort pickers, a searchable command palette and the image actions in the [composer](../composer). The catalog and drafts are local. Selecting a model updates the draft and sending adds a message to the demo conversation.

## Try it

Run from the BloodKit repository root with Python 3 and the pinned Blood compiler. The Apple builds also need Xcode.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 prototypes/command-menu/build.py web
open build/command/CommandMenu.html

python3 prototypes/command-menu/build.py mac
open build/command/native/build/Composer.app

python3 prototypes/command-menu/build.py ios
# With a booted simulator
xcrun simctl install booted build/command/native/build/ios-sim/Composer.app
xcrun simctl launch booted dev.bloodkit.commandmenu
```

The two HTML outputs contain the Wasm modules, shader and picture. Open them directly. `Inline.html` fits an embedded preview. Append `?v=2` to start in the palette or `?v=3` for image actions.

| Try | What happens |
| --- | --- |
| Start a draft, then pick another model | The checkmark moves only after selection. The text and files stay in the draft. |
| Press ⌘K on Mac, Ctrl+K on other desktops, or tap the command symbol | Search across groups and nested actions. Try `openai`, `swatch` or `crop`. |
| Open “Switch model” from a filtered palette, then go back | The parent query and highlighted row come back. |
| Right-click or long-press the landscape, or use the ellipsis | Preview the original image, attach it, or choose a prompt. A prompt appends text and adds the print once. |
| Queue a draft, then search for `edit` | The palette offers to restore the queued message. |
| Open the sliders on the web | Tune the glass, radius, row height and timing. “Copy Blood style” gives a `commands.Style` literal. |

Use the arrow keys to move, Return to choose and Escape to go back or dismiss. On the web you can also press the model button, drag to a row and release. On iPhone, opening the picker leaves the keyboard away until you tap Search. The sheet scrolls at short heights and at larger text sizes.

## Use the core separately

Add [core](core) to a Blood workspace and depend on `commands`. It requires no capabilities. Keep one `commands.State` per open menu. Build the pages when the menu opens so checks, disabled items and conditional actions reflect the current app state.

```blood
let files = commands.Page { id: "files", title: "Files", placeholder: "Search files…" }
files.items.push(commands.Item { id: "open", label: "Open…", group: "File", aliases: "browse import" })
files.items.push(commands.Item { id: "export", label: "Export", group: "File", disabled: true })
let pages: Vec<commands.Page> = Vec.new()
pages.push(move files)
let menu = commands.State {}
menu.open(move pages, "files")
let _ = menu.handle(.Query("browse"))
assert(menu.handle(.Accept) is .Run(item) && item.id == "open")
```

- [State and events](core/src/menu.blood) use stable IDs. Give pages distinct IDs and keep item IDs unique across the pages searchable together. `child` links to a page. A page with `deep: true` also searches descendants. A group of `"-"` inserts a separator. Set `checked` from app state.
- Render `menu.view` and pass input to `menu.handle`. `.Stay` updates the view, `.Closed` cancels, and `.Run(item)` closes the menu and returns one action. The caller performs it. The key hints on items are labels. The host binds the shortcuts.
- [Layout](core/src/layout.blood) takes the safe area and an anchor in points. The panel is in host coordinates. The list is local to the panel and row positions are relative to the scrolling content. Use `reserved` to keep a fit-to-content sheet steady during filtering.
- [The example catalog](example/src/catalog.blood) owns the sample model names, prompts and actions. To supply your own catalog in Wasm, keep `const menu = mountCommands(bytes)` and call `menu.present(root, true, {}, pages)`. Send input through `menu.event(kind, value)` and release the instance with `menu.close()`. The [Wasm tests](tests/wasm.cjs) exercise that API with separate instances.

## Host integration

The prototype uses the existing composer’s host and artwork. The [builder](build.py) stages a disposable app in `build/command/native`. It applies checked substitutions to that copy and fails if an expected hook changes. The installed BloodKit package and generated apps outside this directory are unchanged.

- [Mac](apple/panel.blood) uses a native AppKit editor and scroll view with a Metal-rendered frosted surface, rows, SF Symbols and hit regions. The panel follows the trigger or the click point.
- [iPhone and Duo](apple/sheet.blood) use a UIKit sheet, system search field, native navigation buttons and individual accessible Metal rows. UIKit chooses the outer material, geometry and transition. Row height stays touch sized.
- [Web](web/panel.js) uses DOM text, input, accessibility and scrolling. The composer and menu share a WebGPU device and artwork texture. A live conversation, a touch sheet or an unavailable GPU canvas uses browser backdrop filtering. Search and navigation run in Blood compiled to Wasm on both paths.

## Verify

```sh
python3 prototypes/command-menu/build.py test
# Optional offline browser checks with Chrome installed and Playwright on NODE_PATH
node prototypes/command-menu/tests/browser.cjs

python3 prototypes/command-menu/build.py apple
cd build/command/native
./bin/bk lint
./bin/bk test
./bin/bk check
./bin/bk audit --stress
for scene in models palette context; do
    BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --stress
    ./bin/bk look mac --scene "$scene"
done
```

Apple launches normally start with the menu closed. For a reproducible example, set `BK_LOOK_SCENE` to `models`, `effort`, `palette` or `context`. Prefix it with `SIMCTL_CHILD_` for `simctl launch`. The device build uses the same Quick Look framework and Headlands resource as the simulator.
