# iPhone Duo in BloodKit

iPhone Duo is Apple's folding iPhone, announced in September 2026, so it may be newer than what you know. It runs iOS. Closed, people use a
5.4-inch outer display that is wider and shorter than on other iPhones. Open, they use a 7.6-inch inner display. Apple's design
guidance is [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo).

Don't design a second app for it. One `draw` that adapts to its width covers both displays.

## Which layout people get

| | Width | What BloodKit shows |
|---|---|---|
| Closed | Compact | Tabs, and one page at a time |
| Open | Regular | A list and its detail side by side |

- `app.is_compact()` tells which one it is now. It changes while the app runs, so read it in every `draw` and never keep it in state.
- An open Duo can also show two apps side by side, and other sizes. Work from the width you have, not from a list of screens.

## Keep people's place

Opening or closing the device must not lose the item, the scroll position or what was typed.

- Bind `app.nav_path` and `app.active_destination` to `Win`, and use `d.pages(path)` for lists with a detail.
- If you declare `d.detail` and `d.pushed_page` yourself, give both the same item ID. Then the scroll position survives.
- Offer the same content and commands on both displays. The open one may show one more level, not different features.

## Bars on the side

The system moves the navigation bar, toolbar and tab bar to a side edge on the outer display, and on the inner one in
landscape. BloodKit's bars are UIKit's, so they move by themselves.

- Use `toolbar_button`, `toolbar_menu` and destinations. A bar you draw stays where it is and wastes the short screen.
- Give every button a symbol. A button with only text can't go on the side.
- Keep few buttons. The side is short and also holds the status bar and the tabs, so later ones end up in the overflow menu.
- Content is not centered on the screen any more. On a canvas, use `cv.width`, never the screen's width.

## The fold

Partly folded, the inner display has a strip in the middle that content should stay out of.

- Split views, alerts and BloodKit's sheets move out of its way by themselves. Lists and other scrolling content can run across it.
- Prefer `d.adaptive_collection` over a `grid` beside a detail.
- A page-sized canvas gets no information about the fold from the declarative API. Keep its controls and
  key numbers away from the exact middle, or move those controls to the toolbar.
- Move as little as possible when the device folds. Controls that jump are hard to find again.

## Not in the declarative API

Say so when a design needs one of these, instead of inventing a call:

| Apple's feature | In BloodKit |
|---|---|
| Arrangement views | None. Use a list with a detail, or lay out one canvas by its size |
| Reserved regions (fold and cameras) | Only low-level: `host_reserved_regions`, and `ios_region_fit` to move a box off the fold |
| Hinge angle and status | None |
| Which buttons overflow first, buttons that stay horizontal, own items in the system's overflow menu | None. Use fewer buttons and a `toolbar_menu` |
| A second window of the app, or content on the outer display while open | None. BloodKit apps have one scene on iOS |

The low-level calls belong to apps that run their own frame loop: see `docs/LOW_LEVEL_API.md`.

## Check it

Use an iPhone Duo simulator, which needs Xcode 27.1 and the iOS 27.1 runtime or later. `./bin/bk doctor` lists the simulators.

`./bin/bk look ios` takes the Duo as it is folded at that moment. Run it once closed and once open, with `--out` for a second file:

```sh
./bin/bk look ios --out build/look/duo-closed.png
# open the device in the simulator
./bin/bk look ios --out build/look/duo-open.png
```

Then by hand:

- [ ] Open an item, scroll, and type something. Close and open the device: all three are still there.
- [ ] Every command can be reached closed, open and in both orientations.
- [ ] Partly folded, nothing important lies across the middle, and a sheet is whole on one side.
- [ ] The app works beside another app, on either side.
- [ ] At the largest text size, closed and in landscape, the main task still works.

Say which of these you didn't run.
