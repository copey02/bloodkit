# BloodKit Declarative API Reference

Complete reference for BloodKit's declarative API (`draw`, `on`, and optional `work`).
For setup, CLI commands, and Blood language rules, see [AGENTS.md](../AGENTS.md).
For `RenderContext`, custom Metal passes, audio/video, and raw events, see [LOW_LEVEL_API.md](LOW_LEVEL_API.md).


> **Bindings and `draw` purity.** A control given `mut x` writes `x` itself and `draw` runs again, so `draw` can run several
> times a frame. It may bind state and call `Derived.ensure`. It must not count, append, toggle, save, call the network or
> allocate ids. Do those in `on`; ask for them with `app.emit`, `app.emit_once` or `app.on_startup`.
> `bk lint` reports `draw-state-write` and `non-idempotent-emit`.

## Taste (what Apple's apps keep to)

A toolbar holds at most 5 items; from 4, put the less-used ones in `p.toolbar_menu`. Exactly one `.Primary`, declared
last, for the page's confirmation or single main action; never for Add or Delete (`.Plain`). Outline symbols only; word
labels only for Edit, Done, Cancel, Save and Select. On a detail page: a hero picture only for one media entity; form
sections hold fields and values; the item's action is a toolbar `.Primary`, a button in `p.header`, or one filled button
in an untitled section of its own, which has no box. Never among fields, nor under a section title.
Call `d.keep_detail()` on every list+detail destination, so the Mac inspector stays as the person left it. Empty data:
`empty_state` (a noun title of 2–5 words, one sentence of 4–14 words, a button of at most 3 words that says what it
does). Filtered to nothing: `no_results`, no button. Sidebar: at most 8 places, 3 headings and 20 letters a name, never
the app's name. Run `./bin/bk audit --beauty` before calling a screen done.

## App & Navigation (`App<Msg>`, `Destination<Msg>`, `Page<Msg>`)

On Mac, New Window gets `Cmd+N` when available. The starter uses that shortcut for New Item, so New Window uses `Option+Cmd+N`. If the app claims both, use the menu.

