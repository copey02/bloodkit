# Changelog

What changed in BloodKit, newest first. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Pull request numbers up to v0.3.0 refer to the development repository used before BloodKit was published.

<!--
For a release: rename [Unreleased] to the version, put a new empty [Unreleased] above it, and leave out empty groups.
List only what is merged on main. Take the entry from the pull request's title.

## [X.Y.Z] - YYYY-MM-DD
### Added
### Changed
### Fixed
### Performance
### Removed
- YYYY-MM-DD: What changed for people who use BloodKit (#123)
-->

## [Unreleased]

### Added

- 2026-12-29: Record how the Mac app moves with `bk act --record OUT.png` and `bk look mac --record`: one picture with every
  frame that changed and its time, JSON about it, and a movie with `--mp4`. It needs no Screen Recording permission from
  macOS 14.4 on (#84).
- 2026-12-29: Click and drag in the running Mac app with `bk act click` and `bk act drag`. They send real mouse events through
  the window's hit test, so they fail and say why when something lies over the control (#84).
- 2026-12-29: Name a control in `bk act` by a label that only one control has, and see the Mac's sidebar and toolbar in
  `bk a11y`, with frames and state (#84).
- 2026-12-29: Keep what was typed when `bk dev` starts the app again after a save, also in sheets and fields that come later.
  Password and secret fields are never written, and `--reset-state` starts without any of it (#84).
- 2026-12-29: Add the `scene-fixtures` recipe, which answers an app's requests from files in `bk look --scene` (#84).
- 2026-12-29: Audit an app with another BloodKit with `bk audit --bloodkit DIR`, as `bk build` does (#84).
- 2026-12-29: Show a conversation, a log or an agent's work with `p.chat` and `d.chat`. It follows its end while text streams in
  until someone scrolls up, and holds messages in Markdown, steps that open, pictures, notes and lines with words such as a
  date (`c.divider`). Over it stand a composer that grows and completes names, questions, waiting messages and find (#85).
- 2026-12-29: Lay out cards of text with `p.cards` and `d.cards`: a symbol, a note, a title, as much text as fits and a line at
  the bottom (`g.symbol`, `g.note`, `g.text`, `g.foot`), with the selection, keys and menus of `p.grid` (#85).
- 2026-12-29: Draw a whole page or cover yourself with `p.canvas`, `d.canvas` and `c.canvas`, while the bars, sidebar and
  sheets around it stay native. Any canvas can now show pictures (`cv.image`, `cv.image_fit`) and SF Symbols (`cv.symbol`)
  and have buttons (`cv.tap_region`) and parts to drag (`cv.drag_region`), which VoiceOver and the keyboard reach too.
  `h.drag` drags in tests (#85).
- 2026-12-29: Add the `custom-canvas-view` recipe, a player that draws its own page, and say in the guides that the built-in
  views are optional (#85).
- 2026-12-29: Leave the Mac's inspector open or closed as the person left it, on every destination, with `d.keep_detail` (#85).
- 2026-12-29: Open a page about one thing, such as an album, with `p.header` and `d.header`: a picture, a title, two lines and
  native buttons on the page itself, beside each other where there is room and centred on a phone. The bar takes the title
  over once it has scrolled away.
- 2026-12-29: Leave out the box around a form section with `f.plain`, `f.plain_ex` or `s.style(.Plain)`, or keep it with
  `s.style(.Grouped)`. An untitled section that holds only buttons or pictures has none by itself.
- 2026-12-29: Align numbers in a Mac table at the column's right edge with `c.column_right`, in digits of one width.
- 2026-12-30: Find pages with nothing on them with `bk audit`, not even an empty state. It also measures text on glass now, and
  the Mac's inspector.
- 2026-12-29: Take a picture of an open sheet or popover alone with `bk look mac --surface sheet` or `popover`.
- 2026-12-29: Add the `bloodkit-design` skill, which helps coding agents choose structure and controls for a screen and adapt it to
  iPhone Duo (#87).
- 2026-12-30: Give the Mac's Settings window panes with `app.settings_panes`: an icon and a name for each in its toolbar, and a window
  that takes the size of the open one.
- 2026-12-30: Name the file a Mac window shows and mark what isn't saved with `app.document`, set the line below the title with
  `app.window_subtitle`, let windows be tabs with `app.window_tabs`, and let people arrange the toolbar with
  `app.toolbar_customizable`.
- 2026-12-30: Swap a menu item for another while Option is held with `m.alternate_item`, and make a sheet's button red with
  `sh.confirm_destructive`.
- 2026-12-30: Show a tree, such as files in folders, with `p.outline` and `d.outline`. Each row that has children gets an arrow, and
  Left and Right work as in Finder.
- 2026-12-30: Fold away what few people need with `f.disclosure`, or some rows of a section with `s.disclosure`.
- 2026-12-30: Choose how a page's forms look with `p.form_style`, and what the inspector says with nothing selected with
  `d.detail_placeholder`.
- 2026-12-30: Put filters above a list with `p.scope_bar`, say what is wrong with the whole page with `p.banner`, show where it is
  with `p.path_bar`, and how much there is with `p.status_bar`. They stay in place while the page scrolls, on the Mac and iOS.
- 2026-12-30: Add tags (`s.chips`), progress bars and rings (`s.progress`, `s.progress_ring`) and banners (`s.banner`) to forms.
- 2026-12-30: Give a grid's tiles pictures from the web with `g.remote_image`, and a ThumbHash preview that they fade in over.
- 2026-12-30: Stack up to three notices, replace one by its `key`, keep one until it is dealt with, or show a spinner in it with
  `fx.notice_with` and `fx.dismiss_notice`. `fx.haptic_prepare` wakes the Taptic Engine ahead of time.
- 2026-12-30: Turn your own motion round at any moment with `LiveSpring`, which keeps its place and speed, and find where a flick
  lands with `project`.
- 2026-12-30: Look at any component in under two seconds with `bk preview <scene>`, from a gallery of 14 scenes, on the Mac or as on
  iPhone. `--baseline` finds what changed.
- 2026-12-30: Compare the iPhone's pictures with an earlier run with `bk look ios --baseline`, or take them without a simulator with
  `--catalyst`.
- 2026-12-30: Add the `chat`, `cards` and `small-app` recipes.
- 2026-12-30: Set the texts of the Mac's About panel with `mac.copyright` and `mac.credits` in `bk.json`.
- 2026-12-30: Lay frosted glass over text with `ctx_add_frosted_glass`: a plain blur in points under a tint, with stronger colours
  if you like, and none of Liquid Glass's lens, rim and inner shadow. It suits a wide bar or panel you draw yourself.

### Changed

- 2026-12-29: Let any `app.tint` read. Text, icons and lines in the tint get lighter or darker in their own hue until they reach
  4.5:1 on the page and its cards (7:1 with Increase Contrast), and filled buttons get a fill and an ink that go together, also in
  rows, empty pages and sheets. White stays white on blue or coral; yellow and mint get dark ink.
- 2026-12-29: Give Mac lists, tables and forms Mac sizes: rows of 30 and 44 points, bare symbols, headings of 20 points, forms
  up to 744 points wide, and no stripes below the last row.
- 2026-12-29: Open the Mac's sidebar 240 points wide (225 to 350) and the inspector 290 (240 to 400). A double-click on a divider
  gives a pane that width again. Sidebar counts sit in capsules, and folders open row by row.
- 2026-12-29: Show the glass of iOS 26 under a sheet that stands below its full height. It turns into the grouped page on the
  way up, and with Reduce Transparency there is no glass.
- 2026-12-29: Make the Mac's search field narrower, down to 170 points, before the page's buttons go into the overflow menu.
- 2026-12-29: Name the fields of an iOS form above what is typed in them, as the text would otherwise hide what a field is for.
  A tap on the name goes to its field.
- 2026-12-29: Give all example apps and core recipes real content, and make new apps from the starter recipe's own manifest.
- 2026-12-30: Land a dragged sidebar row or card on the Mac in one motion. It goes from the hand to its place with the speed it had,
  the rows beside it make room, and on a closed folder it shrinks into the folder's symbol. Reduce Motion only fades it.
- 2026-12-30: Make forms in the Mac's inspector compact: rows of 24 points from edge to edge, one column for labels and small
  controls. `form_style(.Grouped)` brings the boxes back. An inspector with nothing in it says "No Selection".
- 2026-12-30: Set the Mac's Settings in two columns, as Apple's own apps do.
- 2026-12-30: Leave the app's name out of the Mac's toolbar, keep tabs in the middle and search at the end, and move plain buttons to
  the overflow menu first.
- 2026-12-30: Send `.Cancelled` in place of `.Ended` when the system takes a canvas drag away, and give drags `raw_x` and `raw_y`,
  which go on outside the region. A `match` on `drag.phase` needs the new case.
- 2026-12-30: Shrink controls a little under a press, let go of them when the finger moves away and take hold again when it comes
  back. Haptics come with the frame they belong to.
- 2026-12-30: Zoom a page out of its row beside a sidebar too, on iPad and an open iPhone Duo.
- 2026-12-30: Let a chat glide to its end, and its find bar and jump button come and go in one motion that can turn round.
- 2026-12-30: Blur what scrolls under a bar softly at every edge, also at the side of an iPhone Duo.

### Performance

- 2026-12-29: Run `bk check --headless` 35 to 60 seconds faster, notice a save within 80 ms in `bk dev`, answer `bk api`, `recipe`,
  `plan`, `inspect`, `a11y` and `act` from the daemon when it runs, and keep the last audit while nothing has changed.

### Fixed

- 2027-01-02: Show the whole large title when the text size grows while the app runs, also on a page with nothing to scroll
  such as a canvas or an empty chat. Its top was cut off at the largest sizes.
- 2027-01-02: Draw an iOS page for the new text size at once. An app that stood still kept the layout of the old size until
  something else moved.
- 2027-01-01: Remove cloudy stripes and doubled edges from Liquid Glass on Mac, iOS and the web previews.
- 2026-12-29: Keep an app alive when its Mac window gets narrow with a sidebar and an inspector open. The two kept moving each
  other until AppKit ended the app.
- 2026-12-29: Show one title in a Mac sheet, and let a popover follow the view it points at.
- 2026-12-29: Turn glass solid when Reduce Transparency or Increase Contrast goes on while it is on the screen.
- 2026-12-29: Fit a sheet beside the fold of a half-open iPhone Duo, and keep a press on the Now Playing scrubber from seeking.
- 2026-12-30: Set tabular, italic and monospaced type together in canvases and rich text. Only one of them used to win.
- 2026-12-30: Put text of different sizes on one baseline, and set Markdown titles tighter than running text.
- 2026-12-30: Show `s.error` in red on the Mac, as on iOS.
- 2026-12-30: Fill a page's canvas to the edges of the screen when its background is plain.
- 2026-12-30: Keep a small picture sharp while its large one loads, in place of stretching it.
- 2026-12-30: Audit a recipe with `bk audit --app recipes/<id>`. It used to stop at the build.
- 2026-12-29: Go on recording with `bk look mac --record` when macOS suspends the window's stream or the screen is locked.
- 2026-12-29: Build Mac apps that take BloodKit from Git again, with Blood 0.0.25 and 0.0.26. Secret text areas linked Carbon
  with inline assembly, which Blood turns off for packages from Git. They now look it up when they first need it (#84).
- 2026-12-29: Build and audit apps with a dash in their package name (#84).
- 2026-12-29: Finish on the last press when the Mac's inspector is opened and closed quickly. AppKit's end of the slide before
  could undo it, or leave the inspector at another width than its own (#85).
- 2026-12-29: Copy selected drawn text with Cmd+C and Edit > Copy also while a text area, a field or the sidebar has the
  keyboard. A selection in the text area itself still comes first (#85).
- 2026-12-29: Keep what tests copy off the system's clipboard. A process without a window, such as `blood test` and `bk audit`,
  has a clipboard of its own, and `BK_TEST_CLIPBOARD=1` gives one to an app with windows (#85).

### Removed

- 2026-12-30: Remove the craft audit: `bk audit --craft`, its rules and the `ui_audit_craft_*` functions. It judged taste by numbers,
  which said little about how good an app looks. `bk lint` still warns about filled buttons among fields. Look at the
  pictures of `bk look` instead.

## [0.7.0] - 2026-12-29

### Upgrading from 0.6.0

- **Canvas text tint `.Default`:** draws in the system label color (was blue); pass `.Blue` or `.Accent` to keep a blue tint.
- **Dirty sheets with `.AskDiscard`:** pressing Cancel or the close button now asks before discarding, matching swipe and Escape.
- **`bk lint` and `bk verify`:** fail on warnings by default (pass `--allow-warnings` to allow them); advice lines still pass.
- **Mac accent color:** System Settings accent color now takes precedence over an app's `app.tint` on macOS.
- **Mac player bar:** `a.forward_button` replaces `a.secondary_button` on macOS.
- **Mac development signing:** `bk build mac` signs with an installed Developer ID or Apple Development certificate when available so macOS keeps granted permissions across rebuilds (set `BK_SIGN_ADHOC=1` for ad-hoc signing).
- **Blood & SDKs:** Blood stays at `0.0.25`; minimum targets stay macOS `14.0+` and iOS/iPadOS `17.4+` (building iOS code requires the iOS `27.1` SDK or newer; Mac-only apps can set `"platforms": ["macos"]` in `bk.json`).
- **Upgrading an existing app:** run `./bin/bk upgrade --from /path/to/bloodkit` from `v0.7.0` (three-way merges vendored files, pauses with conflict markers for `--continue`/`--abort`, and rolls back on check failure), or copy `vendor/bloodkit/`, `bin/bk`, `scripts/`, `AGENTS.md`, and `docs/` from a fresh `./bin/bk new` app.

### Added

- 2026-12-29: Say which platforms an app is for with `"platforms"` in `bk.json`: `["macos"]`, `["ios"]` or both. `bk check`,
  `bk verify` and `bk upgrade` skip the native code of the other one, so a Mac-only app needs no iOS SDK.
- 2026-12-29: Resolve the conflicts of `bk upgrade` in place. It stops with conflict markers in the files: edit them and run
  `--continue`, or go back with `--abort`. Resolved files are not pinned, so later upgrades still merge them.
  `--take-upstream` takes BloodKit's version where the two conflict.
- 2026-12-29: Give a page tabs with `p.tabs` and `p.tabs_changed`. Over the Mac's inspector they and the page's toolbar buttons
  follow the pane's edge while it opens, closes or turns round halfway; on iPhone and iPad they are a segmented control in the
  navigation bar. Open and close the detail from a button or shortcut with `d.toggle_detail`, or only open it with
  `d.show_detail` (#80).
- 2026-12-29: Complete names and commands while typing: `with_lists` and `s.on_list_key` send the arrows, Return, Tab and Escape
  to an open list, `s.on_typed` tells where the caret is, `fx.text_replace` puts text in with Undo, and `with_marks` colors
  words (#80).
- 2026-12-29: Add text areas without a background (`with_bare`) or with a hidden secret and an eye button (`with_secret`,
  `with_revealed`), and pass Escape on to the page with `with_escapes` and `s.text_field_escapes` (#80).
- 2026-12-29: Open the app at a URL from a notification with `fx.notify_open`, `fx.notify_schedule_open`,
  `fx.notify_with_actions` and `fx.notify_schedule_with_actions`, with buttons and replies (`NotifyAction`, `notify_reply`),
  and open the system's page for them with `fx.open_notification_settings` (#80).
- 2026-12-29: Show pictures from `on` with `fx.show_pictures`, and turn them with a swipe on iPhone and iPad (#80).
- 2026-12-29: Give a worker lanes of its own with `fx.work_on` and `w.lane`, so a long request holds up nothing else (#80).
- 2026-12-29: Select text across Markdown, code and diffs with the mouse or a long press, and copy it with Cmd+C, the Edit and
  context menus or the Mac's Services menu. A click on a web, mail or phone link opens it. No code is needed (#82).
- 2026-12-29: Send the links of Markdown to `on` with `markdown_links`, draw an answer while it streams in with
  `markdown_ex` and `with_streaming`, add Copy buttons and a language label with `code_ex`, and fold a diff under a header
  with its file and counts with `diff_ex`. All are on `s` and `p` (#82).
- 2026-12-29: Search the rich text of a page, sheet or cover with `RichFind` and `rich_find`, which mark every match, scroll to
  the active one and step with `next` and `prev` (#82).
- 2026-12-29: Pin sidebar destinations as cards or in a section of their own with `app.sidebar_pinned(.Cards | .Section)` and
  `d.pinned`, and let people drag them with `app.on_sidebar_move`: to reorder, to pin and unpin with dashed drop zones and a
  row that turns into a card and back, or into another item with `app.sidebar_nesting`. Add folders that open and close with
  `d.folder` and `d.parent`, symbol colors with `d.icon_tint`, and a button at the bottom with `app.sidebar_footer`. It works
  on the Mac, the iPad and a wide open iPhone Duo; narrower windows keep their tabs, and other apps keep their sidebar.
- 2026-12-29: Point at controls in tests with `h.hover`, `h.right_click`, `h.click` and `h.hovered_id`, which return what the
  mouse really hits. `bk audit` reports `unreachable-menu` when a right click can't reach a context menu.
- 2026-12-29: Let static text take hover and right clicks with `HitRegion.wants_hover`, keep a composer over a list in place with
  `TextAreaOptions.with_docked` (`NTF_DOCKED` for low-level fields), and tell a preference that was never set from one that
  is still loading with `app.defaults_missing`.
- 2026-12-29: Fill the Mac's player bar like the one in Music: `a.back_button` and `a.forward_button` around the primary button,
  `a.times` beside the progress, `a.mark` for skipped stretches and chapter gaps, and `a.button` and `a.menu` at its end.
- 2026-12-29: Show Markdown, highlighted source code and unified diffs with `s.markdown`, `s.code` and `s.diff`, also on `p`.
  They wrap to the row and follow the text size and appearance, and VoiceOver reads them.
- 2026-12-29: Add `s.text_field_changed`, `s.text_area_changed` and `s.text_area_ex_changed`, which send each edit to `on`
  instead of binding a variable, `d.stack`, `cv.mono_text` for SF Mono in a canvas, and `fx.copy_text` for the clipboard.
- 2026-12-29: Choose the accent color and background audio of a new app with `bk new --accent` and `--background-audio`, and
  silence advice from `bk lint` for one line with `// bk-lint: allow <rule>`.
- 2026-12-29: Open, use and undo a database in any new app without extra setup. `Db.tx` and `Db.tx_at` put their edits on the
  app's own Undo, shared by all windows, `fx.db_watch` tells the app to read its rows again and `fx.undo_notice` offers Undo
  for the last edit. Read the history with `rev`, `can_undo`, `can_redo`, `undo_label`, `redo_label` and `undo_history`.
- 2026-12-29: Bring back the page, path, search, sort, selection, scroll position and unsent form text when macOS restores an
  app's windows or iOS launches the app again. Secure fields are never stored.
- 2026-12-29: Add `bk warmup` to prepare the hosts, the daemon and a simulator, `bk upgrade` to update a generated app and
  undo the update if its checks fail, `bk ship` for signed releases, `bk scorecard` to grade an app, and `bk doctor --fix`.
- 2026-12-29: Add typed lists with `Page.list`, `Id`, `Selection` and `Draft`, and cards with `p.stack` and `s.stack` that
  reflow at accessibility text sizes.
- 2026-12-29: Check an app with right-to-left layout, doubled text, high contrast, no color differences and the largest text
  size with `bk audit --stress`, and pick readable accents with the `ui_accent` helpers.
- 2026-12-29: Show doc comments and type fields with `bk api show`, and add recipes for SQLite with Undo, form validation and
  Markdown with a diff.
- 2026-12-29: Find commands and pages with Cmd+K on Mac, preview files with Space and drop files on sidebar items.
  Resize, reorder or hide table columns across launches and drag to select rows.
- 2026-12-29: Set up to four iOS sheet heights, including a fraction of the screen or a fit to content. Bind the selected
  height with `sh.detent_selected` and respond to changes with `sh.on_detent`.
- 2026-12-29: Drag text or files out of rows with `r.drag_out` and `r.drag_out_file`, skip shortcuts while editing with
  `app.shortcut_when_not_typing` and mark errors for VoiceOver with `s.error`.
- 2026-12-29: Expose five tools through `bk mcp`, validate UI plans with `bk plan check`, and check App Store
  requirements with `bk audit --store`. Add opt-in local tracing with `bk trace-dx`.
- 2026-12-29: Inspect and drive individual dev windows, review the last 32 frame events, and test window lifecycles,
  network faults and accessibility settings with `UiScene`, `UiChaosSession` and replayable VM tests.
- 2026-12-29: Add `Derived<K, V>`, which keeps a computed value until its key changes, and `Db.table_rev`, a key for it that
  runs no SQL. `Db.poll` notices commits by another connection. `examples/notes` and `examples/log` no longer sort or filter
  on every draw.
- 2026-12-29: Add a highlighter for 13 languages that lexes again only what an edit changed (`HlLexer`, `HlDoc`), find with
  folded matches (`HlFind`), and text selection by letter, word or line (`UiSel`).
- 2026-12-29: Add `s.field_error` with `required`, `min_length`, `email` and `submit_or_show` for form errors under their
  field, `s.date_picker_calendar`, `sh.discard` and `sh.on_dismiss_prevented`.
- 2026-12-29: Add `fx.undo_action`, an undo step with a notice that has an Undo button, `fx.undo_last`, `fx.announce` for
  VoiceOver and `fx.set_badge`.
- 2026-12-29: Add `r.remote_image` with a ThumbHash preview (`thumbhash_decode`), and pages that grow out of a row or tile
  on iPhone with `r.zoom_source`, `g.zoom_source` and `p.zoom_from`.
- 2026-12-29: Add `p.no_results`, `d.no_results`, `d.sidebar_section`, and `ui_audit_craft_app` with 11 craft rules for
  toolbars, sidebars, inspectors, forms and empty pages.
- 2026-12-29: Bring Mac windows back at the next launch, take part in Services, and show notifications while the app is in
  front.
- 2026-12-29: Show iOS bar buttons and the now-playing controls in the Large Content Viewer, open tabs under a dragged item,
  and put search in the toolbar on iOS 26.
- 2026-12-28: Add `bk recipe list|show` with 17 compiler-verified recipe packages and the compact starter, `bk verify --json`
  with tiered changed-path planning, locks and an ok-only cache, app-scoped `bk test` (`--all`/`--vendor` and `--vm`), and
  `bk check --sweep --json` to reveal compiler errors hidden by Blood's one-error-per-definition cap.
- 2026-12-28: Add pure-VM `ui_audit` with a pure SF Pro and SF Mono metrics host and a native CoreText drift test, the
  native `bkclient.c`/`bkd.py` version-metadata daemon, and the 62-test `examples/notes` example.
- 2026-12-28: Add `UiTestHarness`, `UiSim` and `UiMockEnv` with deterministic effect simulation and `std.Tape` fuzz/shrink helpers,
  so app `draw` and `on` flows run and shrink on the VM without a native host.
- 2026-12-28: Add `bk audit` for headless layout and accessibility reports, `bk look mac` for light/dark narrow/wide Mac contact
  sheets, and exact pixel diffs through `scripts/contact-sheet.m --diff`.
- 2026-12-28: Add `bk a11y`, `bk inspect` and `bk act` to see and drive the running `bk dev` app by control id or ref
  through the shared `BK_DEV_DIR` control plane, without taking focus.
- 2026-12-28: Add `bk api` for the declarative member index and signatures, `bk lint` with Blood and BloodKit diagnostics
  including CoreGlyphs SF Symbol checks, and unified `--json` reports on `bk check`, `bk test`, `bk lint` and `bk doctor`.
  Trim `AGENTS.md` and add `docs/llms.txt`.
- 2026-12-28: Add a local-first SQLite layer (`Db`, transactions with session changesets and `UiUndoStore`), a pure
  source-addressable Markdown, diff and rich text layout kernel, `Effects.child`/`Effects.embed`, and `PlanSnapshot`
  with semantic diffing.
- 2026-12-28: Add Pi Desk PR1 UI pieces: `Destination.detail_min_width`, context menus and actions, `Menu.submenu_option`,
  `CanvasScope.menu_button`, `TextAreaOptions`, picture viewer navigation with VoiceOver, and the `bk.working` pulse grid.
- 2026-12-28: Add spring and motion primitives (`Spring1D`, `MotionResolve`, `ScrollAxisState`) and session-relative
  `f64` clocks, with native Mac and UIKit parity for scroll, sheets, navigation, menus, accessibility and frame pacing.

### Changed

- 2026-12-29: Show the names of pinned sidebar cards on up to two lines, and animate the `bk.working` grid on cards and rows on
  the Mac and the iPad.
- 2026-12-29: Sign development Mac builds with an installed Developer ID or Apple Development certificate, so macOS keeps the
  permissions a person gave. Set `BK_SIGN_ADHOC=1` for an ad hoc signature (#80).
- 2026-12-29: Draw the Mac's player bar as a taller capsule over the page and the inspector, with the title and subtitle on one
  line, the progress under them and the main buttons on the left. The end of the inspector scrolls clear of it.
- 2026-12-29: Draw canvas text with the tint `.Default` in the label color and `.Gray` in the secondary label color. `.Default`
  was blue before: pass `.Blue` or `.Accent` to keep a color.
- 2026-12-29: Ask before discarding when Cancel or the close button is pressed on a sheet with `sh.dirty(true, .AskDiscard)`,
  as a swipe or Escape does, and chain the `with_*` calls of `TextAreaOptions`.
- 2026-12-29: `bk audit` draws database apps with the native engine, and `bk look ios` waits up to 10 seconds for a busy
  simulator and stops when `simctl` hangs. Set `BK_LOOK_LOCK_WAIT` and `BK_SIMCTL_TIMEOUT` to change that.
- 2026-12-29: `bk lint` and `bk verify` fail on warnings unless given `--allow-warnings`. Advice about the cost of `draw` and
  about directional symbols never fails them.
- 2026-12-29: Lay out canvases and stacks left to right and let BloodKit mirror them once. The audit reports a canvas that
  mirrors itself as well.
- 2026-12-29: Return precise edits in `bk_diag` v2, flag costly work in `draw`, include vendored sources in
  verification cache keys, and reject App Store icons with an alpha channel before compilation.
- 2026-12-29: Use international text metrics in the pure UI host v2 to keep grapheme clusters intact and respect
  Japanese line-breaking rules.
- 2026-12-29: Let the accent color picked in System Settings win over an app's tint on the Mac, and size Mac sidebars from
  225 to 350 pt instead of 185 to 320.
- 2026-12-29: Keep an iOS row drag inside the app that started it, and give nothing about the row to other apps.
- 2026-12-28: Generate new apps from `recipes/starter` and ship the verified recipes in generated apps; add focusless Mac
  launch flags (`bk run mac --background`, `bk dev mac --background|--foreground`, `bk dev --once`), document hidden
  launch flags and app-local Mac frameworks in `docs/LOW_LEVEL_API.md`, and run `audit.sh` through the VM path with a
  native fallback.
- 2026-12-28: Restore native single-surface iOS push/pop and swipe-back, fix 0 Hz resting-finger wakeups and the `measure.py`
  Mach timebase conversion, resolve Mac context menus synchronously, and check selection and `r.icon` contrast against their fills.

- 2026-12-28: Cache the pinned Blood toolchain and compiler build cache in CI, reuse the native iOS host object cache across
  release builds, skip icon hashing when no icon is configured, and run only the quick archive test on pushes to main.
- 2026-12-28: Cut steady-state overhead in the now-playing player, scrolling, and row/text measurement by memoizing fonts
  and note fits, skipping redundant layout and layer reordering, and reusing measurements within a frame.
- 2026-12-28: Remove unused FFI and text helpers, six orphaned iOS test scripts, and duplicated docs; point `AGENTS.md` at
  the `rows100k` example and mark iOS archive export/upload experimental.
- 2026-12-28: Share UTF-8 string conversion, timer keys, flipped views and iOS dictionary reconciliation across the native
  hosts, and move shared Blood runtime helpers into `ui_runtime_shared` with a `UiRowPlan` default constructor and one
  visible-row builder loop.
- 2026-12-28: Fold the PR-numbered media and control regressions into one Mac suite, share Mac harness setup and compile
  helpers, reuse tiled workspace setup between the Mac and UIKit jump tests, and make `bk check --mac` run every
  `scripts/test-mac-*.sh` suite.

### Performance

- 2026-12-29: Parse and lay out Markdown, code and diffs again only when their text, width or look changes (#82).
- 2026-12-29: Run common commands inside `bkd`, reuse compiled asset catalogs, and preserve rendered tiles when
  a dispatch leaves the visible plan unchanged.
- 2026-12-29: Let a Mac app at rest sleep until something happens, instead of waking twice a second (47 times in low-level
  apps). Windows that nobody sees submit no GPU work and stay purgeable, and a large picture is never decoded whole for a
  small one.
- 2026-12-29: Free iOS picture memory in the background and under memory pressure, bring the pictures on screen back on
  resume, and lower the frame rate and image work when the device is hot or in Low Power Mode.
- 2026-12-28: Cache compiled BloodKit host objects in a shared content-addressed cache so warm Mac edits and fresh
  generated-app iOS builds invoke no host clang, use per-UDID look locks and parallel simulator lanes, and add
  `scripts/test-r2-p1-speed.sh` to gate the speed targets.

### Fixed

- 2026-12-29: Keep a small picture in the middle of the Mac's picture viewer at any zoom, and give the viewer a round Close
  button that shows in light and dark windows.
- 2026-12-29: Click or drag a Mac sidebar card anywhere, also on its symbol, name or count, and take a click on a row's symbol
  when it also brings the window to the front.
- 2026-12-29: Keep the width of a Mac inspector that is closed again before it has finished opening (#80).
- 2026-12-29: Open context menus and show hover on Mac text that has a menu. Left clicks still go to the row under it.
- 2026-12-29: Send `Cmd+F`, `Cmd+G` and `Shift+Cmd+G` to an app that claims them, instead of losing them to a greyed Find item.
- 2026-12-29: Keep a Mac list still when a field below or over it takes focus, and stop at the last row when scrolling to one.
- 2026-12-29: Answer `fx.defaults_get` on the next draw when the preference is missing, and deliver a stored empty string.
- 2026-12-29: Draw a fresh frame for every `bk look mac` picture, also when other windows cover the app, and fail instead of
  saving an old one.
- 2026-12-29: Name the definition in `bk lint` findings that have no line number, instead of failing on them, and have
  `bk check` say when it needs the iOS 27.1 SDK or newer instead of listing compiler errors.
- 2026-12-29: Fix `bk build mac`, `bk run mac` and `bk look mac` failing with "malformed clang depfile" in apps that take
  BloodKit from Git.
- 2026-12-29: Show the label of a stack's button instead of its internal key, and deliver its presses.
- 2026-12-29: Build, audit and grade apps that use `Db` or read environment variables in `init_win` on the Mac.
- 2026-12-29: Show the toolbar buttons and menus of an inspector page in the Mac toolbar.
- 2026-12-29: Take touches on `r.inline_button` in at least 44 by 44 points, in short and in scrolling iOS lists, and keep
  very narrow iOS rows clear of the reorder handle.
- 2026-12-29: Give iOS segmented controls a role and name that VoiceOver and `bk audit` accept, and let `bk act tap` choose the
  next option of a picker or segmented control.
- 2026-12-29: Audit long lists without running out of VM steps, and match the screen for wrapped rows, button rows and the
  colors, fonts and positions of canvas text. `UiTestHarness` finds the tiles of an `adaptive_collection` and the buttons
  of a `button_row`.
- 2026-12-29: Stop `bk lint` from flagging badge texts, work cached by `Derived` and the same control ID in both arms of an `if`.
- 2026-12-29: Make `bk verify` and `bk audit` pass only when their checks ran, and work in an app without a git repository.
- 2026-12-29: Mirror `p.stack` and `s.stack` once instead of twice in right-to-left layouts, and have the audit draw
  right-to-left pages as the screen does.
- 2026-12-29: Deliver files dropped on an iOS app instead of discarding them, and refuse calls on a closed `Db`.
- 2026-12-29: Fill the selection to the end of long unwrapped lines and of lines that end in CRLF.
- 2026-12-29: Remove the gap above full-screen Mac pages and update the display scale once when moving between screens.
- 2026-12-29: Preserve navigation and text focus when folding or unfolding iPhone Duo. Keep text, taps and VoiceOver
  aligned in right-to-left layouts.
- 2026-12-29: Fix Undo on the Mac after an app overwrites a field, in fields inside scroll views, and from the first key in
  a new window. The color panel no longer changes the target it had before.
- 2026-12-29: Fix recipes with an Undo button that did nothing, a Delete that took the first row instead of the selected
  one, changes written over a store that could not be read, and a setting lost at relaunch.
- 2026-12-29: Deliver iOS notification taps, Home Screen quick actions, Handoff and Spotlight links through
  `app.on_open_url`, and move a named iOS store left in Documents to Application Support when it is next used.
- 2026-12-28: Pass a Mac form segmented control's label instead of its control ID to VoiceOver, and stack a row's badge and
  value below long text when a narrow split-pane row has no room beside it.
- 2026-12-28: Keep an iOS app running while iOS activates or gives up the audio session. `audio_play` from `on` and
  `fx.audio_session` no longer wait for it on the main thread, which iOS logged as "AVAudioSession Hang Risk".
  `audio_session_set` still waits for its answer, so call it on a worker. Closes #59
- 2026-12-28: Go back to the Metal layer after a scroll on a virtual Mac display, as remote desktop apps make. macOS never says
  there when a frame was shown, so the window kept a slower way of presenting. Closes #62
- 2026-12-28: Fix the local heavy-test lock race on Linux, where uutils `mkdir` could report success to two waiters at once
  and a cleanup could be seen half-deleted. Claim the lock and cleanup mutex with atomic shell redirections and move a
  stale lock aside before removing it.

## [0.6.0] - 2026-12-28

### Upgrading from 0.5.0

**Breaking:** `MediaCommand` adds `SkipForward(f32)`, `SkipBackward(f32)` and `SessionLost`. A `match` on it that lists every
case must handle these three or end in a wildcard arm, `_ => ()`.

Plain `app.emit` messages can now arrive more than once per frame, on additional input or load passes. Keep the condition
true until `on` clears it. Use `app.emit_once(key, msg)` for at most one delivery per key per frame.

Blood stays at 0.0.25 and the minimum iOS version stays at 17.4.

Run `./bin/bk new` from v0.6.0 to generate a fresh app, and copy its `vendor/bloodkit/`, `bin/bk` and `scripts/`
into yours. Keep your own `bk.json`, `workspace.blood` and app package folder (including `<pkg>/src/`), plus any legacy run
scripts (`scripts/run-mac.sh` and `scripts/run-ios.sh`). To refresh the guides, also copy `AGENTS.md` and the `docs/` folder
(`docs/API.md` and `docs/LOW_LEVEL_API.md`) from the generated app, and `skills/bloodkit/SKILL.md` from the BloodKit
repository if you use it.

### Added

- 2026-12-27: Add `c.now_playing { n => ... }`, a full-screen player for the cover a player bar opens. On iPhone and iPad the
  bar grows into it in one Metal pass, with a background in the artwork's colors, and follows a finger up and down. On the
  Mac it is a form. `n.track(id)` tells apart tracks with the same title, and long `n.notice` texts wrap. `examples/player`
  uses it (#41)
- 2026-12-27: Add `app.on_background` and `app.on_foreground`, which deliver each change to every window in order. On iOS the
  background message arrives before the app can be suspended. Part of #34 (#57)
- 2026-12-27: Add `app.is_online()`, `app.is_on_cellular()` and `app.on_open_url` for the network state and incoming URLs.
  Part of #34 (#57)
- 2026-12-27: Add controls that send a message for each edit: `switch_changed`, `picker_changed`, `picker_value_changed`,
  `segmented_changed`, `stepper_changed`, `slider_changed` and `search_changed`. `slider_edit` also says when the slider is
  let go (#57)
- 2026-12-27: Add `fx.exclude_from_backup(path)` to keep a stored file or folder out of backups (#57)
- 2026-12-27: Add `AudioSessionMode` with `fx.audio_session` and `audio_session_set` for iOS apps with their own audio
  engine, `NowPlayingInfo` with `fx.now_playing_info` for artwork and playback rate, and `fx.media_commands_skip` for skip
  buttons on the lock screen. Closes #35 (#57)
- 2026-12-27: Add `d.pages(path)`, which declares every level of a `NavPath` at once, and `adaptive_collection`, which shows
  tiles where two or more fit side by side and list rows elsewhere (#57)
- 2026-12-27: Add `app.emit_once(key, msg)`, which delivers a message from any pass of `draw`, at most once a frame for each
  key (#57)
- 2026-12-27: Add `fx.notice`, a short native message with an action button. It stays clear of tab and player bars. On iOS it
  also moves into an open sheet and stays above the software keyboard, and its button follows Dynamic Type and goes below
  the message when a row has no room for both. Closes #45 (#57, #60)
- 2026-12-27: Add `app.on_file_drop` on the Mac, which delivers the paths of files and folders dropped on a window in
  pasteboard order. Closes #44 (#57)
- 2026-12-27: Add `bk look ios`, which puts an app in light, dark and the largest text side by side in one labeled PNG, on an
  iPhone and an iPhone Duo if there is one. It reads `bk.json`, takes `--bloodkit DIR`, waits out the Duo's blank launch
  frames, and gives the simulators their own settings back. `--scene NAME` starts the app with `BK_LOOK_SCENE=NAME`, which
  `init_data()` and `init_win()` can read on iOS. When you copy new scripts into an app, `scripts/look-ios.sh` and
  `scripts/contact-sheet.m` belong with them (#53)
- 2026-12-27: Test a `--small` device link with HMAC and AES-GCM, and iOS stacks of several pages that open at once, fold
  and go back one page at a time. Closes #43 (#53)

### Changed

- 2026-12-27: **Breaking:** `MediaCommand` adds `SkipForward`, `SkipBackward` and `SessionLost`, which exhaustive matches must
  handle. Part of #35 (#57)
- 2026-12-27: Deliver plain `app.emit` messages on additional input and load passes too (#57)
- 2026-12-27: Retry a CI job automatically, up to three times, when GitHub could not provide a hosted runner for it (#52)

### Fixed

- 2026-12-27: Keep the app that `bk dev` runs from reading or writing its state through a symlink that takes the place of its
  private folder. `bk dev` also works from a workspace that is reached through a symlink. Closes #49 (#53)
- 2026-12-27: Fit the navigation bar to the search field when the text size changes while an iPad app runs. Closes #48 (#53)
- 2026-12-27: Put a row's badge beside the value below its text at accessibility text sizes on iOS, in left-to-right and
  right-to-left text, so the title and subtitle have the whole width. Closes #47 (#53)
- 2026-12-27: Accept packages with a dot in their name, such as `notes.shots`, in `bk dev`, `run`, `build` and `archive` (#61)

## [0.5.0] - 2026-12-27

### Upgrading from 0.4.0

This release has no breaking changes. Blood stays at 0.0.25 and the minimum iOS version stays at 17.4.

Run `./bin/bk new` from v0.5.0 to generate a fresh app, and copy its `vendor/bloodkit/`, `bin/bk` and `scripts/`
into yours. To use `bk.json`, copy that too and fill in your app's settings. Without it, your `scripts/run-mac.sh`
and `scripts/run-ios.sh` keep working. To refresh the guides, also copy `AGENTS.md`, `docs/API.md` and
`skills/bloodkit/SKILL.md`.

### Added

- 2026-12-27: Accept `--framework NAME`, `--resource PATH` and a layered `--icon App.icon` from Icon Composer in
  `bk build ios`, `bk run ios` and `bk archive ios` (#39)
- 2026-12-27: Add `bk.json`, one file for an app's name, bundle ID, icon, accent color, frameworks, resources, entitlements
  and background audio. `bk dev`, `run`, `build` and `archive` all read it, and `bk new` writes it in place of
  `scripts/run-mac.sh` and `scripts/run-ios.sh`. Apps without one keep using those scripts. When you copy new scripts into
  an app, `scripts/bk_app.py` belongs with them (#42)
- 2026-12-27: Add `--bloodkit DIR` to `bk dev`, `bk run` and `bk build`, to try a local BloodKit clone in an app without
  changing the app's files. `bk dev` also reloads when the clone is saved (#42)
- 2026-12-27: Support Git dependencies on BloodKit in `bk` and accept `--framework` and `--resource` in `bk dev ios` (#42)
- 2026-12-27: Check in `bk check` and CI that both hosts account for every native event and that event and `UI_FX_*` IDs
  match and stay unique. `bk dev` also warns once per window about an event kind it doesn't know (#50)

### Changed

- 2026-12-27: Run CI on one macOS runner and select expensive pull request checks by changed path (#46)
- 2026-12-27: Document how to share C and Objective-C sources with `common: Link`, and how iOS sandbox paths, backups and
  the flat app bundle work. The agent guides now start UI work with `bk dev`. Part of #36 (#50)

### Fixed

- 2026-12-27: Use an absolute output path in `accent-color.sh` so parallel builds write assets to the right
  bundle (#39)
- 2026-12-27: Keep `bk dev` from writing through a symlink that takes the place of one of its private build
  folders (#42)
- 2026-12-27: Say where app sources belong when `<pkg>/src/` is missing or has no `.blood` files, instead of failing in
  `gen-entry.sh` without a useful path. Part of #36 (#50)
- 2026-12-27: Fix a race in `text_wrapping.m` that could fail the test on a busy Mac (#50)

## [0.4.0] - 2026-12-27

### Upgrading from 0.3.1

These changes are breaking.

- Set `toolchain: "0.0.25"` in your app's `workspace.blood`. BloodKit 0.3.1 used Blood 0.0.22, so your own code
  may need changes too: see the upgrade notes for Blood
  [0.0.23](https://github.com/anomalyco/blood/releases/tag/v0.0.23),
  [0.0.24](https://github.com/anomalyco/blood/releases/tag/v0.0.24), and
  [0.0.25](https://github.com/anomalyco/blood/releases/tag/v0.0.25).
- Apps now need iOS 17.4 or later. They no longer install on iOS 17.0–17.3.
- If you set `BLOOD_CACHE_DIR`, point it outside the workspace. Blood 0.0.25 rejects a cache inside it.
- Run `./bin/bk new` from v0.4.0 to generate a fresh app. Copy `vendor/bloodkit/`, `bin/bk`, `scripts/build-mac.sh`,
  `scripts/build-ios.sh`, `scripts/archive-ios.sh`, `scripts/accent-color.sh`, `scripts/app-metadata.sh`,
  `scripts/compile-metallib.sh`, and `scripts/doctor.sh` into your app together.
  To refresh the guides, also copy `AGENTS.md` and `docs/API.md`.
- Remove any use of the liquid field demo helpers listed under Removed. They have no replacement. For glass, use
  `ctx_add_liquid_glass`.
- Remove calls to the 48 undocumented layout and scrolling helpers in `ui_plan.blood` and `rows.blood`.
  These helpers are now private (#32)

### Added

- 2026-12-27: Document three-tier row-by-ID scrolling guidance for 100,000-row virtual lists in `docs/API.md` (#16)
- 2026-12-27: Add opt-in `--small` to `bk build`, `bk run`, and `bk archive ios`, which optimizes Blood code for size.
  It disables loop unrolling, so hot numeric loops that index small stack arrays can become much slower. Part of #1
  (#22)
- 2026-12-27: Add optional IPA export and direct App Store Connect upload to the experimental `bk archive ios`
  command. Archives still work offline by default (#18)
- 2026-12-27: Let apps declare non-exempt encryption for export compliance and merge their privacy manifest with
  BloodKit's required API reasons in `bk archive ios` (#18)
- 2026-12-27: Add `bk archive ios`, which makes an `.xcarchive` offline with your version, build number, 1024x1024 icon,
  optional entitlements, and a dSYM that covers Blood and native code (#14)
- 2026-12-27: Accept `--version`, `--build`, and `--entitlements` in `bk build ios` and `bk run ios` (#14)
- 2026-12-27: Put a privacy manifest for BloodKit's own use of `UserDefaults` and `stat`, and the Xcode and SDK
  versions, in iOS device builds (#14)

### Changed

- 2026-12-27: Move BloodKit and new apps from Blood 0.0.22 to 0.0.25 (#11, #33)
- 2026-12-27: macOS raw-event listeners now receive `EV_MEMORY_WARNING` under system memory pressure (#27)
- 2026-12-27: Make the iOS release optimization explicit (`--opt 3 --lto off`). Part of #1 (#22)
- 2026-12-27: Declare all four iPad orientations in the iOS app's `Info.plist` (#14)
- 2026-12-27: Raise the minimum iOS version from 17.0 to 17.4 (#11)
- 2026-12-27: Fail CI unless the rebuilt `.metallib` files match the committed ones byte for byte, along with
  `compiled.sha256` (#11)

### Fixed

- 2026-12-27: Keep the pages an app has open when an iPhone Duo folds. With two or more pages above the first,
  UIKit put them off and the app was told that somebody had gone back; opening two or more pages at once now
  replaces the stack directly without sliding in (#38)
- 2026-12-27: Link `--small` iOS builds of apps that use TLS. The linker stopped at the AES and SHA instructions
  (#40)
- 2026-12-27: Avoid caching blank glyphs or incomplete shaped lines when rasterization or R8 buffer allocation fails,
  so subsequent frames retry cleanly (#31)
- 2026-12-27: Skip or retry text runs over 256 glyphs and symbols when memory runs out, instead of crashing or
  caching a blank symbol (#29)
- 2026-12-27: `BKIOSViewController` now allows all four orientations on iPad, including upside-down portrait,
  matching the generated `Info.plist`. iPhone orientations are unchanged (#28)
- 2026-12-27: Reject carriage returns (CR) and line feeds (LF) in inherited app settings so they cannot introduce
  extra command-line arguments such as `--upload` (#18)
- 2026-12-27: `bk doctor` no longer tells you to set `DEVELOPMENT_TEAM`, which nothing reads. It names
  `CODESIGN_IDENTITY` instead (#14)
- 2026-12-27: Skip caching a measured or shaped line of text when memory runs out, instead of crashing.
  Part of #9 (#25)

### Removed

- 2026-12-27: **Breaking:** Make 48 undocumented layout and scrolling helpers in `ui_plan.blood` and `rows.blood`
  private. Part of #9 (#32)
- 2026-12-27: **Breaking:** Remove the unreferenced liquid field demo helpers: `liquid_sim_spawn_ripple`,
  `liquid_sim_step`, `liquid_sim_pack`, `LiquidFieldSim`, `LiquidOrb`, `LiquidRipple`, `ctx_add_liquid_field`,
  `ctx_add_metaball_glass`, `ctx_add_crystal_sphere`, and `RenderContext.liquid_field`. `LiquidFieldUniforms` is now
  internal. Part of #9 (#25)

### Performance

- 2026-12-27: Budget resident artwork at 64 MiB per window including mipmaps, with a 320-entry ceiling.
  Visible artwork stays pinned. BloodKit evicts off-screen artwork in least-recently-used order and trims
  off-screen artwork under memory pressure on macOS and iOS (#27)
- 2026-12-27: Precompute plain-text wrap breakpoints to make `form_resize_200` about 5× faster (2.78 ms p50,
  5.76 ms p99). Clear cached TextKit layouts when reclaiming memory (#24)
- 2026-12-27: Cut median CPU time on the 200-row Mac form resize benchmark by about 20% by reusing prepared
  TextKit layouts across width changes (#20)

## [0.3.1] - 2026-12-27

### Upgrading from 0.3.0

Run `./bin/bk new` from v0.3.1 to generate a fresh app. Copy `vendor/bloodkit/`, `scripts/build-ios.sh`, and
`scripts/compile-metallib.sh` into your app. To refresh the API guides, also copy `docs/API.md` and `docs/LOW_LEVEL_API.md`.

### Fixed

- 2026-12-27: Set `MinimumOSVersion` in the iOS app's `Info.plist` from the same `MIN_IOS` setting as the Mach-O
  `minos` and the asset catalog deployment target (#4)
- 2026-12-27: Keep Mac confirm and cancel buttons within the sheet width. Long titles now end in an ellipsis so
  the buttons stay visible without overlapping (#12)

### Changed

- 2026-12-27: Speed up GitHub Actions with three parallel macOS jobs, parallel Metal shader compilation, and a
  fast path for documentation-only changes (#3)
- 2026-12-27: Make the right-to-left row truncation test about 2.6 times faster with the same regression coverage (#2)
- 2026-12-27: Add `CONTRIBUTING.md`, `SECURITY.md`, issue templates, and README setup tips. Remind bug reporters to
  redact identifying details from logs (#2, #5, #10)

### Removed

- 2026-12-27: Remove the top-level `crimson/` demo. `docs/LOW_LEVEL_API.md` now links directly to the maintained
  low-level Mac sample (#5, #10)

## [0.3.0] - 2026-12-26

**Upgrade notes**

- To upgrade a v0.2.3 app, run `./bin/bk new` from v0.3.0 to make a fresh app and replace your app's `vendor/bloodkit/`,
  `bin/bk`, `scripts/build-ios.sh`, and `scripts/compile-metallib.sh` together (keep your app's own `scripts/run-mac.sh`
  and `scripts/run-ios.sh`). Blood sources, native host files, and shader scripts must update together: `bin/bk` and
  `scripts/build-ios.sh` now verify precompiled shaders via `scripts/compile-metallib.sh --check` against
  `vendor/bloodkit/shaders/compiled.sha256` (#297), and `AX_ROLE_HEADING` updates both Blood and native hosts (#286)
- Section titles now use `AX_ROLE_HEADING` (16) instead of `AX_ROLE_STATIC_TEXT` (13), and on Mac their accessibility
  role changes from `AXStaticText` to `AXHeading` (#286). Code or UI tests that match section headers by
  `AX_ROLE_STATIC_TEXT` or `AXStaticText` should update to accept `AX_ROLE_HEADING` / `AXHeading`.
- `fx.notify_cancel("")` used to cancel all pending reminders and now does nothing (#266). Apps that relied on it must
  call `fx.notify_cancel_all()` instead. Reminders scheduled with an empty key get a random ID, so only
  `fx.notify_cancel_all()` removes them.

### Added

- 2026-12-26: Expose list and form section titles as accessibility headings (`AX_ROLE_HEADING = 16`: `AXHeading` on Mac,
  `UIAccessibilityTraitHeader` on iOS) so VoiceOver's headings rotor can jump between sections (#286)
- 2026-12-26: Align and cut canvas text by its real width with `cv.text_right`, `cv.text_center` and `cv.text_fit`, and
  document that `y` is the top of a `size * 1.3` line box (#268)

### Changed

- 2026-12-26: Verify precompiled Metal shaders against `bloodkit/shaders/compiled.sha256` instead of file timestamps
  and compiler-specific recompile bytes, stopping false `bk check` failures and silent `.metallib` rewrites across
  Metal compiler versions (#297)
- 2026-12-26: Split the declarative API reference into `docs/API.md` (copied into generated apps) and repository test
  harnesses into `docs/TESTING.md`, trimming `AGENTS.md` and removing hardcoded Blood compiler versions from current
  docs (#294)
- 2026-12-26: Wrap long `s.text` rows in forms on Mac, iPhone and iPad instead of truncating to one line; short
  single-line rows keep their height, and longer or multi-line rows grow taller to match SwiftUI (#284)

### Fixed

- 2026-12-26: On iPhone and iPad, keep list row content and the reorder handle's touch area clear of the wider reorder
  grabber at larger Dynamic Type sizes (#298)
- 2026-12-26: On iPhone and iPad, keep drawing a list row's badge at accessibility text sizes when its value stacks
  below the title; rows with long text beside a badge can be taller than before (#295)
- 2026-12-26: On iPhone and iPad, a lone carriage return now starts a new line in form values, pickers, list rows and
  section headers. On Mac, a long value beside a wrapping list title with a carriage return is no longer cut too early
  (#287)
- 2026-12-26: On Mac, expose list section headers to VoiceOver when tiled scrolling is enabled (#285)
- 2026-12-26: On Mac, show the label on toolbar buttons and menus that have no symbol (or an unknown symbol name)
  instead of drawing a blank button (#283)
- 2026-12-26: On Mac, wrap long titles and subtitles in empty states and cut long section headers in lists, instead of
  running off the page (#282)
- 2026-12-26: On iPhone and iPad, move a form picker's choice below its label when they do not fit on one line,
  matching SwiftUI; low-level callers using `ios_picker_row_height` with long labels should use
  `ios_picker_row_height_ex` (#281)
- 2026-12-26: On Mac, show long form values in full, wrapped and right-aligned as in SwiftUI, and start a new line at
  line breaks in form labels and values; such rows are taller than before (#280)
- 2026-12-26: On iPhone and iPad, wrap long form labels and move long values below them instead of drawing over each
  other; such rows are taller than before. On Mac, keep long photo, loading and button labels inside the form (#278)
- 2026-12-26: On iPhone and iPad, move a long row value below the title and subtitle instead of squeezing them; such
  rows are taller than before (#276)
- 2026-12-26: On iPhone and iPad, stop a row's inline button from covering its value, badge or chevron (#275)
- 2026-12-26: Keep Mac row values inside the row (cutting long values while preserving up to half the width for title
  and subtitle) and end single-line row values at their first line break on Mac and iOS (#274)
- 2026-12-26: Text cut to one line now ends at its first line break, with `...` if more follows, instead of running the
  lines together. VoiceOver still reads all of it (#273)
- 2026-12-26: Cut Hebrew, Arabic and mixed text to the room it has, so titles no longer run into the value beside them
  or shrink to a bare `...` (#271)
- 2026-12-26: Ignore empty keys in `fx.notify_cancel("")` instead of cancelling every pending reminder; keep
  `fx.notify_cancel_all()` for clearing all reminders (#266)

## [0.2.3] - 2026-12-26

**Upgrade notes**

- To upgrade a v0.2.2 app, run `./bin/bk new` from v0.2.3 to make a fresh app and replace your app's entire
  `vendor/bloodkit/` directory with the new app's copy. No public Blood signatures, C host headers or starter files
  changed since v0.2.2.

### Fixed

- 2026-12-26: Measure split-view iOS list rows without the chevron they hide beside a detail page, so unfolded iPhone
  Duo and iPad rows no longer get uneven heights (#270)
- 2026-12-26: Fix crashes when a worker thread and the main thread use audio players or Now Playing at the same time, and
  keep a player silent if it is closed, stopped or paused while its audio session starts (#269)
- 2026-12-26: Keep active canvas widths past 128 so pages and sheets with many canvases stop redrawing three times a
  frame (#267)

## [0.2.2] - 2026-12-26

**Upgrade notes**

- To upgrade a v0.2.1 app, run `./bin/bk new` from v0.2.2 to make a fresh app and replace your app's entire
  `vendor/bloodkit/` directory with the new app's copy. Blood sources and native host files must update together: there
  are new host headers (`bloodkit_clipboard.h` and `bloodkit_notify.h`), and `BkHost` adds the internal raw host symbols
  `bk_clipboard_read_begin`, `bk_clipboard_read_finish`, `bk_app_data_export_unique` and `bk_app_drain_events`.
- Existing v0.2.0 and v0.2.1 public Blood function signatures are unchanged, and the new struct fields have defaults.
- Mac tables whose columns have slack (`width` above `min_width`) now shrink in proportion to that slack in a narrow
  pane instead of clipping (#259). To keep the old fixed widths and sideways scrolling in a table by itself, set
  `min_width` equal to `width`. A table on a page with other blocks can't scroll sideways and still shrinks to fit.
- A canvas now has its real width in the first frame (#262). When a canvas appears or changes width, `draw` can run up
  to twice more in that frame, and up to twice again for one in an iOS sheet or cover. Keep `draw` idempotent and don't
  count its calls.
- Low-level apps that read events themselves should copy text with `host_event_text` before polling again. Each window
  has a 32 MiB budget for retained text, and under pressure the host can reclaim delivered text after that (#236)
- For downloads saved straight to a file, `body_len` is now 0. Low-level apps that used it as the file's size should
  read `bytes_received` (#246)
- Starter fixes for sample resets and detail edits (#241) and for item commands (#243) live in the generated app's own
  `state.blood` and `draw.blood`; new `./bin/bk new` apps include them automatically, and existing apps can port them
  selectively.

### Added

- 2026-12-26: Support using BloodKit as a Git dependency with Blood 0.0.23, tested with a Mac program by
  `./scripts/test-git-consumer.sh`. The SDK itself stays on Blood 0.0.22 (#238)

### Changed

- 2026-12-26: Launch the Catalyst page-stack test behind the active Mac app, stop only its own build, and fail when
  `--only` matches no case (#260)
- 2026-12-26: Keep Catalyst test windows behind the active Mac app, and fail a run if a test app takes focus (#248)
- 2026-12-26: Give each defaults test its own key and remove it afterwards so overlapping test runs cannot overwrite
  each other's values (#256)
- 2026-12-26: Wait for the parent list, sheet and build-error overlay in the Mac dev loop test instead of checking once
  (#245)
- 2026-12-26: Read the Blood version for generated apps, test workspaces and the album benchmark from `workspace.blood`,
  and remove the compiler caches of disposable test builds with their workspaces (#239)

### Fixed

- 2026-12-26: Canvases have their real width in the first frame, including sheets, covers, inspectors and Settings.
  `draw` can run up to twice more in a frame to measure them, and up to twice again for an iOS sheet or cover (#262)
- 2026-12-26: Fixed a rare crash when pictures were still loading while you scrolled or closed a window (#263)
- 2026-12-26: Fixed reminders that still arrived after being cancelled right after they were scheduled (#261)
- 2026-12-26: Shrink Mac table columns proportionally toward `min_width` in narrow panes instead of clipping, and hash
  resolved widths into tiled table keys (#259)
- 2026-12-26: Keep Mac context menus responsive to the mouse by scheduling them on a default-mode timer instead of a
  run-loop block (#257)
- 2026-12-26: Read complete keychain secrets instead of cutting them at 4,096 bytes, returning `.None` at 16 MiB or
  more, and deliver incoming URLs such as OAuth callbacks whole or not at all (#258)
- 2026-12-26: Paste complete clipboard text on Mac and iOS, up to 16 MiB, instead of cutting it at 8,192 bytes or, on
  Mac, at an embedded NUL (#251)
- 2026-12-26: Return complete `fx.prompt` answers, report an answer that cannot be kept as a cancellation, and stop
  tracking prompts the host refused (#250)
- 2026-12-26: Read complete defaults and restored window state instead of cutting them at 4,096 bytes, returning `.None`
  at 16 MiB or more (#249)
- 2026-12-26: Limit picture file and folder watches together to a quarter of the process's file descriptor limit, at
  most 256, so many covers cannot block saves. Pictures over the limit are watched when a slot opens (#247)
- 2026-12-26: Keep text edits and Return with the sheet or cover that sent them so they cannot reach a replacement that
  reuses the field ID (#244)
- 2026-12-26: Report zero buffered bytes for file downloads so `net_response_bytes` no longer allocates the size of the
  file, and reject malformed download paths and request bodies before the request starts (#246)
- 2026-12-26: Limit Edit, Favorite and Delete in the `./bin/bk new` starter's Item menu to selected items that are
  visible, so queued commands cannot reach hidden or replacement rows (#243)
- 2026-12-26: Deliver native form edits once and in order with Save, Return and Cancel, reject those from a replaced
  sheet or cover, and keep small fractional stepper increments (#240)
- 2026-12-26: Keep existing files when `fx.export_file` writes to a chosen folder on iPhone and iPad by numbering the
  new one, and report every export that finishes in the same poll (#242)
- 2026-12-26: Ask before the `./bin/bk new` starter resets its sample data, refuse a reset that is out of date after
  edits in another window, and save small priority changes (#241)
- 2026-12-26: Keep complete native text edits and submissions, up to 16 MiB each, instead of cutting them at 4,096 bytes
  on Mac and 65,535 on iOS (#236)
- 2026-12-26: Keep the iOS app's window size and size class current under a full-screen cover while the device rotates,
  resizes or folds (#237)
- 2026-12-26: Submit the text as it was at each Return, in input order, when more typing or presses arrive in the same
  poll (#234)
- 2026-12-26: Save the latest switch, picker, stepper, color, date and time values when a sheet confirms in the same
  poll (#235)

## [0.2.1] - 2026-12-26

**Upgrade notes**

- To upgrade a v0.2.0 app, run `./bin/bk new` from v0.2.1 to make a fresh app and replace your app's entire
  `vendor/bloodkit/` directory with the new app's copy so Blood sources and native host files update together
  (`BkHost` adds the internal raw host symbols `bk_accessory_generations` and `bk_surface_sheet_dismissing`).
- To pick up the unified iOS simulator filtering and ranking fixes, also copy `scripts/build-ios.sh`,
  `scripts/dev_loop.py` and `scripts/doctor.sh` together from the new app (`bin/bk` and the run scripts are unchanged).
- Existing v0.2.0 public Blood function signatures are unchanged, and the new internal struct fields have defaults so
  existing struct literals continue to compile.
- Starter improvements for keyed storage (#214) and concurrent edits/undo (#220) live in the generated app's own
  `state.blood` and `draw.blood`; new `./bin/bk new` apps include them automatically, and existing apps can port them
  selectively.

### Added

- 2026-12-26: Play local audio files in Blood Tunes (`examples/player`) via `AudioPlayer` alongside its built-in
  simulated tracks (#215)

### Changed

- 2026-12-26: Exercise simulator inventory parsing and valid `simctl` JSON in the doctor toolchain tests (#224)
- 2026-12-26: Share iOS simulator filtering, clone exclusion and ranking with `./bin/bk doctor` (#223)
- 2026-12-26: Share iOS simulator selection across `./bin/bk dev ios` and `./bin/bk run ios`, preferring ordinary booted
  iPhones and excluding internal check clones (#219)
- 2026-12-26: Document local `AudioPlayer` playback, Mac remote-control handoff and non-blocking FIFO rejection (#217)
- 2026-12-26: Mark Metal-only tests with `@tag("metal")` so CI requires every GPU-free framework test and both example
  suites when no Metal device is available (#216)
- 2026-12-26: Upgrade the `./bin/bk new` starter template from legacy JSON reads and writes to keyed reads
  (`fx.load_data`), acknowledged saves (`fx.save_data`) and retry recovery (#214)

### Fixed

- 2026-12-26: Bind iOS cover Close, sheet Cancel/Confirm, swipe-dismiss attempts and discard prompts to the presenting
  surface and declarative modal ID so queued events, reparenting, background ticks and same-poll resizes cannot dismiss
  a replacement modal (#233)
- 2026-12-26: Replace visible iOS sheets and covers cleanly when their IDs change, serializing top-down teardown,
  bottom-up presentation and cover scroll resets while preserving in-progress swipe dismissals (#231)
- 2026-12-26: Skip presenting iOS sheets withdrawn or replaced under the same ID during their pre-transition draw (#230)
- 2026-12-26: Reject trailing slashes, final-component symlinks, directories, FIFOs and sockets before creating parent
  directories or performing atomic writes in `bk_app_data_write` and `bk_app_data_write_ex` (#229)
- 2026-12-26: Break the `bkSheetNav` retain cycle so closed UIKit sheet and cover navigation stacks release their pages,
  canvases and zoom handles (#228)
- 2026-12-26: Exclude player bar transport button touches from the iOS bar tap recognizer so Play, Pause and Next do
  not also open Now Playing (#227)
- 2026-12-26: Reject trailing-slash, symlink and non-regular download destinations in `NetRequest.download` and commit
  staged downloads with atomic `rename` to protect existing directories and links (#226)
- 2026-12-26: Bind `app.active_destination` per window in Blood Tunes so Up Next stays selected across playback, cover
  dismissal and navigation (#225)
- 2026-12-26: Queue player bar presses in FIFO order and stamp their bar generation at native enqueue time so rapid
  presses and 64-event poll boundaries cannot drop or rebind actions (#218)
- 2026-12-26: Allocate fresh wrap-safe timer IDs and stop the previous timer unconditionally when replacing a repeating
  `fx.every` timer (#222)
- 2026-12-26: Retire failed undo/redo pairs and verify per-item removal tombstones in Roast Log so stale cross-window
  replays cannot resurrect deleted or edited roasts (#221)
- 2026-12-26: Add per-field three-way merge with explicit conflict resolution and retired-pair undo guards to the
  `./bin/bk new` starter template (#220)
- 2026-12-26: Keep Blood Tunes Mac remote media controls with the active playback window when opening additional
  windows and hand ownership back on local playback actions (#213)

## [0.2.0] - 2026-12-26

**Upgrade notes**

- To upgrade a v0.1.0 app, run `./bin/bk new` from v0.2.0 to make a fresh app. Replace your app's entire
  `vendor/bloodkit/` directory with the new app's copy. The split updated `ui.blood`, `ui_runtime.blood` and
  `bloodkit_metal.m` and added new Blood and `.inc` files. Copying individual files can leave the two versions
  mixed. The generated copy includes `VERSION`, `LICENSE` and `THIRD-PARTY-NOTICES.md`, which live outside
  `bloodkit/` in the repository.
- In low-level struct literals, initialize `UiEffectCmd.elapsed_s`, `UiFrameInputs.media`, `UiFrameInputs.storage`,
  `UiWindowRuntime.media`, `UiWindowRuntime.storage` and `UiWindowRuntime.photo_recheck`. Existing public function
  signatures are unchanged.

### Added

- 2026-12-26: Add Blood Tunes (`examples/player`) to show declarative media commands, scrubbing in the player bar
  and a Now Playing cover with a simulated playback clock. For real background playback, see
  [docs/API.md](docs/API.md#media-commands-and-background-audio) (#203)
- 2026-12-26: Receive media commands with `app.media_commands` or `app.on_media_command`, choose which to handle with
  `fx.media_commands` and update Now Playing with `fx.now_playing` and `fx.clear_now_playing`. Closing a window releases
  its audio ownership. iOS background audio ticks skip Metal rendering (#200)
- 2026-12-26: Add Roast Log (`examples/log`) to show keyed storage, safe autosave, retry and undo (#199)
- 2026-12-26: Report the result of `fx.load_data` in `app.data_read` and of `fx.save_data` in `app.data_saved`, by key.
  Each read takes one snapshot and requires valid UTF-8. Storage is synchronous and suited to small app state
  in regular files (#198)
- 2026-12-26: Add typed runtime hooks for media and storage (#195)

### Changed

- 2026-12-26: Move iOS layout tests that need Metal to `ui_ios_metal_tests.blood` so CI can require the rest to
  pass without a GPU (#209)
- 2026-12-26: Include `bloodkit_dev.m` in CI checks for all three SDKs and run type checks and tests for both examples (#207)
- 2026-12-26: Run `examples/log` and `examples/player` tests in `./bin/bk check` and add eight native regression
  suites across `--mac` and `--ios` (#206)
- 2026-12-26: Document keyed storage, media commands and native event delivery (#204)
- 2026-12-26: Split `bloodkit_metal.m` into 14 ordered private `.inc` files (#189)
- 2026-12-26: Split `ui_runtime.blood` into ten Blood files (#187)
- 2026-12-26: Split `ui.blood` by responsibility into five Blood files (#188)

### Fixed

- 2026-12-26: Observe background audio ticks in the tiled page test (#212)
- 2026-12-26: Open storage snapshots with `O_NONBLOCK` and check `S_ISREG` to reject FIFOs and other non-regular
  files without blocking (#210)
- 2026-12-26: Keep audio teardown optional with `__attribute__((weak))` so standalone native hosts can still link
  without `bloodkit_audio.m` (#208)
- 2026-12-26: Recheck picture cache budgets and restore file watches on retained tiles after memory warnings (#205)
- 2026-12-26: Expire delivered event text after 12 further nonzero-capacity polls of its window, or sooner if
  displaced from the last 1,024 delivered payloads (#201)
- 2026-12-26: Preserve the order of durable native events under queue pressure, coalesce download progress and
  limit how many events iOS drains per background audio tick. Each queued text event owns its bytes (#197)

### Performance

- 2026-12-26: Measure album-grid cache pressure on Mac and Catalyst in `Benchmarks/albums` (#202)
- 2026-12-26: Measure the first rotation in a fresh iOS benchmark process (#196)

## [0.1.0] - 2026-12-26

The first commits (2026-12-23) brought the Metal renderer with its Liquid Glass shaders, the Mac and iOS hosts, the
showcases and the adaptive Mac chrome.

### Added

- 2026-12-25: Select iOS simulators by UDID and report archived BloodKit versions (#173)
- 2026-12-25: Test iPad selection and editing across width changes (#172)
- 2026-12-25: Measure lazy framework opens at the iOS host boundary (#168)
- 2026-12-25: Include BloodKit’s license, notices and revision in new apps (#154)
- 2026-12-25: Smoke-test generated apps in CI and expand bk checks (#151)
- 2026-12-25: Add grids, a player bar, covers, rows of any height, timers and a worker thread (#143)
- 2026-12-25: Copy bin/bk into apps generated by new-app.sh (#142)
- 2026-12-25: Let declarative pages be pulled to refresh (#123)
- 2026-12-25: Add unified bin/bk CLI wrapper (#136)
- 2026-12-25: Work a Mac list from the keyboard, and let an app focus a field (#121)
- 2026-12-25: Currency formatting (Foundation-backed) & AGENTS.md notes (shared IDs, dark tint) (#110)
- 2026-12-25: Reload an app on every save, and check a Mac's set-up (#107)
- 2026-12-25: Add dates, pictures, charts, prompts and window restore to draw and on (#104)
- 2026-12-25: Use a real AppKit sheet on the Mac (#102)
- 2026-12-25: Make app.tint and accent colours work on the Mac (#99)
- 2026-12-25: Opt-in IOSurface Metal strip-tile scroll, Mac resize fix, --bk-background & scroll log refinements (#92)
- 2026-12-24: Add opt-in BKScrollLog frame diagnostics, fix Duo sheet AX & Mac menu app name (#91)
- 2026-12-24: Full-order selection, real macOS menus with Cmd+N precedence, and iOS lifted row context menus (#90)
- 2026-12-24: Rewrite starter onto declarative draw/on + rewrite AGENTS.md (#85)
- 2026-12-24: Declarative state-driven draw/on layer + 30-line 100k-row app (#84)
- 2026-12-24: Native NSUndoManager integration on macOS and iOS (#79)
- 2026-12-24: Multi-window app_run_multi, native macOS Settings window & iPadOS scene activation (#78)
- 2026-12-24: Add native NSURLSession networking with offline NSURLCache (macOS + iOS) (#77)
- 2026-12-24: Add scripts/new-app.sh starter generator and atomic host_data storage (#75)
- 2026-12-24: Add hosted NSDatePicker/UIDatePicker, NSColorWell/UIColorWell & macOS trackpad gestures (#73)
- 2026-12-24: Add first-class native audio playback, Now Playing, and hardware media keys (macOS + iOS) (#72)
- 2026-12-24: Add native action sheets, text-input prompt alerts, and macOS destructive alert styling (#71)
- 2026-12-24: Host native UIKit swipe actions and animated delete collapse on iOS (#67)
- 2026-12-24: Host real two-column UISplitViewController for open iPhone Duo & iPad (#59)
- 2026-12-24: Host real view-based NSOutlineView (.sourceList) inside NSSplitViewController sidebar + app_run_window & warning fixes (#58)
- 2026-12-24: Host real NSSplitViewController, toolbar slider/group/toggles, form pop-up & VoiceOver AX fixes (#55)
- 2026-12-24: Native UIKit zoom transitions (push/sheet/full-screen cover) + exact UITouch row-swipe pan (#50)
- 2026-12-24: Hosted UIContextMenuInteraction with lifted Metal preview & hosted picker UIButton (#46)
- 2026-12-24: Multi-surface UIKit-driven pages & sheets (#44)
- 2026-12-24: Host real UIKit controls, UISearchController, and scroll fixes (#43)
- 2026-12-24: Hosted native UINavigationBar, UITabBarController & UITabAccessory (#40)
- 2026-12-24: Hosted real UIScrollView regions with UIKit physics, bounce, edge effects & refresh (#38)
- 2026-12-24: Live OS Reduce Motion synced by default across ctx, springs, nav, sheets & chrome (#36)
- 2026-12-24: Host native iOS UITextField/UITextView in BloodKit with zero-lag sync, occlusion & VoiceOver (#31)
- 2026-12-24: Rich virtualized TableView with f64 scroll, alignment, resize/reorder/hide, multi-select & AX_ROLE_ROW (#14)
- 2026-12-24: Full Dynamic Type scaling, adaptive stacked ios_list_row & ios_list_row_height across AX5 (#12)
- 2026-12-23: Native submenus, SF Symbol menu items, window tabs, file drag-out, Dock progress, Handoff & NSGlassEffectView tinting (#3)
- 2026-12-23: Add iOS CJK IME & hardware shortcuts, iPadOS multi-scene/rotation/pointer/context-menu, and zero-copy AVPlayer YCbCr video cards (#2)

### Changed

- 2026-12-26: Measure Mac input, drawable waits and presentation separately (#184)
- 2026-12-26: Make iOS background audio an explicit build option (#181)
- 2026-12-25: Document iOS simulator selection and declarative BloodKit helpers (#176)
- 2026-12-25: Teach the bundled CLI and adaptive navigation in the app guides (#166)
- 2026-12-25: Split the AppKit host into focused private includes (#164)
- 2026-12-25: Split the UIKit host into ordered private includes (#162)
- 2026-12-25: Default iOS and iPadOS apps to a single scene (#152)
- 2026-12-25: Make iPhone and Duo pages look and move like UIKit's (#145)

### Fixed

- 2026-12-26: Exercise host teardown when closing a Mac window with a sheet (#194)
- 2026-12-26: Check the clipped row fraction after a Catalyst resize (#193)
- 2026-12-26: Keep Mac keyboard selection visible during an animated scroll (#192)
- 2026-12-26: Match the Mac bundle minimum to macOS 15 (#191)
- 2026-12-26: Keep flag-like names intact in bk and update the low-level API guide (#186)
- 2026-12-26: Release undo payloads when native history drops them (#185)
- 2026-12-26: Retire cancelled photo picks and discard rejected panel requests (#182)
- 2026-12-26: Keep the visible tile through fractional width changes (#183)
- 2026-12-26: Fix VoiceOver selection in untiled lists and iPadOS scrolling (#180)
- 2026-12-26: Keep UIKit Back events with their destinations as tabs change (#175)
- 2026-12-26: Keep list and grid positions when a detail changes columns (#174)
- 2026-12-26: Keep iOS lock-screen commands moving across event batches (#178)
- 2026-12-26: Wait for Catalyst to restore its window before testing portrait (#179)
- 2026-12-26: Guard lazy media loading and route audio callbacks to their owners (#177)
- 2026-12-25: Protect unreadable starter data from autosave (#170)
- 2026-12-25: Keep committed Back actions with the tab that owned each page (#167)
- 2026-12-25: Keep page-stack taps clear of tabs and verify swipe cancellation (#171)
- 2026-12-25: Protect download destinations from HTTP errors and cancellation (#169)
- 2026-12-25: Preserve starter app names through generation and signing (#165)
- 2026-12-25: Keep queued taps on the visible split detail (#163)
- 2026-12-25: Open the album that was tapped, and close deleted rows like UIKit (#148)
- 2026-12-25: Keep starter selection and saved items consistent across windows and folds (#161)
- 2026-12-25: Recognize worker hooks only in Blood declarations (#160)
- 2026-12-25: Measure worker idle cost after Catalyst window restoration (#159)
- 2026-12-25: Honor glass button and primary toolbar tints on Mac (#157)
- 2026-12-25: Report file exports only after a successful write (#158)
- 2026-12-25: Move Mac controls and drawn text as one while a page scrolls (#141)
- 2026-12-25: Build Metal shaders in the selected BloodKit package (#156)
- 2026-12-25: Report rejected URLs through net_done so loading can finish (#155)
- 2026-12-25: Read the active Metal canvas in the Catalyst page-end test (#153)
- 2026-12-25: Verify iOS benchmark search results and transition completion (#150)
- 2026-12-25: Match iOS app callbacks to the UIKit host ABI (#149)
- 2026-12-25: Fix bench-ios-scenarios measurement bugs and add Benchmarks harness (#147)
- 2026-12-25: Track nested iOS host dependencies and list all booted simulators (#146)
- 2026-12-25: Stop at the real top of a page, and go there on a second tap of its tab (#140)
- 2026-12-25: Keep a page's scroll place when an iPhone Duo folds or unfolds (#138)
- 2026-12-25: Open an iPhone sheet with the right layout from its first frame (#134)
- 2026-12-25: Fix touch, paging, sleep and background music on iPhone (#131)
- 2026-12-25: Leave other apps' music alone until something plays (#128)
- 2026-12-25: Go back one page, not two (#127)
- 2026-12-25: Open iPhone menus without the keyboard (#126)
- 2026-12-25: Let iPhone forms follow the text size, the app's tint and VoiceOver (#122)
- 2026-12-25: Give iPhone switches the app's own colour (#117)
- 2026-12-25: Let an id name a control only in its own place (#116)
- 2026-12-25: Host iOS form sheet header on native UINavigationBar (zero Metal blur) (#115)
- 2026-12-25: Draw the right rows after a jump, and make scroll_to_top work (#111)
- 2026-12-25: Unclipped landscape hold-menu preview, rotation mid-scroll aspect & VoiceOver row subtitles (#106)
- 2026-12-25: Keep a sidebar section open when its heading is clicked (#105)
- 2026-12-25: Draw one frame for one change (#101)
- 2026-12-25: Lay out wrapped text once and give paragraphs their real height (#98)
- 2026-12-24: Let phone pages scroll at 120 Hz (#93)
- 2026-12-24: Per-field edit revisions prevent fast-typing text loss across iOS and macOS (#88)
- 2026-12-24: Retain swipe AX elements, make sheets modal without phantom toolbar, split d.count vs d.badge (#87)
- 2026-12-24: Fix blind-test visual/system-color parity, idle perf, and swipe button accessibility (#86)
- 2026-12-24: Open Duo split preservation + Sprout iOS fixes (#83)
- 2026-12-24: Eliminate black flash and 3x oversized cold launch on iOS and macOS (#76)
- 2026-12-24: Tag CAMetalLayer, PNG export, ImageIO decode & video sRGB to fix oversaturation (#16)

### Performance

- 2026-12-25: Give back a Mac window's memory in apps with their own loop (#144)
- 2026-12-25: Pace Mac syncTx frames to 0.25 refresh for 120 Hz input (#133)
- 2026-12-25: Make long lists with many sections as cheap as one section, and let the scroll log see tiles (#130)
- 2026-12-25: Pace Mac input bursts to each window's display refresh (#129)
- 2026-12-25: Give back the spare window buffers of a Mac window at rest (#125)
- 2026-12-25: Host iOS CAMetalLayer as a child sublayer so resting layers hide from backboardd (#120)
- 2026-12-25: Free off-screen tiles once a Mac list stops moving (#118)
- 2026-12-25: Stop spinning CADisplayLink during multi-surface iOS nav and sheet transitions (#114)
- 2026-12-25: Lazy-load SafariServices, PhotosUI, and MediaPlayer on first use (#113)
- 2026-12-25: Free a Mac window's memory when it closes (#109)
- 2026-12-25: Make iPhone lists scroll cheaper and end where UIKit's do (#108)
- 2026-12-25: Reduce idle memory footprint and cold/warm launch latency (#96)
- 2026-12-24: CADisplayLink scroll pacing, system-color cache, and zero-CATransaction scroll sync (#89)
- 2026-12-24: Enable CAMetalLayer.framebufferOnly on iOS and macOS (#82)
- 2026-12-24: Defer hidden iOS swipe UICollectionView layout until touch and deduplicate action models (#69)
- 2026-12-24: Add O(log N) lazy VariableListLayout with Fenwick tree and scroll anchoring (#23)
- 2026-12-23: Perf Pass 3: compute blur pyramid, Pass 0+1 static-scene cache, dynamic 2<->3 iOS drawables, zero-alloc wrapped text & cached C truncation (#1)

### Removed

- 2026-12-25: Remove the early showcase and ios_showcase apps, and the scripts that only served them (#137)
