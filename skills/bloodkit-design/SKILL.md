---
name: bloodkit-design
description: Design the interface of a BloodKit app for Mac, iPhone, iPad and iPhone Duo. Use when creating an app's first screens, adding or redesigning a screen, choosing navigation, containers or controls, laying out a canvas, or adapting an app to the foldable iPhone Duo. Not for state, storage, networking or other changes that keep the interface as it is.
---

# BloodKit Design

How to choose what is on screen in a BloodKit app. The `bloodkit` skill and `docs/API.md` say how to write it: take exact
names and arguments from there or from `./bin/bk api show <name>` (`d.pages`, `CanvasScope.tap_region`), never from SwiftUI.

**Keep structure and controls native, and spend custom design on content.** AppKit and UIKit supply navigation, bars, sheets,
fields and switches. Draw your own only what the app is about: a timeline, a board, a chart. Follow the user's
direction and the app's existing design before any default here.

## Before you write `draw`

1. Name the one main task of the screen and what people need to see first.
2. Choose the structure from the table below. `./bin/bk recipe list` has a working example of most of them.
3. Read Apple's guidance for the parts you are unsure of, in the `apple-hig` skill if it is installed or else in the
   [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/). Its SwiftUI and UIKit names are not BloodKit calls.
4. For iPhone, plan the closed and the open iPhone Duo from the start: [references/iphone-duo.md](references/iphone-duo.md).

## Choose the structure

| People need to | Use | Notes |
|---|---|---|
| Move between the main areas | `app.destination` | Tabs on iPhone, sidebar on the Mac. Use `app.page` for an app with one area |
| Pick an item and read or edit it | `d.pages(path)` with `app.nav_path` | Beside the list where there is room, pushed where there isn't. Recipe `master-detail` |
| Inspect an item without leaving the list | `d.detail`, and `d.pushed_page` in compact width | The Mac's inspector. Same item ID in both. Recipe `inspector` |
| Scan rows of text | `d.virtual_list` or `d.collection` | On the Mac, `c.column` makes it a table. Use one when people compare values |
| Browse by picture | `d.grid`, or `d.adaptive_collection` when a detail opens beside it | The second turns into rows when narrow. Recipe `adaptive-grid` |
| Change values or settings | `p.form` with sections | On the Mac, app settings go in `app.settings_window` |
| Do one short task and return | `app.sheet` | Always `sh.cancel`; add `sh.dirty` when work can be lost. Recipe `sheet-form` |
| Confirm something destructive | `fx.confirm_destructive` | Where it can be undone, act at once and offer `fx.notice` with Undo |
| Give full attention to one thing | `app.cover` | A player uses `app.accessory` and `c.now_playing` |
| Work on something no built-in view shows | `p.canvas`, `d.canvas`, `s.canvas` | Navigation and commands stay native |

Check the Capability Matrix in `docs/API.md` before you promise a map, web, camera, video or PDF view.

## Choose the control

| Value | Use |
|---|---|
| On or off | `s.switch` |
| One of two to about five short choices, all worth seeing | `s.segmented` |
| One of many | `s.picker` |
| A small exact number | `s.stepper` |
| A rough amount that people feel their way to | `s.slider`. It is continuous: round the number you show, or use a stepper for exact steps |
| A date or time | `s.date_picker`, `s.time_picker` |

## Actions

- Put the page's commands in its bar with `p.toolbar_button`, each with a symbol and a short label. The label is what VoiceOver
  and the overflow menu say.
- Keep a page to three or so buttons and move the rest to `p.toolbar_menu`. `bk audit` faults more than five.
- Use `.Primary` for a confirmation such as Done, once per page at most. Add and New are `.Plain`.
- Name the action, not the agreement: "Add Plant", not "OK".
- A command only in a context menu or swipe stays hidden. Offer it somewhere visible too.
- On the Mac, give frequent commands `app.shortcut`, which also puts them in the menu bar.

## Every screen

- **States.** Design loading, empty, no results and error along with the full screen. An empty page says what belongs there and has the
  button to add it (`empty_state`); a search without matches uses `no_results`. An error says how to recover.
- **Text size.** Lists and forms grow and wrap with the user's text size. Canvas text doesn't: scale it by
  `app.inputs.dynamic_type_scale` and let the layout grow with it. Read `app.inputs` into a local before `app.destination { d => ... }`, where `app` can't be
  named.
- **Color.** Prefer the semantic tints (`.Default`, `.Gray`, `.Accent`), which follow light and dark. Check an `app.tint` in both. Never
  tell a state by color alone; add a symbol or a word.
- **Symbols.** Names are plain strings, so nothing stops a wrong one from building. Every symbol must exist on iOS 17.4 and, for
  the Mac, on macOS 15. Check with the `sf-symbols-catalog` skill if it is installed, or in Apple's SF Symbols app.
- **Canvas.** Lay out by `cv.width` and `cv.height`. Give it a real `ax_label`, make each control a `cv.tap_region` or `cv.drag_region` with a label of
  its own, and give fingers 44 by 44 points. Skip movement that isn't needed when `app.inputs.reduce_motion` is on.
- **Language.** Expect longer words and right-to-left. Use the `app.format_*` calls for dates, numbers and money. A canvas is mirrored as a
  whole, so draw it left to right.
- **Width.** When space runs out, give up the inspector and sidebar before the main content. Never test for a device; ask `app.is_compact()`.

## Look at the result

```sh
./bin/bk dev mac              # or dev ios
./bin/bk look mac             # narrow and wide, light and dark
./bin/bk look ios             # iPhone and iPhone Duo: light, dark and the largest text
./bin/bk audit --stress       # cut-off, overlapping, unnamed, tiny or pale parts, also right to left and with long words
```

Open the pictures and judge them; a clean audit is not a good design. Use realistic content, long names included, and look at the empty
and error states too (`--scene NAME`). Check that the main task stands out, and that nothing is cut off or hidden behind the keyboard.
For iPhone, finish with the [Duo checks](references/iphone-duo.md#check-it).