| Call | Purpose |
|---|---|
| `app.title(t)` / `app.subtitle(s)` / `app.tint(col)` | Window / app title, subtitle, and tint color, as SwiftUI's `.tint`: controls, buttons, sliders, icons of link rows, drawn accents, and on iOS icons, bars and shapes with the tint `.Default`. Mac sidebar icons, selection & search text keep the accent color (`build-mac.sh --accent`). One color is enough: what BloodKit draws in the tint gets as light or dark as it has to be to read in light and dark mode and with Increase Contrast, in the same hue, and a filled button gets white or black ink to match. Pass another one for `!app.is_light_mode()` to choose the shade yourself |
| `app.active_destination(mut win.tab)` | Bind active tab (iOS) / sidebar selection (Mac) |
| `app.nav_path(mut win.path)` | Bind multi-level `NavPath` (synced with UIKit swipe-back) |
| `win.path.depth()` / `win.path.top_id()` / `win.path.top_title()` | Number of pushed pages (`u64`) and the last page's ID and title (`str`). At the root, depth is zero and both strings are empty |
| `win.path.at_id(level)` / `win.path.at_title(level)` | Read the ID or title (`str`) at a zero-based `u64` level. Level 0 is the first pushed page. Out-of-range reads return `""` |
| `win.path.pop()` / `win.path.pop_to_depth(depth)` | Keep the first `depth` pushed pages (`u64`). Pass `0u64` to return to the root. A depth at or above the current depth changes nothing |
| `app.shortcut(key, mods, menu_title, msg)` | Keyboard shortcut + automatic macOS menu command. A command on `Cmd+F`, `Cmd+G` or `Shift+Cmd+G` takes the key from the Edit menu's Find item, which gets it back when the app drops the command |
| `app.shortcut_when_not_typing(key, mods, menu_title, msg)` | The same, but a text field with the keyboard gets the key instead. For keys without Cmd, such as Space or a letter |
| `app.menu(title) { m => ... }` | Mac menu bar: `m.item`, `m.checked_item`, `m.item_ex`, `m.separator` |
| `m.alternate_item(title, key, mods, enabled, msg)` | Takes the place of the menu bar item declared before it while Option is held, as Close All does with Close. With `""` as its `key` it has that item's, with Option |
| `app.on_startup(msg)` / `app.time_changed()` | Once in each window, when it opens / calendar-day & timezone change |
| `app.on_background(msg)` / `app.on_foreground(msg)` | Once in each window, when the app goes to the background / comes back. See [Background and foreground](#background-and-foreground) |
| `app.on_file_drop { path => .Import(path.clone()) }` | macOS only. Map each file dropped on this window to a message in pasteboard order, including duplicates. Sheets and popovers count as part of the window. Folders arrive as paths. Only the first draw sees the paths. Tests can push paths into `UiFrameInputs.dropped_files`. On iOS this does nothing. |
| `app.launch_args()` / `app.has_launch_arg(flag)` / `app.launch_arg_value(flag)` | The arguments the app was started with |
| `app.win_state_loaded()` | What `fx.save_win_state` kept, once, at the first draw of the first window (later windows start fresh) |
| `app.now()` / `app.today()` / `app.local_day(t)` / `app.days_between(a, b)` / `app.days_from_today(t)` | Time in seconds since 1970, and whole days in the user's time zone, for dates from 1900 to 2100. The same calls are on `fx` |
| `app.relative_day(t)` / `app.format_date(t, date_style, time_style)` / `app.format_number(n, decimals)` / `app.format_currency(n)` / `app.format_currency_code(n, code)` | "Tomorrow", dates, numbers, and money (locale currency or ISO 4217 code like `"EUR"`, `"JPY"`) as the user's region writes them (`DATE_FMT_NONE/SHORT/MEDIUM/LONG/FULL/RELATIVE`). Years are Gregorian, or Buddhist in Thailand; a `LONG` or `FULL` time is a `MEDIUM` one |
| `app.clock()` | The same calls for use inside `app.destination { d => ... }` and in rows, where `app` can't be named |
| `app.keyboard_height()` / `app.margin_leading()` / `app.margin_trailing()` | Points the keyboard covers (0 on Mac) and the system's side margins (20 on Mac), for pages laid out by hand; forms and lists do this themselves |
| `app.data_loaded(key)` / `app.defaults_loaded(key)` | Read results from `fx.load_json` / `fx.defaults_get` |
| `app.defaults_missing(key)` | True on the draw when `fx.defaults_get(key, def_key)` reports an absent preference. A stored empty string gives `.Some("")` from `defaults_loaded`. While pending, `defaults_missing` returns `false` and `defaults_loaded` returns `.None`. |
| `app.prompt_done(key)` | The text given to `fx.prompt` (nothing arrives after Cancel) |
| `app.notify_permission_changed()` / `app.notify_permission_denied()` | The answer to a permission request / whether notifications are refused |
| `app.net_done(key)` / `app.photo_picked(key)` / `app.file_exported(key)` | Read a `NetResult` or a file path. `file_exported` reports the path only after the write succeeds. A cancellation or failed write sends no path. |
| `app.file_opened(key)` / `app.files_opened(key)` / `app.file_saved(key)` | Read native Open / Multi-Open / Folder / Save panel paths (intact, no 4 KB cap or newline split) |
| `app.wake_message(key)` / `app.wake_messages(key)` / `app.wake_tag(tag)` | Read FIFO payloads posted by `fx.post_wake` or background threads (`bk_post_user_message` / `post_wake`), in the order they were posted. A flood of them is handled over several frames, so the window stays quick; `wake_message` and `wake_tag` return the last one of the frame |
| `app.scrolled_away(list_id)` | The user has scrolled this list since the app last did, so `fx.follow_row` leaves it alone: time for a "Back to Now" button |
| `app.is_online() -> bool` / `app.is_on_cellular() -> bool` | The current network path is satisfied / uses cellular. An expensive Wi-Fi hotspot alone does not count as cellular. A path cannot guarantee a server will respond. Both the initial and headless defaults are online and non-cellular. Tests can set `UiFrameInputs.is_online` and `.is_on_cellular`. |
| `app.on_open_url { url => .Open(url.clone()) }` | Map each URL the OS delivered at launch or while running to a message, in delivery order, including duplicates. Register the scheme in the app bundle and validate incoming URLs. Only the first draw sees them. Tests can push strings into `UiFrameInputs.opened_urls`. A press on a notification of `fx.notify_open` arrives here too. |
| `app.is_mac()` / `app.is_ios()` / `app.is_compact()` / `app.is_split()` / `app.is_light_mode()` | Query the platform, size class and appearance. In regular width, `is_split()` reflects the previous iOS layout with a detail column. It is false on Mac |
| `app.diff_without_color()` | Differentiate Without Color is on: tell a status by a symbol or a word too, not by color alone |
| `app.page(id, title) { p => ... }` | Single-page app shorthand (no tabs/sidebar) |
| `app.destination(id, label, symbol) { d => ... }` | Tab on iOS, sidebar row on macOS |
| `d.sidebar_only()` / `d.ios_only()` / `d.count(n)` / `d.badge(n)` | Platform visibility, sidebar-only item count (`count`), and red attention badge (`badge`) |
| `d.image(path_or_url)` / `d.image_tex(tex_id)` | Async thumbnail artwork (local file or HTTP(S) URL, 512 MB disk cache) for macOS sidebar rows |
| `d.form { f => ... }`, `d.collection(...)`, `d.virtual_list(...)`, `d.grid(...)`, `d.empty_state(...)` (also on `p`) | Any number per page, drawn in the order declared and scrolled as one; long lists and grids stay lazy anywhere on the page. Beside other blocks an empty list or grid takes no room, a Mac table fits the page's width (as the last block its stripes run to the bottom), and the page is drawn without tiles. Blocks may come and go while the page keeps its place; when none of its lists is left (another list id), it opens at its top. One empty state per page |
| `p.grid(id, count, min_tile_w) { g => ... }` / `d.grid(...)` / `_with_selection(..., mut sel)` | Pictures with titles below, a block like the others: a hero picture, a form as heading, a grid and a list can share one page (`g.id`, `g.title`, `g.subtitle`, `g.badge`, `g.image`, `g.image_fit`, `g.selected`, `g.on_tap`, `g.on_double_tap`, `g.context_action`). `d.grid_with_selection` binds one. With a selection, on the Mac: click, `Cmd`- and `Shift`-click, arrows (with `Shift` they extend) which scroll to the tile, Select All, and Return for `on_double_tap`. `g.context_action` is a right click on the Mac and a long press on the iPhone. When the width changes, the tiles at the top of the screen stay there |
| `p.cards(id, count, min_card_w, height) { g => ... }` / `d.cards(...)` / `cards_with_selection(..., mut sel)` | The same grid with cards of text instead of pictures, `height` points high: `g.symbol(name, tint)` at the top (`"bk.working"` is the moving grid of work under way), `g.note(text, tint)` in the corner across from it, `g.title` on up to two lines, `g.text` in the room that is left, and `g.foot` in one quiet line at the bottom. Every part may be left out. `g.id`, `g.selected`, `g.on_tap`, `g.on_double_tap` and `g.context_action` are those of `p.grid`, and so are the clicks and keys. On iOS a card grows with the text size, and with very large text fewer stand side by side |
| `p.adaptive_collection(id, count, min_tile_w) { i => ... }` / `d.adaptive_collection(...)` | Tiles like a `grid` where two or more fit side by side, and otherwise a list whose rows have a small picture. On the iPhone and iPad it is always a list in the column beside a detail pane, so an open iPhone Duo shows tiles until a detail opens. It is chosen by the width the collection really has, before anything is shown. When it changes, the first item on screen stays, or the rows below it if it is scrolled out of sight, unless the app is scrolling somewhere else. Declare each item once: `i.index`, `i.id`, `i.title`, `i.subtitle`, `i.badge` (the value of a row), `i.image`, `i.image_tex`, `i.selected`, `i.on_tap`, `i.on_double_tap` and `i.context_action` do the same in both. `i.is_row` tells which it is, for what only `i.row` (a `Row`) or `i.tile` (a `GridItem`) can do |
| `p.canvas(id, height, ax_label) { cv => ... }` / `d.canvas(...)` / `c.canvas(...)` | A page or cover that is all your own drawing, with pictures, buttons and things to drag. See [Pages you draw yourself](#pages-you-draw-yourself) |
| `d.detail(id, title) { p => ... }` | Mac inspector or the secondary column of an iOS split view. Bind the path and declare a pushed page in compact width. Give both the same stable item ID to keep the scroll position through a fold |
| `d.pushed_page(id, title) { p => ... }` | Multi-level pushed navigation page (`NavPath`). On the Mac it replaces the destination's page, title and toolbar, with a back button in the toolbar. A popped page forgets how far it was scrolled. Levels may share page, list and control ids |
| `d.pages(path) { p, move id => ... }` | One page for each level of a `NavPath`, with the title the path has for it. The first level is `d.detail` in regular width (the Mac's inspector) and `d.pushed_page` in compact width; every further level is a `pushed_page`. Bind the same path with `app.nav_path`. It replaces the loop over the levels: don't also declare a detail or pushed pages for that path. Use `d.detail` and `d.pushed_page` where a wide window without a selection has a detail to show too |
| `p.hero_image(path, height, placeholder_sym)` | Large picture above everything else on the page (a form, lists, grids), loaded off the main thread; it scrolls with them |
| `p.hero_image_fit(path, size, radius, shadow, placeholder_sym, ax_label)` | The same shown whole and centred on the page itself, like an album's art: at most `size` points wide and high, smaller where the page or the inspector is narrower |
| `p.header { h => ... }` (also on `d`) | The top of a page about one thing: an album, a person, a book. Picture, title and buttons stand on the page itself, never in a card, and scroll with what is below. `h.artwork(path, placeholder_sym, ax_label)` (at most 240 points wide and high, or a `size` after the label), `h.title(text)` (the page's title without it), `h.subtitle(text)`, `h.detail(text)`, and the buttons in the order declared: `h.primary(id, label, sym, msg)` is the filled one, `h.button(...)` a plain one and `h.icon(...)` a round one with a symbol alone (`label` is its tooltip and VoiceOver name); all take `true` after `msg` to be disabled: `h.primary("play", "Play", "play.fill", .Play, data.queue.is_empty())`. With 480 points or more the words stand beside the picture and the buttons end where it ends; narrower, or at the accessibility text sizes, all of it is centred below. The bar leaves the page's title out until the header's has scrolled away. Use it instead of a form with a picture and buttons, and in place of `hero_image` |
| `app.accessory { a => ... }` | Persistent player bar. On Mac, the native bar can update progress without a Metal redraw. On iOS 26 and later, `UITabAccessory` needs at least two visible destinations. Use `a.title`, `a.subtitle`, `a.artwork`, `a.progress`, `a.tint`, `a.primary_button`, `a.secondary_button` and `a.on_tap`. The Mac's bar is a capsule over the page and the inspector, with room for more: `a.back_button(symbol, label, msg)` and `a.forward_button(symbol, label, msg)` around the primary button (a forward button takes the secondary one's place), `a.times(gone, left)` beside the progress, `a.mark(from, to)` for a stretch that is skipped or, with both the same, a gap between chapters, and `a.button(id, symbol, text, label, on, msg)` and `a.menu(id, symbol, text, label, on) { m => m.option(...) }` at its end. A narrow bar leaves out the first of those at its end. The iPhone's bar ignores all six |
| `a.artwork_tex(tex_id, placeholder_symbol)` | Supply player artwork from a texture ID (`u32`). An empty placeholder symbol (`str`) defaults to `"music.note"` |
| `a.on_seek { at, done => .Seek(at, done) }` | The Mac bar reports a fraction from 0 to 1. Each release sends `done == true`. Within a frame, a later move or the release replaces the pending move. Update the displayed time on every message and seek the player on release. VoiceOver exposes a slider. On iPhone, put `s.slider` in the cover the bar opens |
| `app.cover(id) { c => ... }` | Full-window modal cover e.g. Now Playing (`c.title`, `c.on_dismiss`, `c.form`, and `c.hero_image_fit(path, size, radius, shadow, placeholder_sym, ax_label)` above the form, on the cover itself as `p.hero_image_fit` is on a page; hides Mac toolbar & split view with real Close button + Escape). On iPhone it has Apple's navigation bar with a Close button, and `c.zoom_from_accessory(true)` grows it out of the player bar: a pull down from its top shrinks it back. `c.on_dismiss` comes with Close, where the cover stays until your state no longer declares it, and once after a pull; still declared then, it comes back. Without `c.on_dismiss`, or with `c.pull_to_dismiss(false)` (something is unsaved), a pull does nothing |
| `c.now_playing { n => ... }` | The full player, in a cover the player bar opens from its `on_tap`. On iPhone and iPad the bar itself turns into it, drawn in Metal, and a finger can pull it up from the bar, down again, or catch it on the way. The colours come from the artwork. Say what plays: `n.artwork(path, placeholder_sym)`, `n.title`, `n.subtitle`, `n.on_subtitle(msg)`, `n.detail` (a few words between the times), `n.track(id)` if two tracks can have the same title and subtitle, `n.position(at_s, length_s) { at => .Seek(at) }`, which sends one message when the slider is let go, and `n.mark(from_s, to_s)` for a stretch that will be skipped. Buttons: `n.play_button(playing, msg)`, `n.back_button(sym, label, msg)`, `n.forward_button(sym, label, msg)`, and in the row at the foot `n.button(id, sym, label, on, msg)`, `n.menu(id, sym, text, label, on) { m => m.option(text, sym, checked, msg); m.divider() }` and `n.route_button()` for AirPlay. `n.more_menu { m => ... }` is the "…" next to the title, `n.volume()` the system's volume, and `n.notice(text, button, msg)` a note on the artwork for as long as you declare it. It can be pulled down only with `c.on_dismiss`. `c.form` and the hero image are left out beside it. With Reduce Motion it fades. On the Mac the same description becomes a form in the cover, without the volume and AirPlay |
| `d.refreshable(refreshing, msg)` / `p.refreshable(refreshing, msg)` | Pull to refresh with the system's `UIRefreshControl`, over any page: a list, a grid, a form, several of them, or an empty state. A pull sends `msg` once, and the spinner stays while `refreshing` is true. No gesture on the Mac, as with SwiftUI: offer the message as View > Reload there |
| `p.search(mut query, placeholder)` | Use `d.search` or the root page on iOS. The native search controller scrolls away by default. On Mac the toolbar search field follows the root or pushed page |
| `p.search_stays()` / `d.search_stays()` | Keep the iOS root search field in sight while scrolling |
| `app.tab_bar_shrinks()` | On iOS 26 and later with at least two iOS-visible destinations, ask UIKit to minimize the tab bar on scroll down |
| `p.toolbar_button(id, label, sym, role, msg)` / `p.toolbar_button_disabled(...)` (also on `d`) | Native toolbar or navigation bar button (`.Plain`, `.Primary`, `.Destructive`). Use `.Plain` for Add. Keep `.Primary` for the page's confirmation, such as Done, or its single main action, at most once per page and declared last. On macOS 26 and later it gets a prominent background in `app.tint` or the system accent. |
| `p.toolbar_menu(id, label, sym) { m => m.option(lbl, checked, msg) }` | Native pull-down `UIMenu` / `NSMenu` (`m.option_ex`, `m.submenu_option_ex`, `m.separator`) |
| `p.tabs(id, symbols, labels, mut selected)` / `p.tabs_changed(id, symbols, labels, selected) { to => .Tab(to) }` (also on `d`) | Tabs for a page that shows one of several things, such as an inspector: an SF Symbol for each, its name in `labels` for VoiceOver and the pointer, and the chosen index (`u64`), bound or sent as a message. On the Mac a detail page's tabs stand in the toolbar over the inspector and, like its toolbar buttons, are cut off and fade with the pane's edge while it slides. On iPhone and iPad they are a segmented control in place of the navigation bar's title |
| `p.scope_bar(id, options, mut selected)` / `p.banner(id, kind, title, message)` / `p.path_bar { b => ... }` / `p.status_bar(text)` (also on `d`) | Filters, a message, the way to this place and a line of facts, at the edges of a page and in place while it scrolls. See [Bars and banners of a page](#bars-and-banners-of-a-page) |
| `p.back_title(title)` | Optional back-button label (empty = iOS 27 chevron-only default). The Mac button is always a chevron; there it is the button's name and tooltip |
| `p.empty_state(sym, title, sub, btn_lbl, msg)` / `p.empty_state_plain(...)` (also on `d`) | Centered empty state with optional action pill |
| `p.no_results(sym, title, sub)` | A search or filter that found nothing |
| `d.sidebar_section(title)` / `d.detail_min_width(points)` / `d.working(on)` | Mac sidebar group heading, inspector minimum width, busy indicator |
| `app.sidebar_pinned(.Cards \| .Section)` / `d.pinned(on)` | Pinned destinations, as cards in two columns or under a heading of their own, `"Pinned"` or the text given after the style. See [Pins, folders and dragging in the sidebar](#pins-folders-and-dragging-in-the-sidebar) |
| `d.folder(mut expanded)` / `d.parent(folder_id)` / `d.icon_tint(tint)` | A folder in the sidebar, a destination inside one, and the color of a sidebar symbol |
| `app.on_sidebar_move { id, target => .Msg(..) }` / `app.sidebar_nesting(on)` / `d.draggable(on)` / `d.accepts_nest(on)` | Drag sidebar items to reorder, pin, unpin and nest them |
| `app.sidebar_unpin_label(label)` / `app.sidebar_footer(id, label, symbol, .Msg)` | The words on the place that unpins a card, and a button at the bottom of the sidebar |
| `d.show_detail(count)` | Opens the detail when `count` (`u64`) differs from the last frame's, for a button or shortcut that shows something there: count up in `on`. The Mac's inspector opens even after the user closed it, and on iPad a list that covers the detail slides away. While `count` stays the same the user opens and closes it as they like |
| `d.toggle_detail(count)` | The same for a button or shortcut that opens and closes: a new `count` opens a closed detail and closes an open one, also halfway through a slide. The first count does nothing, nor does one that changes while another destination is shown, and a new `show_detail` in the same frame wins. On iPad and an open iPhone Duo the detail is always there: a hidden list comes over it, one that lies over it goes away, and beside each other both stay. On iPhone the detail is a page of its own, so nothing happens |
| `d.keep_detail()` | Leaves the Mac inspector to the person: closed at launch, its button always in the toolbar, and then open or closed as they left it, on every destination that keeps it. `d.show_detail` and `d.toggle_detail` still work. Without it the inspector opens each time its destination comes on screen, and with `d.reveal_detail(false)` it is hidden together with its button until the app asks for it. On iPad and an open iPhone Duo the detail is always beside the list |
| `d.detail_placeholder(text)` | What the Mac's inspector says in grey while nothing is selected, such as `"No Plant Selected"`. Call it in every `draw`: the pane then stays where it is when `d.detail` isn't called, and one with nothing in it says this too. Without it an empty `d.detail` says "No Selection" |
| `p.form_style(style)` / `d.form_style(style)` | How the forms of the page look, a `UiFormStyle`. `.Automatic` is compact in the Mac's inspector (rows of 24 points from edge to edge, labels in one column, small controls) and grouped anywhere else. `.Inspector` makes a page of the Mac as compact, `.Grouped` keeps the boxes in an inspector too, and `.Plain` leaves them out. Rows on iOS always stay as high as a finger needs. A detail has a style of its own |
| `m.submenu_option(submenu, label, checked, msg)` | Adjacent options with one `submenu` title form a child menu |
| `app.settings_window(title, w, h) { p => ... }` | Singleton native macOS `Cmd+,` Settings window; `w` x `h` is the page, below the title bar |
| `app.settings_panes(title, mut selected) { s => ... }` | The Settings window with more than one pane, each `s.pane(id, title, symbol, width, height) { p => ... }`. See [Settings and windows on the Mac](#settings-and-windows-on-the-mac) |
| `app.document(path, edited)` / `app.window_subtitle(text)` / `app.window_tabs(on)` / `app.toolbar_customizable(on)` | What a Mac window says about its file and page, windows as tabs of one window, and a toolbar that people can arrange. See [Settings and windows on the Mac](#settings-and-windows-on-the-mac) |

### Bars and banners of a page

All of these stay where they are while the page scrolls. Every one is on `p` and on `d`, for the destination's own page, and is there
for as long as `draw` calls it.

```blood
app.destination("mail", "Mail", "tray") { d =>
    d.scope_bar("filter", ["All", "Unread", "Flagged"], mut win.filter)
    if !online { d.banner("offline", .Offline, "You're offline", "Changes are sent when you're back.") }
    d.virtual_list("mail", win.shown.len()) { r => mail_row(mut r, data, win) }
    d.status_bar("${win.shown.len()} messages, ${data.unread} unread")
}
```

| Call | Purpose |
|---|---|
| `p.scope_bar(id, options, mut selected)` | Filters above the list, of which one is chosen; `selected` is its index (`u64`). They scroll sideways when more are there than fit. Tabs (`p.tabs`) change what a page is, a scope bar only says which part of its list to show |
| `p.scope_bar_ex(id, options, symbols, counts, mut selected)` | The same with an SF Symbol and a count for each. A list that is shorter leaves the options after its end without one, so `[]` is none at all |
| `p.scope_bar_multi(id, options, counts, mut mask)` | Any number of them on at once: bit `i` of `mask` (`u64`) is option `i`, up to 64 |
| `p.scope_bar_changed(id, options, selected) { i => .Filter(i) }` / `p.scope_bar_ex_changed(...)` / `p.scope_bar_multi_changed(...)` | The same without a binding: the new index or mask goes to `on` |
| `p.banner(id, kind, title, message)` | A quiet strip above the content, one for a page. The kind, a `UiBannerKind`, gives its symbol and color: `.Info`, `.Warning`, `.Error`, `.Offline` or `.Syncing`. `message` is a second, softer line and may be left out |
| `p.banner_ex(id, kind, title, message, action_label, action, dismiss)` | With a button and a close button, each `.Some(msg)` or `.None`. Closing only sends `dismiss`: your state then no longer declares the banner. An SF Symbol after that takes the place of the kind's |
| `p.banner_progress(id, title, fraction)` | With a thin bar, for work that doesn't stop anybody, such as an upload. `fraction` goes from 0 to 1; below 0 the amount isn't known and the system's spinner turns. `action_label`, `action` and `dismiss` can follow |
| `p.path_bar { b => ... }` | Where the page is, as a line of places: `b.crumb(id, label, symbol, msg)` for each from the outermost inwards, then `b.current(label)`, which isn't clicked. Without enough room the outermost are left out |
| `p.status_bar(text)` | A line of small text along the bottom: how many there are, how much room is left. The player bar stands above it. On iOS it is above the tab bar and makes room for the keyboard |
| `p.status_bar_ex(text) { s => ... }` | The same with `s.progress(fraction)`, and on the Mac also `s.action(id, label, symbol, msg)` for a small button and `s.zoom(id, label, mut val, min, max)` (or `s.zoom_changed`) for a small slider, such as for the size of a grid's tiles. On iOS such actions belong in the toolbar |

### Settings and windows on the Mac

```blood
app.settings_panes("Settings", mut win.pane) { s =>
    s.pane("general", "General", "gearshape", 500.0, 0.0) { p => draw_general(mut p, mut data) }
    s.pane("account", "Account", "person.crop.circle", 500.0, 320.0) { p => draw_account(mut p, mut data) }
}
```

- `app.settings_panes` opens with `Cmd+,` like `app.settings_window` and has a toolbar with an icon and a name for each pane, as Apple's
  own apps do. `selected` is the index (`u64`) of the open one; only its body runs. The window takes that pane's title and size: 500
  points wide with a `width` of 0, and as high as its form with a `height` of 0.
- The Settings window has a `Win` of its own, which goes when it is closed. To open it where it was, keep the index in `Data`:
  `let pane = data.pane` before the call, `mut pane` in it, and `data.pane = pane` after it.
- `app.document(path, edited)` names the file the window shows. Its icon stands beside the title, can be dragged, and lists its folders
  with a Cmd-click. `edited` puts a dot in the close button while something isn't saved.
- `app.window_subtitle(text)` is the line below the title on every page, in place of `p.subtitle` and `app.subtitle`.
- `app.window_tabs(true)` lets windows be tabs of one window, with New Tab in the File menu and AppKit's items in the Window menu.
  What `Cmd+N` opens is up to the person's System Settings.
- `app.toolbar_customizable(true)` lets people add, remove and move the toolbar's buttons, with Customize Toolbar… in the View menu.
  Each page keeps what they made of it, so give its buttons IDs that stay the same.

### Pins, folders and dragging in the sidebar

All of this is off until an app asks for it, and a sidebar without it looks and works as before.

```blood
app.sidebar_pinned(.Cards)                 // or .Section, a heading with rows
app.sidebar_nesting(true)                  // items can be dropped on each other
app.on_sidebar_move { id, target => .MoveList(id.clone(), target.clone()) }
app.sidebar_footer("new", "New List", "plus.circle", .NewList)

app.destination("today", "Today", "calendar") { d =>
    d.pinned(true)
    d.count(data.today)                    // the large number on a card, also when it is 0
    d.icon_tint(.Blue)
    d.draggable(false)                     // stays where it is
}
for i in 0..data.lists.len() {
    let id = data.lists[i].id.clone()
    app.destination(id, data.lists[i].name, "list.bullet") { d =>
        d.sidebar_section("My Lists")
        d.pinned(data.lists[i].pinned)
        d.parent(data.lists[i].folder)     // "" for none
        if data.lists[i].is_folder { d.folder(mut data.lists[i].open) }
    }
}
```

The order of the `app.destination` calls is the order in the sidebar, so a move is a change of your own list. `on_sidebar_move`
gives the id of the item that was dropped and one `SidebarDropTarget`:

| Target | Put the item |
|---|---|
| `.Before(id)` / `.After(id)` | Beside `id`, in the same folder as `id` and not pinned. `.After` comes only at the end of a group |
| `.Into(id)` | Into `id`. If that isn't a folder yet, make it one |
| `.Pin(n)` | Among the pinned items, with `n` of them before it |
| `.Unpin(n)` | Among the items that aren't pinned, with `n` of them before it, counting those in folders |

Take the item out of the list first and then look for its new place, as the indexes don't count it. The sidebar shows the
item where it was dropped at once; if the next frame has it elsewhere, it goes there. A drop where the item came from sends nothing.

- `d.folder(mut expanded)` follows the folder's triangle, and opens when an item is held over the closed folder.
- `d.accepts_nest(on)` decides for one destination what `app.sidebar_nesting` says for all.
- On an iPad, and an open iPhone Duo wide enough, the sidebar takes the place of the tab bar while the app uses pins, folders, dragging
  or the footer: from 700 points, or 1000 when a page has a detail beside it. In narrower windows and on an iPhone the
  destinations stay tabs.

## Collections & Rows (`Collection<Msg>`, `Row<Msg>`, `SelectionSet`)
| Call | Purpose |
|---|---|
| `p.virtual_list(id, count) { r => ... }` | Virtualised single-section list (100k+ rows, on iPhone each as tall as its text) |
| `p.collection(id, count) { c => ... }` | Full collection (sections, Mac table columns, sort, selection); `count` is the rows of all sections |
| `c.column(name, width, min_width)` | Declare macOS table column. The first one takes the width that is left over, like Name in the Finder, so put the text that needs it there. In a narrower pane each shrinks towards its `min_width`. A table by itself then scrolls sideways, and one on a page with other blocks shrinks further |
| `c.column_right(name, width, min_width)` | The same for numbers to compare: heading and cells end at the column's right edge, and digits have one width |
| `c.sort(mut col_name, mut asc)` | Bind sortable Mac table header column & direction |
| `natural_order(names, ascending)` / `natural_cmp(a, b)` | The order to show names in, as Finder sorts: `Track 2` before `Track 10`, `Élan` beside `elan` (Latin letters) |
| `c.with_selection(mut win.selected) { c => ... }` | Multi-select on Mac (`⌘A`, Shift, Cmd, and the arrow keys and typing as in `NSTableView`); split grey highlight on Duo/iPad (off on iPhone). Declare the rows inside it: `⌘A` and Shift-click then reach every row. They build all rows once; `c.id_at { i => id }` before `c.rows` (`c.section_id_at(count) { i => id }` per section) builds only their ids. With several lists or grids on a page, `⌘A`, the arrow keys and typing are for the one clicked last, at first for the first one that binds a selection |
| `c.id_at { i => ... }` / `c.section_id_at(n) { i => ... }` | Supply IDs in display order before building rows. BloodKit requests them for `scroll_to_id`, range selection, `⌘A` or a drag that needs offscreen rows. Without them it builds the rows to read their IDs |
| `c.on_reorder { from, to => ... }` | Lets the user drag rows; `ui_vec_move(mut v, from, to)` does the move. Before or after `c.rows`, with or without `c.id_at`. Selected rows of a section go together, those out of sight too, one message each. Omit while sorted/filtered |
| `c.on_reorder_many { sec, move idxs, slot => ... }` | The same with one message for each drop, so that one `fx.undo` takes it back: `.Moved(sec.clone(), move idxs, slot)`, then `ui_vec_move_many(mut v, idxs.view_of(), slot)`. Rows stay in their section; the blank under the last one is its end |
| `c.on_reorder_section { sec, from, to => ... }` / `c.reorder_edit_mode(on)` | `c.on_reorder` with the section's id / iOS edit-mode reorder grabbers (ignored on Mac) |
| `c.section(id, header, footer, count) { r => ... }` / `c.rows { r => ... }` | Sectioned or flat virtualised rows; only those near the screen are built, in every section (100k+ rows each). Footers are iOS only, and Mac tables draw no section headers |
| `r.id(id)` / `r.icon(sym, tint)` / `r.title(t)` / `r.subtitle(s)` / `r.value(v)` | Row identity, squircle symbol badge, text & trailing value |
| `r.title_lines(max)` / `r.subtitle_lines(max)` | How many lines the text may take, `0` for as many as it needs. On iPhone and iPad that is what every row does by itself, so there they only limit it; on the Mac, where a row stays on one line, they let it wrap, in body text as SwiftUI sets it. The row is as high as its text and picture. On the Mac call one of them on every row of such a list, for one look. Only rows near the screen are measured, so 100k+ of them stay quick, and what the user reads stays in place while the others get their height. Lists only, not Mac tables |
| `r.image(path_or_url, placeholder_sym)` / `r.image_ex(path_or_url, size_pt, radius_pt, placeholder_sym)` / `r.image_tex(...)` | Async thumbnail (local file or HTTP(S) URL, crisp scale-aware downsampling, 20 MB streaming cap & 512 MB disk cache) in both lists and Mac tables (preserves column 0 in VoiceOver). With 44 pt artwork the minimum row height is 52 pt on Mac and 74 pt on iPhone. Wrapped text can increase it. iOS measures rows near the screen individually when their heights differ. To reserve space for missing artwork, pass an empty path and the same size |
| `r.image_tinted(path, placeholder_symbol, tint)` | Load a thumbnail from a file or URL (`str`). The `UiTint` sets the placeholder background while the image is missing or loading. An empty symbol (`str`) defaults to `"photo"` |
| `r.badge(sym, tint)` / `r.chevron(show)` / `r.selected(on)` | Trailing SF Symbol badge (8+ pt gap; at accessibility text sizes on iOS it goes right before the value below the text), disclosure chevron, selection. In a list without `with_selection`, Up, Down and typing on a Mac send the `r.on_tap` of the row they go to, if it has `r.selected` |
| `r.cell(col_name, text)` | Set macOS table cell **by column name** (never positional) |
| `r.inline_button(label, sym, tint, msg)` | Inline row action pill (e.g. `"Water"`) |
| `r.swipe_trailing(title, sym, role, tint, msg)` / `r.swipe_leading(title, sym, tint, msg)` | **UIKit exact order** (first listed sits at edge & answers full swipe) + Mac right-click menu |
| `r.context_action(title, sym, role, msg)` | Additional context menu item for a long press on iOS or a right-click on Mac |
| `r.on_tap(msg)` / `r.on_double_tap(msg)` | Row tap / double-click action |
| `r.remote_image(url, w, h, thumbhash)` | Web picture with a ThumbHash preview until it loads (`thumbhash_decode`, `thumbhash_aspect`, `thumbhash_average`) |
| `r.zoom_source(id, radius)` + `p.zoom_from(id)` | iPhone zoom from a row into its pushed page |
| `r.depth(level)` / `r.children(expanded)` / `r.on_toggle(msg)` | A row's place in an outline. See [Outlines](#outlines) |
| `g.remote_image(url, thumbhash, placeholder_sym)` / `g.thumbhash(hash)` | A web picture for a tile of a grid, with its ThumbHash preview until it loads; it then fades in over that. Both texts after `url` may be left out. `g.thumbhash` gives the preview for a picture of `g.image` or `g.image_fit` |

### Outlines

`p.outline(id, count) { r => ... }` and `d.outline(...)` are lists whose rows form a tree, such as files in folders. `count` is how many
rows show: a row under a closed one isn't declared, and `ui_outline_visible` works out which are.

```blood
// ids, parents ("" at the top) and the open ones, as Vec<str>
let shown = bloodkit.ui_outline_visible(ids.view_of(), parents.view_of(), win.open.view_of())
p.outline("files", shown.len()) { r =>
    let f = data.file(shown[r.index])  // a function of your own, by ID
    r.id(f.id)
    r.title(f.name)
    r.selected(win.selected.contains(f.id))
    r.on_tap(.Pick(f.id.clone()))
    r.depth(f.depth)
    if f.is_folder { r.children(win.open.contains(f.id)); r.on_toggle(.Toggle(f.id.clone())) }
}
```

- `r.depth(level)` (`u32`) is 0 at the top. `r.children(expanded)` gives the row its arrow; leave it out where there can't be any.
- `r.on_toggle(msg)` comes from a click on the arrow, and on the Mac from Left and Right while the row is selected. Turn round in `on`
  what you give `r.children`. Call it after `r.id`.
- `p.outline_with_selection(id, count, mut win.selected) { r => ... }` binds a `SelectionSet` as `c.with_selection` does, in place of
  `r.selected` and `r.on_tap`. Its body can't read `win` while that is bound, so take what it needs before:
  `let open = win.open.clone()`.
- Rows under the same one keep the order they have in `ids`. One whose parent isn't in `ids` stands at the top.

### Jumping to a row by ID

These approximate timings cover the effect, planning and a headless Mac render for 100,000 rows.

**Fastest (about 10 µs).** Keep a `std.Map<str, u64>` from stable IDs to zero-based display indices.
Update it when the display order changes and look up the ID in `on`. This works for lists, Mac tables and grids.
Count rows across all sections, skipping headers.

```blood
if data.index_by_id.lookup(id) is .Some(i) {
    fx.scroll_to_row("tracks", i, .Center, true)
}
```

Use the index only if it stays valid through `draw` — if a queued filter or sort could shrink or reorder the list,
use `fx.scroll_to_id` with `c.id_at` so BloodKit resolves the ID against the final plan.

**Without a map (about 0.3–0.4 ms).** Call `fx.scroll_to_id("tracks", id, .Center, true)` in `on`.
In `draw`, give the collection the same IDs as the rows, in the same order. BloodKit scans the IDs and builds
only rows near the viewport.

```blood
p.collection("tracks", data.tracks.len()) { c =>
    c.id_at { i => data.tracks[i].id.clone() }
    c.rows { r =>
        r.id(data.tracks[r.index].id)
        r.title(data.tracks[r.index].title)
    }
}
```

**Short lists.** Use `virtual_list` with `fx.scroll_to_id`. Each jump builds every row once to find its ID,
even when the ID is missing.

## Form Controls (`Form<Msg>`, `Section<Msg>`, `CanvasScope`)
On iOS a form's text follows the user's text size, except in a segmented control, as in UIKit, and a chart's numbers grow to 16 pt. A label that has no room beside its control takes more lines, and at the accessibility sizes a value, date, stepper or slider goes below its label. Text drawn in `s.canvas` has the size you give it.

| Call | Purpose |
|---|---|
| `f.section(title) { s => ... }` / `f.section_ex(title, footer) { s => ... }` | Inset-grouped card (iOS) / grouped form box (Mac). A section without a title or footer that holds nothing but buttons or pictures has no box: they stand on the page itself. So leave the title out over a row of buttons |
| `f.plain(title) { s => ... }` / `f.plain_ex(title, footer) { s => ... }` | A section without a box, whatever it holds |
| `s.style(style)` | The same choice inside a section, a `UiSectionStyle`: `.Auto` as above, `.Grouped` with a box, `.Plain` without |
| `f.disclosure(id, title, mut expanded) { s => ... }` / `f.disclosure_ex(id, title, footer, mut expanded) { s => ... }` | A section that folds away under its title, such as "Advanced". The footer stays when it is folded, so it can say what is in there. The body runs either way and its fields keep what is typed in them: don't leave rows out of it when `expanded` is false |
| `s.disclosure(id, title, mut expanded) { s => ... }` | A row that folds the rows of its body, which start a little further in. They can hold another one |
| `s.text(t)` / `s.value(label, val)` / `s.paragraph(t)` / `s.loading(label)` | Wrapping static text, key/value row, wrapping paragraph (same behavior as `s.text`), spinner row |
| `s.photo_row(id, label, path, placeholder_sym, msg)` | Async-loaded thumbnail row, its picture cut to a square + tap action |
| `s.image(id, path_or_url, height, placeholder_sym)` / `s.image_ex(id, path_or_url, height, radius, fit, placeholder_sym, ax_label)` / `s.image_button(id, label, path_or_url, height, radius, placeholder_sym, msg)` | Full-width async image (crop-to-fill or `fit = true` letterbox, explicit VoiceOver label, or clickable image button) |
| `s.image_fit(id, path_or_url, size, radius, shadow, placeholder_sym, ax_label)` | Picture shown whole in the middle of its row, at most `size` points wide and high and smaller in a narrow pane. `radius` is SwiftUI's `.rect(cornerRadius:)`, `shadow` its `.shadow(radius: 8, y: 4)` |
| `s.bar_chart(id, labels, values, tint, height)` / `s.bar_chart_ex(id, labels, values, unit, tint, height)` | Bar chart drawn like Swift Charts'. Values below zero are drawn as zero. At least 40 points high |
| `s.link_row(id, label, value, sym, msg)` | Disclosure navigation row |
| `s.switch(id, label, mut on)` | Hosted `UISwitch` / `NSSwitch` |
| `s.picker(id, label, mut idx, options)` | Hosted `UIButton`+`UIMenu` / `NSPopUpButton` |
| `s.segmented(id, label, mut idx, options)` | Hosted `UISegmentedControl` / `NSSegmentedControl` |
| `s.date_picker(id, label, mut epoch_s)` / `s.time_picker(...)` | Hosted `UIDatePicker` / `NSDatePicker` |
| `s.color_picker(id, label, mut color)` | Hosted `UIColorWell` / `NSColorWell` |
| `s.stepper(id, label, mut val, min, max, step)` | Hosted `UIStepper` / `NSStepper` |
| `s.slider(id, label, mut val, min, max)` | Hosted `UISlider` / `NSSlider` |
| `s.text_field(id, label, mut text, placeholder)` / `s.text_field_secure(...)` | Hosted `UITextField` / `NSTextField` (IME safe) |
| `s.text_field_escapes(id, label, mut text, placeholder)` | A field that passes Escape on to the page, such as the one of a find bar. It runs the app's command on Escape (`app.shortcut("escape", 0u32, ...)`, also `shortcut_when_not_typing`), or else goes back a page |
| `s.text_field_submit(id, label, mut text, placeholder, move on_submit)` | Bind a single-line field (all four text arguments are `str`). Return updates the binding before sending `on_submit` (`Msg`). Read the submitted text from state in `on` |
| `s.text_area(id, label, mut text, height)` | Hosted `UITextView` / `NSTextView` |
| `s.button(id, label, msg)` / `s.destructive_button(id, label, msg)` | Standard / destructive action row: red on iOS; on the Mac a plain push button, as SwiftUI's |
| `s.prominent_button(id, label, sym, msg)` / `s.prominent_button_tinted(id, label, sym, tint, msg)` | Filled button as wide as the form (`UIButton` / `NSButton`). In an untitled section of its own it stands on the page without a box. Its ink reads on any tint. For an item's main action a `.Primary` toolbar button or `h.primary` in `p.header` is the first choice |
| `s.button_row { b => ... }` | Two to five buttons side by side, as an `HStack` of buttons in SwiftUI: `b.button(id, label, sym, role, msg)`, `b.icon(id, label, sym, role, msg)` for a symbol alone (`label` is its tooltip and VoiceOver name), `b.button_ex(id, label, sym, icon_only, role, tooltip, disabled, msg)`. `.Primary` is the filled one. On iPhone, buttons that don't fit side by side come closer first and then go on to a second line, whole; on Mac their texts are cut. Works in a page, an inspector, a sheet, a cover and Settings |
| `s.canvas(id, h, ax_label) { cv => cv.rect/cv.line/cv.circle/cv.text/mono_text/text_right/text_center/text_fit(...) }` | Custom Metal canvas slot inside a form, `cv.width` by `cv.height` points. Pictures, symbols, buttons and drags are in [Pages you draw yourself](#pages-you-draw-yourself). `cv.width` is the real width from the first frame on. To choose the height by it, keep it in `Win`: `draw` runs again before the frame is shown. `cv.text(text, x, y, size, weight, tint)` starts at `x`, `cv.text_right(text, right_x, y, ...)` ends at `right_x` and `cv.text_center(text, center_x, y, ...)` has its middle at `center_x`, both by the text's real width. `cv.text_fit(text, x, y, max_w, size, weight, tint)` cuts text wider than `max_w` with `...`, and draws nothing if even that has no room. `cv.mono_text` takes what `cv.text` takes and draws in SF Mono. In all of them `.Default` is the label color, `.Gray` the secondary label's and `.Accent` the app's tint. For all five, `y` is the top of a line box `size * 1.3` high, not the baseline or the middle. Right to left, BloodKit mirrors the whole canvas and its texts, so always draw it left to right |

| `s.field_error(id, message)` | Message under a field; `""` hides it. Build with `required`, `min_length`, `email` -> `FieldError`; read with `error_for(errors, id)`, `first_error`, `all_valid`. In `on`, `submit_or_show(mut fx, errors)` focuses and announces the first bad field (recipe `form-validation`) |
| `s.error(id, text)` | An error in red that belongs to no single field, such as a failed save. VoiceOver finds it with the Errors rotor |
| `s.banner(id, kind, title, message)` / `s.banner_ex(...)` / `s.banner_progress(...)` | The [banners of a page](#bars-and-banners-of-a-page) in a form, about what is around them. In a section of its own a banner has no box around it |
| `s.progress(id, label, fraction)` / `s.progress_ex(id, label, fraction, tint, show_percent)` | A bar with the percentage at its end. `fraction` goes from 0 to 1; below 0 the amount isn't known and the system's spinner turns in its place. A known amount costs no frames while it stays the same. Pass `false` for `show_percent` if the label says how much is done |
| `s.progress_ring(id, label, fraction, size, tint)` | The same as a ring with the percentage inside, 44 points wide without a `size`, which can be from 32 to 88 |
| `s.chips(id, label, options, mut mask)` / `s.chips_ex(id, label, options, symbols, counts, mut mask)` / `s.chips_changed(id, label, options, mask) { m => .Tags(m) }` | Tags that can each be on or off, in as many lines as they need. Bit `i` of `mask` (`u64`) is option `i`, up to 64. `""` leaves the label out. For one choice out of a few there is `s.segmented`, and `s.picker` for one out of many |
| `s.date_picker_calendar(id, label, mut epoch_s)` | A whole month, inline |
| `s.text_area_ex(id, label, mut text, h, options)` / `s.text_area_submit(...)` | `TextAreaOptions.new()` then `.with_return_sends`, `.with_return_key`, `.with_alternate_return`, `.with_font_size`, `.with_plain`, `.with_accepts_files`, `.with_docked` (Mac only, for an area over a list that should stay still on focus). They chain: `TextAreaOptions.new().with_plain(true).with_font_size(15.0)` |
| `TextAreaOptions` `.with_bare(on)` / `.with_escapes(on)` | No background and no find bar, for an area the page draws around; spell check, autocorrect and smart quotes stay, unlike with `.with_plain` / Escape as in `text_field_escapes` |
| `TextAreaOptions` `.with_secret(on)` / `.with_revealed(on)` | For a key or token of several lines: dots, the typed character for a second, and an eye button that shows the text in a monospaced font. While it is hidden it can't be copied, VoiceOver reads dots and other Mac apps don't get the keys. It is never kept as a draft. `with_revealed` shows or hides it from the app |
| `TextAreaOptions` `.with_lists(on)` + `s.on_list_key(id) { key => .Key(key.clone()) }` | While a list of names or commands is open over the area, `"up"`, `"down"`, `"return"`, `"tab"` and `"escape"` go to the page and the keyboard stays in the text. Shift+Return and Option+Return do what they always do |
| `s.on_typed(id) { caret => .Typed(caret) }` | After each edit of the field or area `id`, declared before it in the section: where the caret is (`i64`), in bytes of the text, so `text[0..caret]` stands before it. `-1` if it isn't known |
| `TextAreaOptions` `.with_marks(words)` | Shows these words (`Vec<str>`) in the accent colour where they stand by themselves: `"@ann"` is not in `"@anna"`. The text stays plain |
| `s.text_field_changed(id, label, value, placeholder) { t => .Renamed(t) }` / `s.text_area_changed(id, label, value, h) { t => ... }` / `s.text_area_ex_changed(id, label, value, h, options) { t => ... }` | The same fields without a binding: each edit sends the new text (`str`) to `on`, for text kept elsewhere, as in a `Db` |
| `s.markdown(id, body)` / `p.markdown(...)` | Markdown with headings, lists, quotes, tables, inline code and highlighted code blocks. Web, mail and phone links open when clicked, the text can be selected and copied, and a picture shows its description. Parsed again only when its text, width or look changes. See [Rich text](#rich-text) |
| `s.code(id, lang, source)` / `p.code(...)` | Source code in SF Mono on a card, highlighted for a name or file extension such as `"swift"` or `"py"`. Long lines wrap. `s.code_ex` adds its language and a Copy button |
| `s.diff(id, patch)` / `p.diff(...)` | A unified diff (`git diff`) on a card, with added lines on green and removed ones on red, up to `DIFF_DEFAULT_MAX_LINES` lines. `s.diff_ex` adds a header with the file and its counts |
| `p.stack(id, ax_label) { st => ... }` / `d.stack(...)` / `s.stack(...)` | Drawn cards: `st.hstack`, `st.vstack`, `st.grid(cols)`, `st.card`; `st.metric(label, value, caption)`, `st.split_row(label, value)`, `st.badge(text, tint)`, `st.text`, `st.spacer`, `st.divider`, `st.button(id, label, tint, msg)`. No height to keep; rows stack vertically from text scale 1.5 and mirror by themselves right to left. Tests tap `"stack_id/button_id"` |

### Rich text

`s.markdown`, `s.code` and `s.diff` draw text that behaves like the text of a native view. The same methods are on `Page` (`p.`),
where each block is a section of its own.

| Method | Use |
|---|---|
| `s.markdown_ex(id, body, options)` | `MarkdownOptions.new()` then `.with_streaming(on)`, `.with_copy_button(on)` for all of its Markdown, `.with_code_copy(on)` for the Copy button of each code block (on by default) |
| `s.markdown_links(id, body, options) { url => .OpenLink(url.clone()) }` | Every link goes to the app instead of the browser, whatever it begins with. Without it only `http`, `https`, `mailto` and `tel` links open; a click on any other does nothing |
| `s.code_ex(id, lang, source, options)` | `CodeOptions.new()` has a row with the language and a Copy button; `.with_copy_button(false)` leaves both out |
| `s.diff_ex(id, patch, options, mut expanded)` | A header with the file and `+3 -1`. A click on it sets `expanded`; while that is false only the header shows. `DiffOptions.new()` then `.with_path(path)`, `.with_copy_button(on)`, `.with_max_lines(n)`, `.with_collapsible(false)`, `.with_header(false)`. The counts are those of the whole patch, also past the last line shown |
| `p.rich_find(mut find)` / `sh.rich_find(...)` / `c.rich_find(...)` | Searches all rich text of the page, sheet or cover. Call it after the last block |

**Answers that stream in.** Pass `with_streaming(true)` until the last piece is there. A mark that isn't closed yet is drawn as if
it were, so `**bol` is bold from its first letter, and a lone `**` or the start of a link stays hidden until the rest arrives.

```blood
s.markdown_ex("answer", win.answer, MarkdownOptions.new().with_streaming(win.running).with_copy_button(!win.running))
```

**Selecting and copying.** A drag selects across all rich blocks of the page, sheet or cover, two clicks take a word and three a
paragraph or line, and Shift with a click extends the selection. Cmd+A, Cmd+C, Edit > Copy, the Services menu and the context
menu (Copy, Select All, and for a link Open Link and Copy Link) work without any code. On iOS a long press selects a word, goes
on as the finger moves, and opens the system's edit menu. The limits:

- iOS shows no handles for changing a selection afterwards: a new long press starts another one, and a tap ends it.
- The page doesn't scroll while a selection is dragged past its edge. Shift with a click after scrolling extends it on the Mac.
- On the Mac a drag that begins on a link doesn't select, as the link takes the click. On iOS a long press on a link selects.
- In a line that mixes right-to-left and left-to-right words, the highlight follows whole runs of one direction.

**Find.** Keep a `RichFind` in `Win` and bind its `query` to a field. Matches ignore case. All of them are marked, the active one
stronger, and the page scrolls to it when it is out of sight.

```blood
app.shortcut("g", bloodkit.MOD_CMD, "Find Next", .FindNext)
app.shortcut("g", bloodkit.MOD_CMD | bloodkit.MOD_SHIFT, "Find Previous", .FindPrevious)
app.page("chat", "Chat") { p =>
    p.search(mut win.find.query, "Find")
    for m in win.messages.view_of() { p.markdown(m.id, m.text) }
    p.rich_find(mut win.find)
    p.subtitle(win.find.status()) // "2 of 7"
}
// in `on`
.FindNext => win.find.next(),
.FindPrevious => win.find.prev(),
```

**Speed.** Each window keeps up to 1,500 layouts or 24 MB of them and lets go of the one used longest ago. A `draw` with 200
messages, none of them changed, takes 0.6 ms instead of 4 ms on an M1 Pro.

**Tests.** `rich_link_id(id, index)` and `rich_header_id(id)` name a link and a diff's header for `inp.clicked_id`.

### Conversations

`p.chat(id) { c => ... }` and `d.chat(...)` show a conversation, a log or an agent's work: a stream of things of any height that
stays at its end while text arrives, over a composer. Scrolling up ends that, and a button leads back to the end. Only what is
near the screen is drawn, and nothing at all while nothing changes.

```blood
app.page("talk", "Talk") { p =>
    p.chat("talk") { c =>
        for m in data.messages.view_of() {
            if m.mine { c.user(m.id, m.text) }
            else { c.message(m.id, .Assistant, m.text, ChatMessageOptions.new().with_streaming(!m.done).with_copy_button(m.done)) }
            c.context_action("Branch", "arrow.triangle.branch", .Plain, .Branch(m.id.clone()))
        }
        if data.busy { c.working("busy", "Thinking") }
        c.find(mut win.find, mut win.finding)
        c.composer("draft", .Send) { b =>
            b.text(mut win.draft, "Message")
            b.stop(data.busy, .Stop)
        }
    }
}
```

What is said, from top to bottom. Give each an id that stays the same while its text changes:

| Method | Use |
|---|---|
| `c.user(id, body)` | A message of the user's in a bubble at the trailing edge. Markdown whose single line breaks stay |
| `c.assistant(id, body)` | An answer in Markdown as wide as the column, with a Copy button under it and on its code |
| `c.message(id, role, body, options)` | Either of them (a `ChatRole`: `.User` or `.Assistant`) with `ChatMessageOptions.new()` then `.with_streaming(on)`, `.with_copy_button(on)`, `.with_code_copy(on)`, `.with_title(text)` for who it is from, `.with_badge(text, tint)` beside that, `.with_detail(text)` for a quiet line under it |
| `c.aside(id, body)` | A side remark or a train of thought in smaller, quieter letters |
| `c.error(id, text)` / `c.note(id, text)` | What went wrong, in red on a card, and what is worth knowing, on a grey one |
| `c.divider(id, text)` | A line across the conversation with words in its middle: a date, or `"Conversation summarized"` |
| `c.working(id, label)` | The moving grid of work under way |
| `c.step(id, title, options) { s => ... }` | A command, a changed file or another step: a row with `ChatStepOptions.new()` then `.with_symbol(name)`, `.with_detail(text)`, `.with_status(text, tint)`, `.with_running(on)`. `if s.expanded(mut open) { ... }` lets a click open it; inside are `s.markdown`, `s.code` and `s.diff` (also `_ex`) |
| `c.thumbnails(id, role) { t => t.picture(id, path, label, msg) }` / `c.picture(id, path, label, height, msg)` | Square pictures side by side, or one shown whole. The message can open them with `fx.show_pictures` |
| `c.action(id, title, symbol, msg)` | A small button under the last item, such as "Try Again" |
| `c.context_action(title, symbol, role, msg)` | A command in the menu of the last item: a right click on the Mac, a long press on iOS. On text it follows Copy |
| `c.on_link { url => msg }` | Hands the links of all messages before this call to the app |
| `c.empty_state(symbol, title, message)` | What stands in the middle while there are no messages |

Over the composer, each only while you call it:

| Method | Use |
|---|---|
| `c.find(mut find, mut shown)` | A bar that finds text in the items before this call, while `shown` is on: "3 of 12" or "No matches", Return and Down go on, Up goes back, Escape closes it. Set `shown` from a command on Cmd+F |
| `c.status(symbol, text)` / `c.status_action(symbol, text, title, msg)` | One line, such as "Reconnecting", or "Editing your message" with a Cancel button |
| `c.queued(id, text) { q => ... }` | A message that waits to be sent, with `q.edit(msg)`, `q.remove(msg)` and `q.send_now(msg)` |
| `c.prompt(id, question) { q => ... }` | A question to the user: `q.choice(id, title, msg)` or `q.choice_ex(id, title, detail, role, msg)` for each answer, `q.answer(id, mut text, placeholder, msg)` for one in words, `q.secret(...)` for one in dots, `q.detail(text)`, `q.dismiss(title, msg)` |

**The composer.** `c.composer(id, on_send) { b => ... }` grows with its text up to `b.max_lines(n)` (10), then scrolls by itself, and
stays above the keyboard. Return sends on the Mac and Shift+Return starts a line; on iOS Return starts a line. `b.return_sends(on)`
changes that. Clear the text in `on` once it is sent.

| Method | Use |
|---|---|
| `b.text(mut text, placeholder)` | What is being written |
| `b.attachment(id, name, symbol, on_remove)` / `b.attachment_picture(id, name, path, on_remove)` | A chip over the text. On the Mac `b.accepts_files(true)` sends dropped files to `app.on_file_drop` |
| `b.button(id, symbol, label, msg)`, `b.switch(id, label, mut on)`, `b.menu(id, symbol, label) { m => ... }` | The bottom row, in the order declared. The switch and the menu are native |
| `b.stop(busy, msg)` | A stop button beside Send while `busy` |
| `b.alternate(title, msg)` | A second way to send, such as "Queue": Option+Return on the Mac, Shift+Return on an iPad's keyboard, and the menu of the send button |
| `b.can_send(on)` | Whether there is something to send. Without it: a text that isn't blank, or an attachment |
| `b.marks([words])` | Words shown in the accent colour |

**Completions.** `c.on_typed { caret => msg }` tells the app where the caret is, in bytes, after each edit. Look at what stands before
it, and describe the rows that fit. While there are any, Up and Down move among them, Return and Tab pick, and Escape sends
`on_close`. Keep a `ChatCompletion` in `Win`, and call both after the composer:

```blood
c.on_typed { caret => .Typed(caret) }
c.completion("names") { l =>
    l.heading("People")
    for n in win.names.view_of() { l.item(n.id, n.name, n.role, "person", .Pick(n.id.clone())) }
    l.keys(mut win.choice) // after the rows
    l.on_close(.CloseNames)
}
```

**Good to know.**

- A chat fills its page and is the only block on it. `bk dev` says so when there is another.
- Selecting, copying and links are those of [rich text](#rich-text), also from one message into the next.
- A closed step is found by its row only. What it shows is found while it is open.
- `draw` describes all messages each time, and only those that changed are laid out again, as long as their layouts fit in the 1,500 a
  window keeps. Show the last ones of a longer conversation and a way to more, such as a `c.action` under a note at the top. What is
  read stays in its place when older ones come.
- With very large text in a narrow column the letters stop growing where a long word would no longer fit on a line.

**Tests.** `chat_part_id(id, part)` names what is clicked, for `inp.clicked_id`: `"send"`, `"stop"` and `"alternate"` of a composer,
`"remove"` of an attachment, `"edit"`, `"remove"` and `"send"` of a queued message, `"answer"` and `"dismiss"` of a prompt, `"status"`,
`"find"`, `"next"`, `"prev"`, `"close"` and `"jump"` of a chat. Steps, pictures, actions and answers to choose have their own ids.

### Pages you draw yourself

The built-in views are optional. `p.canvas`, `d.canvas` and `c.canvas` give a page or a cover to your own Metal drawing: a player, a
timeline, a board, an editor. The sidebar, toolbar, tabs, sheets and Back around it stay AppKit's and UIKit's.

```blood
app.destination("player", "Player", "play.circle") { d =>
    d.canvas("player", 0.0, "Now playing: ${song.title}") { cv =>
        let w = cv.width - 48.0
        cv.image(song.cover, 24.0, 24.0, 240.0, 240.0, 14.0)
        cv.text_fit(song.title, 24.0, 280.0, w, 22.0, 700u32, .Default)

        cv.rect(24.0, 340.0, w, 4.0, 2.0, .Gray)
        cv.circle(24.0 + w * win.at, 342.0, 7.0, .Accent)
        cv.drag_region("position", 24.0, 320.0, w, 44.0, "Position") { drag => .Scrub(drag) }

        cv.symbol("play.fill", 46.0, 400.0, 24.0, 600u32, .Default)
        cv.tap_region("play", 24.0, 378.0, 44.0, 44.0, "Play", .TogglePlay)
    }
}
```

With `height` 0 the canvas is as large as the page between its bars; on iPhone it ends above the home indicator. With a height above
0 it is as wide as the page and scrolls in a native scroll view. Lay out by `cv.width` and `cv.height`, which are right from the
first frame on, and give VoiceOver the gist in `ax_label`. The canvas is the only block of its page. `s.canvas` puts the same
drawing among the controls of a form.

| On any canvas | What it does |
|---|---|
| `cv.image(path, x, y, w, h, radius)` / `cv.image_fit(...)` | A picture from a file or an `http(s)://` address that fills its box, or is shown whole in it. It is decoded once, off the main thread, at the size it is shown. Until it is there, or if it is missing, a quiet box with a photo symbol stands in |
| `cv.symbol(name, cx, cy, size, weight, tint)` | An SF Symbol with its middle at `cx`, `cy`. `.Default` is the label color |
| `cv.tap_region(id, x, y, w, h, ax_label, msg)` | Makes that part a button: a click, a tap, VoiceOver, and Tab and Space on the Mac send `msg`, and the pointer is a hand over it. It draws nothing itself. Give a finger 44 by 44 points |
| `cv.drag_region(id, x, y, w, h, ax_label) { drag => .Scrub(drag) }` | Makes that part something to drag. It sends a message with a `CanvasDrag` for the press, each move and the end: `drag.x` and `drag.y` go from 0 to 1 in the region, and `drag.phase` (`CanvasDragPhase`) is `.Began`, `.Changed`, `.Ended` or `.Cancelled`. The drag goes on outside the region, where `drag.raw_x` and `drag.raw_y` go below 0 and above 1, and the page doesn't scroll under it |
| `cv.drag_region_ex(..., ax_label, options) { drag => ... }` | The same with `CanvasDragOptions.new().with_value(at, "1:24 of 3:50")`: VoiceOver reads the value, and VoiceOver and the Mac's arrow keys move on from `at` by a tenth |

- Shapes drawn after a picture lie over it, and text and symbols lie over both.
- A region that comes later lies over the ones before it, so buttons can stand on a board that is dragged.
- After every `.Began` comes one `.Ended`, or one `.Cancelled` when the system takes the touch away. Save or seek at `.Ended` if each step
  costs much, and put back at `.Cancelled` what the drag has changed.
- Draw content this way, not controls that AppKit and UIKit have: buttons of the page belong in its toolbar, and text is typed in
  native fields.
- `./bin/bk recipe show custom-canvas-view` is a whole player, for wide and narrow pages.

### Controls backed by worker state

Pass the current value and a message builder directly to the control. A changed value sends a message to `on`, where you can call `fx.work`. Keep the displayed value in sync while the worker catches up.

```blood
p.search_changed(win.query, "Search") { text => .Search(text.clone()) }
p.form { f =>
    f.section("Playback") { s =>
        s.switch_changed("auto", "Autoplay", data.auto) { v => .Autoplay(v) }
        s.picker_changed("output", "Output", data.output, outputs.view_of()) { i => .Output(i) }
        s.segmented_changed("mode", "Mode", data.mode, modes.view_of()) { i => .Mode(i) }
        s.picker_value_changed("skip", "Skip", data.seconds, labels.view_of(), seconds.view_of()) { v => .Skip(v) }
        s.stepper_changed("count", "Episodes", data.count, 1.0, 10.0, 1.0) { v => .Count(v) }
        s.slider_changed("speed", "Speed", data.speed, 0.5, 3.0) { v => .Speed(v) }
        s.slider_edit("seek", "Time", win.position, 0.0, data.duration) { v, done => .Seek(v, done) }
    }
}
```

`d.search_changed` also works on a destination. Search passes a borrowed `str`, switches pass `bool`, indexed choices pass `u64`, and steppers pass `f64`. The value picker matches the first equal value (`T: std.Eq`), displays the first option if unmatched, and ignores unpaired labels or values. Clone borrowed values when storing them in a message.

Sliders use continuous `f32` values in the supplied range. Edits within one frame can coalesce. Use `slider_edit` to preview changes and commit on mouse release or touch end (including cancellation). The last message has `done == true` even if the value hasn't moved. Keyboard and accessibility adjustments outside a drag each send `done == true`. Removing the slider from the UI mid-drag sends no final `done`.

A player in an inspector or on a page:

```blood
s.image_fit("art", data.art, 200.0, 12.0, true, "music.note", "Album art")
s.button_row { b =>
    b.icon("back", "Back 15 Seconds", "gobackward.15", .Plain, .Skip(-15.0))
    b.button("play", "Play", "play.fill", .Primary, .Play)
    b.button_ex("next", "Next", "forward.end.fill", true, .Plain, "Nothing left in the queue", data.queue.len() == 0u64, .Next)
}
```

## Sheets (`Sheet<Msg>`)
| Call | Purpose |
|---|---|
| `app.sheet(id, title) { sh => ... }` | Hosted `UISheetPresentationController` (iOS) / AppKit sheet on its window, as high as its form (Mac) |
| `sh.confirm(symbol, enabled, msg)` / `sh.cancel(msg)` | iOS: centered title, 44 pt glass close left, confirm tick right (grey when disabled). Mac: Cancel and confirm in the bottom right corner, Return confirms. Always give `sh.cancel`: without it the Mac shows no Cancel, and the close button on iOS does nothing |
| `sh.confirm_destructive(symbol, enabled, msg)` | `sh.confirm` for what can't be undone, such as Delete: the button is red |
| `sh.confirm_title(title)` | Mac confirm button title and iOS VoiceOver label for the tick (default `"Done"`). On Mac, long titles end in an ellipsis when space runs out. |
| `sh.dirty(has_changes, .AskDiscard)` | Native `"Discard Changes?"` guard on Cancel or the close button, swipe-down (iOS) or Escape (Mac) (`.AllowDismiss`, `.AskDiscard`, `.PreventDismiss`) |
| `sh.form { f => ... }` | Scrollable form body |
| `sh.detent_medium()` / `sh.detent_large()` / `sh.detent_fraction(0.3)` / `sh.detent_height(280.0)` / `sh.detent_fit()` | Heights an iOS sheet stops at: half, full, a fraction of the full height, points, or as high as its form. Up to four, lowest first. Numbered from 1 in the order declared. Ignored on Mac |
| `sh.detent_selected(mut id)` / `sh.on_detent { id => .Resized(id) }` | Bind the number (`u32`) of the height the sheet is at / a message when the user drags it to another |
| `sh.undimmed_through(id)` | Up to this height the page behind stays bright and can be used |
| `sh.discard(msg)` / `sh.on_dismiss_prevented(msg)` | Swipe or Escape closed it (no close button) / was refused by `.PreventDismiss` |

## Effects (`Effects<Msg>` in `on`)
| Call | Purpose |
|---|---|
| `fx.undo(undo_msg, redo_msg)` / `fx.undo_action(label, undo_msg, redo_msg)` / `fx.undo_last()` | Native undo step / the same with an Undo notice / run it from a button |
| `fx.text_replace(field, from, to, text)` | Put `text` in place of the bytes from `from` up to `to` (`u64`) of a text field or area, as if typed: Undo takes it back, the caret stands after it and the binding and `s.on_typed` hear of it. For taking a name from a list |
| `fx.undo_notice(title, action_label)` | A notice whose button undoes the latest step, for an edit that is on the Undo stack already, such as a `Db.tx`: `fx.undo_notice("Note deleted", "Undo")` |
| `fx.db_watch(reload_msg)` | Sends `reload_msg` when Undo or Redo changed rows of a database, so that `on` reads them again. Ask once, after `Db.open`. The app's own writes don't send it |
| `fx.announce(text)` / `fx.set_badge(count)` | VoiceOver announcement / app icon badge |
| `fx.copy_text(text)` | Puts text on the clipboard. An empty text leaves what is there |
| `fx.exclude_from_backup(path)` | Best effort on macOS and iOS. A relative name such as `"episode.json"` is a plain file or directory name inside the app's data directory, where `fx.save_data` writes. Only its final component is used, so don't pass a subpath. An absolute path is used as given, and the caller chooses what it points to. Rewriting a file with `fx.save_data` clears its exclusion. Reapply it after saving or exclude the parent directory. Missing paths, symbolic links and special files are ignored. No result message is sent |
| `fx.save_data(key, filename, text)` / `fx.load_data(key, filename)` | Save UTF-8 text atomically or read one snapshot. All arguments are `str`. Check `app.data_saved(key)` or `app.data_read(key)` in `draw` |
| `fx.save_json(filename, json)` / `fx.load_json(key, filename)` | Legacy atomic saves give no acknowledgement. Startup loads arrive before the first frame. `app.data_loaded(key)` uses lossy UTF-8 decoding and gives no reply for missing, empty or unreadable files |
| `fx.media_commands(mask)` | Claim the selected remote controls for this window with a `u32` mask of `MEDIA_CMD_*` flags. Use `bloodkit.MEDIA_CMD_ALL` for all controls or `0u32` to release them |
| `fx.media_commands_skip(mask, forward_s, backward_s)` | The same, with buttons that skip by seconds (`f64`, for example `30.0` and `15.0`). `0.0` leaves that button out. The lock screen shows them in place of next and previous, so leave `MEDIA_CMD_NEXT` and `MEDIA_CMD_PREV` out of the mask |
| `fx.audio_session(mode)` | iOS: activate the audio session as `.Playback`, `.SpokenAudio` or `.Ambient`, or give it up with `.Inactive`. For an app with its own audio engine. Does nothing on Mac |
| `fx.now_playing(title, artist, album, duration_s, elapsed_s, playing)` / `fx.clear_now_playing()` | Publish or clear system metadata. The first three arguments are `str`, both times are `f64` seconds and `playing` is `bool`. The app controls playback separately |
| `fx.now_playing_info(info)` | The same from a `bloodkit.NowPlayingInfo { title, playing, artist, album, duration_s, elapsed_s, rate, artwork }`. Only `title` and `playing` are required. `rate` is the playback speed (`f64`, `1.0` if left out) and `artwork` a file path, an `http(s)` address or `""` |
| `fx.defaults_set(key, val)` / `fx.defaults_get(key, def_key)` | `NSUserDefaults` preference persistence |
| `fx.undo(label, undo_msg, redo_msg)` | Real `NSUndoManager` (`Cmd+Z`, Edit `"Undo <label>"`, Shake-to-Undo) |
| `fx.notice("Removed", "Undo", .Undo)` | Show a native notice and announce it to VoiceOver. Only pressing the action sends the message. On iOS it moves into an open sheet or cover, where VoiceOver can reach it, and back when that closes, and it stays above the docked software keyboard. A new notice in the same window replaces it, and it expires after five seconds (15 seconds when VoiceOver is running). Headless tests can inspect `fx.cmds` and `fx.msgs`. |
| `fx.notice_with(message, options, action_label, action)` / `fx.dismiss_notice(key)` | A notice with a `bloodkit.NoticeOptions { key, symbol, duration_s, sticky, error, spinner }`, of which you name only what you need. `sticky` stays until its button is pressed, it is swiped away or `fx.dismiss_notice(key)` is called; `""` takes away all of them. One with the same `key` takes the place of the one before, and up to three with keys of their own are on screen together. The last two arguments, the button's title and `.Some(msg)`, may be left out |
| `fx.alert(title, msg)` / `fx.confirm(t, m, ok, msg)` / `fx.confirm_destructive(...)` | Native `UIAlertController` / `NSAlert` |
| `fx.prompt(key, title, msg, placeholder, initial, ok_label)` | Alert with a text field; the answer arrives in `app.prompt_done(key)` |
| `fx.net_get(key, url)` / `fx.net_get_cached(...)` / `fx.net_post_json(...)` / `fx.net_cancel(key)` | Keyed `NSURLSession` + persistent `NSURLCache` (cancels stale requests for same key) |
| `fx.haptic(kind)` / `fx.notify(title, body)` / `fx.set_tint_color(col)` | Taptic Engine, local notification, window tint. `app.tint` takes precedence. On Mac a native `.Primary` toolbar item uses `app.tint` or the system accent, independently of the window tint. |
| `fx.haptic_prepare(kind)` | Wakes the Taptic Engine for an `fx.haptic(kind)` that is about to come, such as at the start of a drag, so that it is felt without a delay. It sleeps again after a second or two. Nothing on the Mac |
| `fx.notify_request_permission()` / `fx.open_notification_settings()` | Ask to send notifications (scheduling one asks by itself) / open the app's page in System Settings or Settings. macOS takes a banner that nobody answered as a no and never asks again, so offer the second when `app.notify_permission_denied()` |
| `fx.notify_schedule_at(key, title, body, t)` / `fx.notify_schedule_daily(key, title, body, hour, minute)` / `fx.notify_cancel(key)` / `fx.notify_cancel_all()` | Local notifications that arrive when the app is closed too. The same `key` replaces the one before |
| `fx.notify_open(title, body, url, quiet)` / `fx.notify_schedule_open(id, title, body, url, after_secs, quiet)` | A notification that brings the app forward and sends `url` to `app.on_open_url` when pressed, now or in `after_secs` seconds. A newer one with the same `url` (or `id`) takes the place of the earlier one. `quiet` shows nothing while the app is active |
| `fx.notify_with_actions(title, body, url, quiet, actions)` / `fx.notify_schedule_with_actions(id, title, body, url, after_secs, quiet, actions)` | The same with buttons (`Vec<NotifyAction>`): `NotifyAction.button(title, url)` and `NotifyAction.reply(title, url, placeholder)`, with `.with_destructive(on)` and `.with_opens_app(on)`. Each sends its own URL to `app.on_open_url`, and `bloodkit.notify_reply(url)` gives the text of a reply |
| `fx.save_win_state(json)` | Save one snapshot per app for the first window on the next launch. The last ordinary window to save wins. Settings does not save or restore it |
| `fx.pick_photo(key)` / `fx.export_file(key, name, utf8)` | Pick a single image or write UTF-8 to a chosen location. On Mac, export uses a Save panel. On iOS, the user chooses the folder and the app supplies the filename |
| `fx.show_pictures(paths, index)` | Show image files (`Vec<str>`) one at a time over the window, or on the full screen of an iPhone or iPad, from `paths[index]` on. Arrow keys, and swipes on iOS, turn to the next |
| `fx.open_file(k, t)` / `fx.open_file_types(k, t, csv)` / `fx.open_files(k, t)` / `fx.open_folder(k, t)` / `fx.save_file(k, t, name)` | Use `app.file_opened`, `files_opened` or `file_saved` to get the chosen paths. `save_file` only supplies a path. The app writes the contents |
| `fx.after(key, delay_ms, msg)` / `fx.cancel_timer(key)` | Native 0 Hz idle cancellable GCD timers (window-scoped; setting the same key replaces/cancels prior timer) |
| `fx.post_wake(key, payload)` / `fx.post_wake_tag(tag, arg, payload)` | Post a wake to the window that handles the message, without `BkHost`. A thread calls `bk_post_user_message(window_handle, ...)` or `post_wake_window`; with handle 0 (`post_wake`) the key window gets it, or else the first |
| `fx.work(msg)` | Hand `msg` to the app's worker thread, whose `w.next()` gives it (see "A worker thread") |
| `fx.work_on(lane, msg)` | The same on a lane with a thread and a queue of its own: a request that stays open in `"stream"` never holds up `"uploads"` or `fx.work` |
| `fx.share_text(t)` / `fx.share_file(p)` / `fx.open_url(url)` | Native Share sheet, Safari / browser |
| `fx.open_settings()` / `fx.new_window()` / `fx.scroll_to_top(id)` / `fx.quit()` | Opening Settings, creating a window and quitting are Mac-only. On both platforms `scroll_to_top` takes the id of a list or grid, and among other blocks scrolls the page to it. On iOS it also takes a page's id, for the top of the page, and a second tap on the current tab goes there by itself |
| `fx.focus_field(id)` / `fx.unfocus()` | Put the keyboard in a text field, or take it out of the one that has it |
| `fx.scroll_to_row(list_id, index, at, animated)` / `fx.scroll_to_id(list_id, row_id, at, animated)` | Scrolls a list, table or grid to a row or tile, whether it was ever on screen or not; `index` counts through all sections. `at` is `.Nearest` (no further than it takes to see it), `.Top` or `.Center`. If several lists on screen have that id, it is the one in front: the page pushed last, and before the inspector the page. `scroll_to_id` scans the IDs from `c.id_at` or builds every row once. See [Jumping to a row by ID](#jumping-to-a-row-by-id) |
| `fx.follow_row(list_id, index, at)` | The same, animated, for a row that changes by itself, like the line being spoken. Does nothing once the user has scrolled away, until the next `scroll_to_row`, `scroll_to_id` or `scroll_to_top` |
| `fx.every(key, interval_ms, msg)` / `fx.every_s(key, seconds, msg)` / `fx.stop(key)` | Repeating timer of the app, e.g. a playback clock. One for each `key`, whichever window starts or stops it; it goes on when that window closes, so keep what a tick changes in the app's data. A tick that changes only `app.accessory` draws no Metal frame on the Mac |

**`fx.focus_field(id)`** works for a `text_field` or `text_area` on the page, sheet, inspector or Settings window in view, also when the field appears in the same update or the same `on` calls `fx.open_settings()`. If several places have the `id`, it means the one in front: the sheet, or else the page on screen, or else its inspector; `fx.open_settings()` in the same `on` puts Settings before them. The form scrolls to it. On the Mac the text of a single-line field is selected, as in SwiftUI; a text area keeps its caret, at first at the end. An id that is no text field in view, and the field that has the keyboard already, change nothing.

**`fx.unfocus()`** takes the caret out of any text field, the search field too, and closes the phone's keyboard. What an input method was still composing stays in the text. On the Mac the page's list has the arrow keys then. With `focus_field` in the same `on`, the last call counts.

**Keys on the Mac:** Tab and Shift+Tab go from the sidebar to the page's list, the fields of the page and then of the inspector, the search field, and round again, and with the system's Keyboard navigation on to every switch, button and other control too; in a sheet and in Settings from field to field. A text area takes Tab as a letter, and Control+Tab leaves it. Only one view has the keyboard, and one window at a time shows a caret, so don't draw a focus of your own. Letters typed in a list go to the next row whose `r.title`, or in a table any `r.cell`, begins with them; a shortcut of the app without Cmd, Control or Option comes first.

**Scrolling on the Mac:** an app does nothing for its controls to stay with the text. While a page, sheet or inspector scrolls, what BloodKit draws and the switches, buttons, sliders and fields that AppKit draws beside it are on screen in the same frame, at every scale and refresh rate and while the window changes size. A page without controls is on screen just as soon. Don't change the code of a page to make it look steadier, with controls drawn by hand for example: if text and controls ever come apart, `./scripts/test-mac-scroll-together.sh` shows by how much, and it is a fault of BloodKit's.

## Keyed storage results

For both storage APIs, relative paths keep only the filename under `Documents/` on iOS or `Application Support/<bundle-id>/` on Mac. Accessible absolute paths work too. For keyed reads and saves, `draw` sees the latest result for each key in this window's current pass. Use distinct keys if you need every result.

- `app.data_saved(key: str) -> Option<DataSaveResult>` reports `{ key: str, ok: bool, error: str }`. Mark edits saved only when `ok` is true.
- `app.data_read(key: str) -> Option<DataLoadResult>` reports `{ key: str, state: DataLoadState, text: str, error: str }`. `.None` means no reply this pass.

`DataLoadState` distinguishes `.Ok` (use `text`), `.Missing` (no file), `.Empty` (zero bytes) and `.Error` (inspect `error`). Test these states with `is_ok()`, `is_missing()`, `is_empty()` and `is_error()` on the result. The host rejects non-regular files such as FIFOs without blocking. It rejects regular files larger than `UINT32_MAX` bytes before allocating the snapshot. Malformed UTF-8 is an error. Keep the original file intact when reading or parsing fails.

## Native services and the iOS sandbox

To share C or Objective-C `extern service` sources between macOS and iOS with Blood 0.0.25, put `c_sources` and `c_flags` in `common: Link { ... }` in `package.blood`. List Mac frameworks separately in `macos: Link { frameworks: [...] }`.

Blood cannot embed frameworks in an iOS static archive. `bk` links them when it builds the app. Repeat `--framework NAME` for each Apple framework you need beyond the defaults in `scripts/build-ios.sh`. Repeat `--resource PATH` to copy extra files or folders into the root of the iOS `.app` alongside the executable.

- **Resolve paths at runtime.** Treat the app container path as new on every install or update. Persist only the path relative to Application Support, Documents or Caches. Ask `NSFileManager` for the current directory URL and append the saved path when opening the file. For nested paths, pass the resulting absolute path to BloodKit since its relative-path storage APIs keep only the filename.
- **Keep large downloads out of iCloud Backup.** Put replaceable media, models and other cached files in `Library/Caches/`. iOS can purge them. For downloads that must stay available offline, create a dedicated directory in Application Support and set `NSURLIsExcludedFromBackupKey` on that directory. Replacing an individual file can clear the flag on that file.
- **Look up bundled resources with `NSBundle`.** An iOS `.app` is flat. A file at `MyApp.app/Contents/Resources/model.bin` on macOS lives at `MyApp.app/model.bin` on iOS.

## Media commands and background audio

In `draw`, use `app.media_commands() -> Vec<MediaCommand>` or `app.on_media_command { cmd => .Media(cmd.clone()) }` with a `Media(bloodkit.MediaCommand)` case in `Msg`. The mapper emits one message per command in native order, including duplicates. Both APIs expose the same batch on the first draw only. Redraws before presentation do not replay it.

`MediaCommand` includes the transport commands `Play`, `Pause`, `TogglePlayPause`, `Next`, `Previous`, `Seek(f32)` (position in seconds), `SkipForward(f32)` and `SkipBackward(f32)` (seconds to skip).

On iOS, windows that own an `AudioPlayer` receive `InterruptionBegan`, `InterruptionEnded(bool)` and `RouteUnplugged`. Opening a player installs the audio session observers. Calling `fx.media_commands(mask)` alone does not install them. The host sends them `InterruptionEnded(true)` when iOS sets `shouldResume` and no end event otherwise.

### Your own audio engine

An app that plays through `AudioQueue` or `AVAudioEngine` instead of `AudioPlayer` activates the audio session before each start of the engine, also when it resumes. The thread that starts the engine calls `bloodkit.audio_session_set(mode) -> bool`, and starts it only after `true`. Prefer a worker: the call waits for iOS, which can take long, and in `on` the app stands still until it answers. An app that starts the engine in `on` all the same declares it as `on(...) needs { bloodkit.BkHost }`. Don't use `fx.audio_session(mode)` there: like all effects it runs after `on` has returned, and it doesn't wait for iOS, so the engine would start before the session is active. It suits changes that no engine start in the same `on` depends on, such as `.Inactive` after the engine has stopped.

| `AudioSessionMode` | Use |
|---|---|
| `.Playback` | Music. Plays with the mute switch on, stops other apps and uses the long-form AirPlay route |
| `.SpokenAudio` | Podcasts and audiobooks. As `.Playback`, but spoken prompts such as navigation interrupt it instead of talking over it |
| `.Ambient` | Sounds that mix with other apps and obey the mute switch. No background playback |
| `.Inactive` | Give the sound back, so that an interrupted app can go on. Stop your engine first: iOS can refuse while it runs, and then the session stays yours until you ask again |

Until `.Inactive`, `app.on_media_command` receives `InterruptionBegan`, `InterruptionEnded(bool)` (here also with `false`, when the app should stay paused), `RouteUnplugged` and `SessionLost`.

A refusal, for example during a call, and a lost session reach the app in two ways:

| | How the app hears of it |
|---|---|
| `audio_session_set(mode)` is refused | It returns `false` at once. No `SessionLost` follows |
| `fx.audio_session(mode)` is refused | `SessionLost` arrives as a `MediaCommand` |
| `.Inactive` is refused | `audio_session_set(.Inactive)` returns `false`. `fx.audio_session(.Inactive)` tells the app nothing, and sends no `SessionLost`: the session is still yours. Call `audio_session_set` if you need the answer |
| iOS restarts its media services later | `SessionLost` arrives as a `MediaCommand`, whichever call activated the session |

If an activation is refused or the session is lost, show the app as paused, and build the engine again at the next Play rather than at once. A `false` can also mean that the media services restarted just then.

Show the app as playing only once the engine has started. In this example each start has a number, and `on` ignores the answer to a start that a Pause, an interruption or a newer Play has overtaken.

```blood
pub enum Msg {
    Media(bloodkit.MediaCommand),
    StartEngine(u64), PauseEngine, LoseEngine, SeekBy(f32), // to the worker
    EngineStarted(u64), EngineRefused(u64),                 // its answers
}

// In draw: app.on_media_command { cmd => .Media(cmd.clone()) }

pub fn work(w: bloodkit.Worker<Msg>) needs { bloodkit.Wake, bloodkit.BkHost } {
    let engine = Engine.new() // yours. `start` returns whether it runs, `rebuild` makes a new queue at the same position
    let lost = false
    while w.next() is .Some(m) {
        match m {
            .StartEngine(id) => {
                let active = bloodkit.audio_session_set(.SpokenAudio)
                if active && lost {
                    engine.rebuild()
                    lost = false
                }
                if active && engine.start() {
                    w.send(.EngineStarted(id))
                } else {
                    lost = true
                    w.send(.EngineRefused(id))
                }
            }
            .PauseEngine => engine.pause(),
            .LoseEngine => {
                engine.stop()
                lost = true
            }
            .SeekBy(seconds) => engine.seek_by(seconds),
            _ => (),
        }
    }
}

priv fn show_playing(data: Data, mut fx: bloodkit.Effects<Msg>) {
    fx.now_playing_info(bloodkit.NowPlayingInfo {
        title: data.title.clone(), artist: data.show.clone(), playing: data.playing,
        duration_s: data.duration, elapsed_s: data.elapsed, rate: 1.5, artwork: data.cover_path.clone(),
    })
}

priv fn play(mut data: Data, mut fx: bloodkit.Effects<Msg>) {
    data.start_id += 1u64
    data.starting = true // `playing` waits for EngineStarted
    data.resume_after_interruption = false
    fx.work(.StartEngine(data.start_id))
    fx.media_commands_skip(bloodkit.MEDIA_CMD_PLAY | bloodkit.MEDIA_CMD_PAUSE, 30.0, 15.0)
}

priv fn pause(mut data: Data, mut fx: bloodkit.Effects<Msg>) {
    data.start_id += 1u64 // an answer that is still on its way no longer counts
    data.starting = false
    data.playing = false
    data.resume_after_interruption = false
    fx.work(.PauseEngine)
    show_playing(data, mut fx) // `playing: false`, or the lock screen goes on counting at 1.5x
}

// In on
.EngineStarted(id) => if id == data.start_id {
    data.starting = false
    data.playing = true
    show_playing(data, mut fx)
},
.EngineRefused(id) => if id == data.start_id { pause(mut data, mut fx) },
.Media(cmd) => match cmd {
    .Play => play(mut data, mut fx),
    .Pause | .RouteUnplugged => pause(mut data, mut fx),
    .SessionLost => {
        pause(mut data, mut fx)
        fx.work(.LoseEngine) // the next StartEngine builds it again
    }
    .InterruptionBegan => {
        let was_playing = data.playing || data.starting
        pause(mut data, mut fx)
        data.resume_after_interruption = was_playing
    }
    .InterruptionEnded(should_resume) => {
        // Not for someone who had paused, or whose headphones came out meanwhile
        if should_resume && data.resume_after_interruption { play(mut data, mut fx) }
        data.resume_after_interruption = false
    }
    .SkipForward(seconds) => fx.work(.SeekBy(seconds)),
    .SkipBackward(seconds) => fx.work(.SeekBy(-seconds)),
    _ => (),
},
```

Media commands reach the worker through `fx.work`, as above, also in the background with `--background-audio`. Calls from several threads take turns, and `.Inactive` wins over an activation that began before it, which then returns `false`. An `AudioPlayer` in the same app uses the mode chosen here.

The picture of `fx.now_playing_info` loads in the background, is made at most 1024 pixels wide and high, and joins the text when it is there. It is kept while `artwork` stays the same, so update the position as often as you like. A web address must give at most 20 MiB and can redirect only to another web address. A file that is missing is tried again at the next call, a web address that fails only after `artwork` changes.

Blood Tunes (`examples/player`) simulates playback of its built-in library without an audio session. **Open Audio File…** loads a local file into an `AudioPlayer` and leaves it paused. The example declares `on(...) needs { bloodkit.BkHost }` to call the audio API. On iOS, pressing Play calls `audio_play`, which activates the audio session with `AVAudioSessionCategoryPlayback`. Pass `--background-audio` to keep playing while the screen is locked.

On Mac, the last window to call `fx.media_commands(mask)` with a nonzero mask owns the remote controls. Closing it clears the mask. Playback ownership can transfer to another window, but that window must call `fx.media_commands(mask)` again to reclaim remote input, for example when the user presses Play. With no replacement window, the player detaches.

For background playback, add `--background-audio` to `./bin/bk build ios`, `./bin/bk run ios` or `./bin/bk dev ios`. Background audio ticks run `draw`, `on` and effects without rendering a Metal frame. The first foreground frame shows the updated state.

## Typed lists and ids

`impl bloodkit.Identifiable for Item { fn id(x: Item) -> str { "item_${x.id}" } }` lets `p.list` set each row's id and bind
selection:

```blood
p.list("items", data.items.clone(), mut win.picked) { r => r.title(data.items[r.index].name) }
```

`Id<Item> { raw: 7u64 }.key()` keeps ids of different types apart. `Selection<Item>` (`new`, `contains`, `set_single`,
`toggle`, `clear`, `len`, `is_empty`, `raw`) wraps `SelectionSet` (`ids`, `single()`, `first()`, `select_all`, `select_range`, `contains`). `Draft<T>` holds `clean`
and `edit` copies: `dirty()`, `commit()`, `revert()`.

## Local data, rich text, and motion

| Type | Use |
|---|---|
| `Db` | SQLite: `Db.open(path, migrations, tables, .Normal)`, `db.query`, `db.tx(label, stmts, "")`, `db.tx_no_undo`, `db.exec`, `db.table_rev`, `db.poll`, `db.pragma_text`, `db.is_ready`, `db.close`. Statements: `DbStmt.new(sql).arg(..)`. Bind with `DbArg.int/.real/.text/.blob/.null`; read `DbValue.as_i64/.as_str`. `db.rev()` counts every change of the database, `db.table_rev(table)` those of one table. Calls need `BkDbHost`; `Db.for_test()` is closed (recipe `sqlite-store`) |
| `Db` undo | `db.tx` puts its step on the app's own Undo, so `Cmd+Z`, the Edit menu, shake and `fx.undo_last()` take it back: see `fx.db_watch` and `fx.undo_notice`. For a history of your own: `db.can_undo()`, `db.can_redo()`, `db.undo_label()`, `db.redo_label()`, `db.undo()`, `db.redo()`, `db.undo_history()`, `db.clear_undo()`. Edits with the same third argument within half a second join into one step; `db.tx_at` takes the time, for tests of that |
| `UiUndoStore` | Undo for databases: `push`, `push_db`, `undo`, `redo`, `can_undo`, `can_redo`, `undo_label`, `redo_label`, `undo_len`, `redo_len`, `barrier`, `touch`, `clear`, `reset`, `changeset_len`, `changeset_tables` |
| `Derived<K, V>` | Cached value: `ensure(key) { k => ... }`, then read `val`; `invalidate` |
| `MdDoc`, `DiffDoc` | `md_parse(src, streaming)`, `md_layout(doc, width, UiTextSizing.body(), measure)`; `diff_parse`, `diff_layout`. To show Markdown, code or a diff use `s.markdown`, `s.code` and `s.diff`. For a layout of your own, walk `lines`/`spans` in `s.canvas` (recipe `rich-text`) |
| `HlLexer`, `HlDoc`, `HlFind` | Highlighting: `HlDoc.open(lx, text, lang)`, `line_count`, `line_range`; `HlFind` searches it |
| `UiRichBlock`, `UiRichSelection` | A selection through several blocks of text, for a view that draws its own: `press`, `drag`, `release`, `select_all`, `clear`, `range`, `copy_text`. `BkHost.canvas_selection(handle, bytes)` tells AppKit what is selected, for Edit > Copy and the Services menu |
| `UiTextLayout`, `UiSel`, `UiTextViewport` | Laid-out text and selection: `press`, `drag`, `release`, `select_all`, `copy_text`, `rects`, `lo`, `hi`; `from_local`, `to_local` |
| `Spring1D` | `Spring1D.apple(x, response, damping)` or a measured `ios_*` preset; respect `motion_resolve(reduce_motion, kind)` |
| `LiveSpring` | A spring whose place depends on the time alone, for motion that can turn round at any moment: `LiveSpring.new(at, response, damping)`, `retarget(to, now_s)`, `release(to, velocity, now_s)` for what a finger let go, `sample(now_s)` for where it is, `snap(to)`, `set_params(response, damping, now_s)`. It keeps its place and speed when it is sent elsewhere, and while `active` is false nothing needs another frame. Set `reduce_motion` to be there at once. Use points or percent: it has arrived within `tolerance()`, 0.05 and a two-thousandth of its way |
| `project(velocity, rate)` | How far something travels that is let go at `velocity` units per second, at UIKit's `rate` of 0.998 for a page or 0.99 for what stops sooner. Add it to where the finger let go to choose where to land |

## Testing and low-level helpers

`UiTestHarness` drives `draw`/`on` in the VM and `UiChaosSession.inject` with `UiScene.fold` injects faults: see
[TESTING.md](TESTING.md). Also public: `Effects.with_clock`, `plan_snapshot`, `plan_snapshot_json`, `plan_diff`,
`plan_diff_json`, `ui_chaos_inject`, `ui_chaos_no_regression`, `UiSim.deliver`, `fnv1a_u32`, `ui_host_measure_style`,
`ctx_add_text_centered_style`, `ctx_add_wrapped_text_style_clamped`, `ios_project_velocity_normal`. For a table or swipe
row you draw through `RenderContext`: `TableColumn` (`new`, `right`, `center`, and `fixed`, `flex` with their `fixed_*` and
`flex_*` alignments) and `SwipeAction` (`new`, `destructive`). `ctx_add_frosted_glass(mut ctx, layer, rect, radius, tint, blur,
saturation)` is a plain blur in points under a tint, for a wide bar or panel of your own over text, where Liquid Glass looks
smudged. `UiClock.fixed(now_s, tz_offset_s)` is a clock that stands still, for tests; `UiClock.of(now_s, zone, text)` builds
one from the zone changes and words the host reads.

**Mouse in tests.** `h.hover(id)`, `h.right_click(id)` and `h.click(id)` point at the center of a control or row, such as
`"plants::plant_1"`, and return the id that was hit, or `""` on a miss. `h.right_click` asks the app for the menu of what it
hit and `h.click` presses it, so a covered control gives a different id; `h.tap(id)` skips the hit test. `h.hovered_id` holds
the last hover. To test an exact rendered frame, pass its `ctx.hit_regions` as the second argument.
`h.drag("position", Point.new(0.1, 0.5), Point.new(0.8, 0.5))` drags on a `cv.drag_region`, between places in it from 0 to 1. It sends
the press, a step halfway, one at the end and the release, each in a frame of its own.

| Name | Use |
|---|---|
| `HitRegion.wants_hover` | Set it on a static text region that should get hover and right clicks. Left clicks still go to the row under it. `has_menu` implies it |
| `AUDIT_UNREACHABLE_MENU` | The audit rule `"unreachable-menu"`: a right click at the center of a region with a context menu lands somewhere else, for example on a control over it. Check for it with `report.has(...)` |
| `TextAreaOptions.docked` / `.with_docked(on)` | Mac: a text area over a list, such as a composer, stays outside the list's scroll view, and focusing it leaves the list where it is |
| `NTF_DOCKED` | The same for a `NativeTextField` you sync yourself: add it to `flags` |

**Driving the real app.** While `bk dev` runs, `./bin/bk a11y` lists what is on screen and `./bin/bk act` works it by ref, by ID, or
by a label that only one control has. On the Mac that includes the native sidebar (`today`, `work`, `nav/pinned`) and toolbar
(your button IDs, `toggle_sidebar`, `toggle_inspector`, and `<tabs id>/<tab>` for `p.tabs`), `click` and `drag` are real mouse events, and
`--record OUT.png` shows each frame that the action changed. `./bin/bk look mac --record` does the same for the start of the app,
without `bk dev`. What people have typed comes back after each save, except in password and secret fields. See
[TESTING.md](TESTING.md#drive-a-running-app).

```sh
./bin/bk act click "Today"                               # a ref, an ID, or a label that only one control has
./bin/bk act drag Travel Scheduled --before
./bin/bk act --record out.png click "Toggle Inspector"
./bin/bk look mac --record --act 'click "Toggle Inspector"'
```

**BloodKit's own gallery.** In a clone of BloodKit, `./bin/bk preview <scene>` takes one picture of one component in under two seconds,
without a simulator: `header`, `controls`, `inspector`, `chat`, `sheet` and nine others (`--list`), with `--dark`, `--ios`, `--large-text`
or `--all`, and `--baseline DIR` to find what changed. For an app of your own use `bk look`.

**Scenes.** `bk look --scene NAME` sets `BK_LOOK_SCENE`. To show the same data each time without a server, let the one function that
makes your URL return a `file:` URL in a scene: `./bin/bk recipe show scene-fixtures`. `fx.net_get` reads it like any other answer.

## Capability Matrix

| Declarative | Escape hatch | Not built in |
|---|---|---|
| Lists, Mac tables, grids, forms, sheets, menus, search, tabs, sidebar, inspector, pickers, photo picking, file panels, notifications, networking, audio playback controls | `p.canvas`, `s.canvas` and `bar_chart` (your own pages, drawing, other charts); [Low-level API](LOW_LEVEL_API.md) (Metal passes, video, raw events); your own `extern service`; a Swift `.appex` (widgets, App Intents, Live Activities) | Web view, PDF view, map view, live camera view, video control, rich-text editor. Use `fx.open_url` or say it is missing |

## Background and foreground

```blood
app.on_background(.Pause)     // stop heavy work, save
app.on_foreground(.Resume)    // refresh
```

| | `on_background` | `on_foreground` |
|---|---|---|
| iOS | The app enters the background (Home, another app, screen locked) | It is about to come back |
| Mac | The app is hidden (`Cmd+H`) | It is shown again |

- Losing focus sends nothing: a call or Control Center on iOS, or another app in front, a minimized or a covered window on Mac.
- On iOS, `on` gets the background message before the app can be suspended, with or without background audio. Nothing is drawn. Keep it short: `fx.save_data` finishes in time, but a network request may not. Use `fx.work(msg)` to tell a worker thread to stop.
- On iOS, `on` gets the foreground message before the first frame back is shown. On both, it comes only after a background message, so not at launch; use `app.on_startup` there.
- If the app leaves and comes back more than once before a frame, `on` gets one message for each change, in the order they happened.
- Each window gets its own message, Settings included. For work on shared `Data`, make the message safe to handle more than once.
- `app.inputs.in_background` tells whether the app is in the background now. It stays true in every draw from the background event to the foreground event. `entered_background` and `entered_foreground` are true only in the frame of the change.
- In a unit test, set `inp.entered_background = true` or `inp.entered_foreground = true` on `UiFrameInputs.empty()`. With both set, `inp.in_background` tells which came last, and `inp.lifecycle_changes` how many there were if more than two.

## Pictures whose file comes later
Give the path right away, wherever a picture can go (row, grid, form, hero, player bar, sidebar), and write the file when you have it: the picture appears by itself a tenth of a second or so after its last byte. The same goes for a file that is replaced or written over; until the new picture is there the old one stays, also when the file is deleted. Nothing polls, and a picture that never changes costs nothing after it has loaded. (Of more than 64 to 256 pictures at a time, the oldest are noticed when their file is replaced, but not when it is written over in place. So write to another name and rename.) Web addresses are not watched.

## A worker thread
For audio, sync or anything else that must not wait for the window. Write `work`, and the build scripts start it on a thread of its own when the app opens, on the Mac and the iPhone:

```blood
pub enum Msg { Refresh(str), Loaded(str), Failed }

pub fn work(w: bloodkit.Worker<Msg>) needs { bloodkit.Wake, std.sys.Fs } {
    while w.next() is .Some(m) {                    // sleeps until `fx.work(...)`; .None: the app is quitting
        match m {
            .Refresh(path) => {
                let text = std.sys.Fs.read_text(path) ?? ""
                w.send(if text.len() > 0u64 { .Loaded(text) } else { .Failed })
            }
            _ => ()
        }
    }
}
// In on:   .Refresh(p) => fx.work(.Refresh(p))     and `.Loaded(text)` arrives in `on` like any other message
```

- `fx.work(msg)` has one worker, which does one job after another. `fx.work_on("stream", msg)` hands the job to a **lane**: another run of `work`, with a thread and a queue of its own. A request that stays open in `"stream"` holds up only the jobs behind it in that lane, never `"uploads"` or `fx.work`. In `work`, `w.lane()` is the lane's name, `""` for `fx.work`. A lane starts with its first job and stays until the app quits, so use a few fixed names.
- `w.send(msg)` works from any task. Each sender’s messages keep their order. On Mac, messages arrive during menu tracking, window drags and while hidden. When iOS allows the app to run in the background, it can handle messages without drawing to the screen. `w.poll()` takes a waiting job without sleeping.
- Every function that sends says `needs { bloodkit.Wake }`. `Msg` is one enum for both ways, and holds only plain values (`str`, numbers, `Vec`, structs).
- `package.blood` needs `"bk_app_work"` in `symbols` (new apps have it), and for tasks and the clock also `caps: [.Env, .Fs, .Stdio, .Clock, .Scheduler]`. The generator checks the worker symbol and the compiler checks the capabilities.
- Whatever else `work` needs (`std.sys.*`, `std.tasks.Tasks`, an `extern service` of yours) is provided for it. If a service needs setup, supply the provider yourself and declare the thread entry. Replace `my.Player.Live` below with your provider.

```blood
@export("bk_app_work")
pub fn bk_app_work(worker_box: u64) {
    provide { bloodkit.Wake, std.sys.Host, std.tasks.PoolTasks, my.Player.Live } {
        bloodkit.work_body<Msg>(worker_box, { w => work(w) })
    }
}
```

- On Quit (`Cmd+Q`, `fx.quit()`) `w.next()` gives `.None`, and the app waits up to two seconds for `work` to return in every lane. When the Dock, a logout or iOS ends the app there is no such moment, so save as you go.
- On the Mac, the first ordinary window to collect a reply runs `on` for it. Settings can handle a reply itself when it is the only window left. Keep shared results in `Data` and include an identifier in `Msg` for window-specific work. On iPhone and iPad, apps use a single scene.

## The app's settings (`bk.json`)

`bk.json`, next to `workspace.blood`, says what the app is called and what its bundle needs. `bk dev`, `run`, `look`, `build` and `archive` read it.

```json
{
  "app": "field_notes",
  "name": "Field Notes",
  "bundle_id": "com.example.fieldnotes",
  "accent": "8B3DFF",
  "icon": "assets/App.icon",
  "ios": {
    "background_audio": true,
    "frameworks": ["MediaPlayer"],
    "resources": ["assets/words.bin"]
  }
}
```

| Setting | Where | Meaning |
|---|---|---|
| `app`, `name`, `bundle_id` | anywhere | The folder of the app's package, its name and its bundle ID. All three are needed |
| `accent` | anywhere | `RRGGBB`, or `RRGGBB,DARK_RRGGBB` |
| `icon`, `display_name` | top or `ios` | A PNG or a layered `.icon`, and the name under the icon. Only iOS builds use them |
| `background_audio` | `ios` | `true` declares the audio background mode |
| `frameworks`, `resources` | `ios` | More Apple frameworks to link, and files or folders to put next to the program |
| `entitlements` | `ios` | A property list to sign with |
| `copyright`, `credits` | `mac` | Two texts for the About panel |
| `platforms` | top | `["macos"]`, `["ios"]` or both, as without it: what `bk check`, `bk verify` and `bk upgrade` look at. A Mac-only app needs no iOS SDK for them |

- `ios` and `mac` win over the settings at the top, so one workspace can have a different app for each.
- Options win over `bk.json`. `--framework` and `--resource` add to its lists. `--app` with another app, or `--entry`, starts without its settings.
- `./bin/bk new <Name> <bundle-id> <dir> --accent RRGGBB[,DARK_RRGGBB] --background-audio` writes `accent` and `background_audio` for you.
- Paths are relative to `bk.json`. `app` has to be in the workspace; the others can lead out of it. A missing file, an unknown setting or a wrong type stops the build.
- An app without `bk.json` takes its settings from `scripts/run-mac.sh` and `scripts/run-ios.sh`. With one, those scripts are not read.

**Upgrading BloodKit:** `./bin/bk upgrade --from ../bloodkit` merges a newer BloodKit into the app's copy, runs `bk check`, and takes everything back if that fails. Where you and BloodKit changed the same lines, it stops with `<<<<<<< local` and `>>>>>>> upstream` in those files. Edit them, then run `./bin/bk upgrade --continue`; later upgrades go on merging those files. `./bin/bk upgrade --abort` brings back every file as it was. `--keep-local PATH` keeps your version now and later, and `--take-upstream PATH` takes BloodKit's where they conflict.

**Trying a BloodKit change:** `./bin/bk dev ios --bloodkit ../bloodkit` builds the app with the BloodKit clone in that folder. `run`, `look`, `build` and `audit` take it too, `archive` refuses it. The build happens in a copy under `build/`, so `package.blood` and `package.lock` stay as they are.

**BloodKit from Git:** such an app has no `bin/bk` and no `scripts/`. Run the `bk` of a clone from inside the app: `../bloodkit/bin/bk dev ios`. It builds with the revision in `package.lock`.

## Examples

### One selection across a split view and a compact screen

Keep a Mac selection and a `bloodkit.NavPath.new()` in `Win`. On iOS, read the selection from the bound path after calling `app.nav_path`. Back clears it, and folding with a plant selected keeps that plant open. The helper `find_plant(data, id)` looks up the stable ID that both presentations use.

```blood
// In draw
app.active_destination(mut win.tab)
app.nav_path(mut win.path)
let compact = app.is_compact()
let ios = app.is_ios()
let selected = if ios { win.path.top_id() } else { win.selected_id.clone() }
let clock = app.clock()
let names = Vec.from_fn(data.plants.len(), { i => data.plants[i].name.clone() })
let order = bloodkit.natural_order(names.view_of(), win.asc)
app.destination("plants", "Plants", "leaf.fill") { d =>
    d.keep_detail()
    d.virtual_list("plants", order.len()) { r =>
        let q = data.plants[order[r.index]]
        r.id(q.id)
        r.image(q.photo, "leaf.fill")
        r.title(q.name)
        r.value(clock.relative_day(q.due))
        r.selected(q.id == selected)
        r.on_tap(.PickPlant(q.id.clone(), q.name.clone(), ios))
    }
    if find_plant(data, selected) is .Some(plant) {
        d.detail(plant.id.clone(), plant.name.clone()) { p => show_plant(mut p, plant) }
        if compact && !win.path.is_empty() {
            d.pushed_page(plant.id.clone(), plant.name.clone()) { p => show_plant(mut p, plant) }
        }
    }
}
```

```blood
// In on, handle PickPlant(str, str, bool)
.PickPlant(id, name, ios) => {
    if ios {
        win.path.pop_to_root()
        win.path.push(id, name)
    } else { win.selected_id = id.clone() }
},
```

```blood
// Shared by both presentations. The plant has matching lists of week labels and watering counts.
fn show_plant(mut p: bloodkit.Page<Msg>, plant: Plant) {
    p.hero_image(plant.photo, 200.0, "leaf.fill")
    p.form { f =>
        f.section("Waterings per Week") { s =>
            s.bar_chart_ex("weeks", plant.weeks.view_of(), plant.counts.view_of(), "waterings", .Accent, 180.0)
        }
        f.section("Picture") { s => s.image("pic", plant.photo, 160.0, "photo") }
        f.section("Level") { s =>
            s.canvas("level", 24.0, "Water level") { cv => cv.rect(0.0, 0.0, cv.width * 0.4, cv.height, 6.0, .Blue) }
        }
    }
    p.toolbar_button("water", "Water Now", "drop", .Primary, .Water)
}
```

When the path alone says what is open, on the Mac too, `d.pages` declares all levels at once. `move id` is needed, as in
`c.on_reorder_many`:

```blood
app.nav_path(mut win.path)
app.destination("music", "Music", "music.note") { d =>
    // Tiles, or rows beside an album
    d.adaptive_collection("albums", data.albums.len(), 150.0) { i =>
        let a = data.albums[i.index]
        i.id(a.id)
        i.title(a.name)
        i.subtitle(a.artist)
        i.image(a.cover, "music.note")
        i.on_tap(.Open(a.id.clone(), a.name.clone()))      // on: pop_to_root(), then push(id, name)
    }
    d.pages(win.path) { p, move id =>
        if find_album(data, id) is .Some(a) { show_album(mut p, a) } else { show_track(mut p, data, id) }
    }
}
```

**Beside a detail pane, use list rows or `adaptive_collection`, not a `grid`.** The list column of an open iPhone Duo or an
iPad is about 320 points wide, which leaves room for one or two cramped tiles.

### Messages, scrolling and effects

`draw` can run several times for one frame: again after a message or an edit changed the state, and again once widths are
known. Two calls send a message to `on` from `draw`, and they differ in which of these runs count:

- **`app.emit(msg)` is for a message that follows from the state**, as `if data.loading { app.emit(.Load) }`. BloodKit handles
  it on the first pass and on each further input or load pass, so it can arrive several times in one frame.
  **Keep its condition true until `on` clears it.** If the condition only becomes true in a later run, the next
  frame's first run sends the message. If `draw` clears the condition itself, a message of a later run is lost.
- **`app.emit_once(key, msg)` is for a message that `draw` may send only once**, as `if win.just_opened { win.just_opened = false;
  app.emit_once("opened", .Opened) }`. It is handled whichever run sends it, at most once in a frame for each `key`. The first
  message with a key counts, so give different messages different keys.
  Once per frame, not once ever. If the condition stays true, it is sent again in the next frame.

Messages are handled in the order they were sent, both kinds together, and a later run's after an earlier one's. A message of
`emit_once` that comes when the frame has no run left to show its effect is the first of the next frame, and none is lost. If
`draw` sends messages for ever because `on` never changes their condition, BloodKit stops asking for new frames after about a
second.

```blood
// In draw, bind the tab before declaring the two destinations. Initialize win.tab to "transcript".
app.active_destination(mut win.tab)
if app.win_state_loaded() is .Some(json) { app.emit(.Restore(json)) }
app.on_startup(.Load(app.launch_arg_value("-data") ?? "plants.json"))
if app.data_loaded("plants") is .Some(json) { app.emit(.Loaded(json)) }
if app.prompt_done("rename") is .Some(name) { app.emit(.Renamed(name)) }
if app.notify_permission_changed() is .Some(ok) { app.emit(.CanNotify(ok)) }

// A transcript that follows playback until the user scrolls away
let away = app.scrolled_away("lines")
app.destination("transcript", "Transcript", "text.quote") { d =>
    if away { d.toolbar_button("now", "Back to Now", "arrow.down.to.line", .Plain, .BackToNow) }
    d.virtual_list("lines", data.lines.len()) { r =>
        r.id("line${r.index}")
        r.title(data.lines[r.index].text)
        r.title_lines(0u32)                                             // as high as its text on the Mac too
        r.selected(r.index == data.line)
        r.on_tap(.Seek(r.index))
    }
}

// Pull to refresh, and Cmd+R on the Mac
if app.net_done("feed") is .Some(r) { app.emit(.FeedLoaded(r)) }  // Clear data.loading on success and on error.
app.menu("View") { m => m.item("Reload", "r", bloodkit.MOD_CMD, !data.loading, .Reload) }  // on: data.loading = true; fx.net_get("feed", url)
app.destination("feed", "Feed", "list.bullet") { d =>
    d.refreshable(data.loading, .Reload)
    d.virtual_list("feed", data.lines.len()) { r => r.title(data.lines[r.index].text) }
}
```

```blood
// In the corresponding arms of on
fx.load_json("plants", path)
fx.follow_row("lines", data.line, .Center)                              // .Tick: another line is spoken
fx.scroll_to_row("lines", data.line, .Center, true)                     // .BackToNow
fx.save_win_state(std.json.encode(Kept { tab: win.tab.clone() }))
fx.prompt("rename", "Rename Plant", "", "Name", old_name, "Rename")
fx.notify_schedule_at("fern", "Water the fern", "It's due today", fx.now() + 3600.0)
fx.notify_schedule_daily("morning", "Good Morning", "Look at the plants", 8i32, 30i32)
```

```blood
// Buttons on a notification. In draw: app.on_open_url { url => .Url(url.clone()) }
fx.notify_with_actions("Run finished", "3 tests failed", "demo://run/7", true, [
    bloodkit.NotifyAction.button("Run Again", "demo://run/7/again"),
    bloodkit.NotifyAction.reply("Reply", "demo://run/7/reply", "Message"),
])
// In on, for .Url(url): a reply comes with its text
if bloodkit.notify_reply(url) is .Some(text) { send(text) }
```

```blood
// An inspector with tabs, and a button that opens and closes it. In draw:
d.toolbar_button("info", "Info", "sidebar.right", .Plain, .ToggleInfo)
d.toggle_detail(win.info_toggles)                                      // on: .ToggleInfo => win.info_toggles = win.info_toggles + 1u64
d.detail("details", "Details") { p =>
    p.tabs("tab", ["info.circle", "folder"], ["Info", "Files"], mut win.tab)
    p.form { f => f.section("") { s => if win.tab == 0u64 { s.text(win.about) } else { s.text(win.files) } } }
}
```

```blood
// Completing "@an" while the keyboard stays in the text. In draw:
let options = bloodkit.TextAreaOptions.new().with_lists(win.names.len() > 0u64).with_marks(["@ann", "@ben"])
s.text_area_ex("note", "Note", mut win.note, 90.0, options)
s.on_typed("note") { caret => .Typed(caret) }                          // on: win.names = the names that fit win.note[0..caret]
s.on_list_key("note") { key => .Key(key.clone()) }
// In on, for .Key("return"): `at` is where the "@" stands
fx.text_replace("note", at, win.caret, "@ann ")
```

```blood
// In a test, use a fixed clock in US English, one hour east of UTC
let app = bloodkit.App.for_test_at<Msg>(1767225600.0, 3600i64)
assert(app.relative_day(app.now() + 86400.0) == "Tomorrow")
```
