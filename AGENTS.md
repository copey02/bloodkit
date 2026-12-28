# BloodKit Guide

> **AppKit and UIKit own behavior and structure. BloodKit's Metal renderer owns content (list rows, forms, glass) and
> schedules frames.** Always use native controls and shells through the declarative API — never hand-draw bars, scroll
> views, switches, text fields, sheets, or alerts.

Write state, `draw`, and `on` in Blood. Add `work` if the app needs a background worker thread. BloodKit generates the
platform entry points and pauses the display link at rest.

Start UI work with `./bin/bk dev mac` or `./bin/bk dev ios`. Show the user screenshots of the main screens before polishing individual screens.

## Documentation map

- **[docs/API.md](docs/API.md)** — Full declarative API reference (`App`, `Destination`, `Page`, `Collection`, `Row`,
  `Form`, `Section`, `Sheet`, `Effects`, keyed storage, media commands, worker threads, and examples).
- **[docs/LOW_LEVEL_API.md](docs/LOW_LEVEL_API.md)** — `RenderContext`, custom Metal passes, audio/video playback, and
  raw native events.
- **`docs/TESTING.md`** — Repository-level AppKit and UIKit test harnesses (only in the BloodKit repository).
- Look up exact Blood signatures anytime with `blood map bloodkit --docs` or `blood show bloodkit.<symbol> --sig`.

---

## 1. Setup & CLI (`./bin/bk`)

Use the Blood compiler version pinned in `workspace.blood`. The repository and every generated app include their own
`./bin/bk`.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"

# Create a new standalone app from the BloodKit repo
./bin/bk new MyApp com.example.myapp ../my-app
cd ../my-app

# Run from the app root
./bin/bk doctor               # Check Blood, Xcode, SDKs, simulators, and signing
./bin/bk version              # Show compiler and vendored BloodKit revision
./bin/bk test                 # Type-check and run unit tests
./bin/bk check                # Also check native code for all 3 SDKs and verify shaders
./bin/bk dev mac              # Rebuild and relaunch macOS app on every save
./bin/bk dev ios              # Rebuild and relaunch on a booted iOS simulator on every save
./bin/bk look ios             # One PNG of the app in light, dark and the largest text (iPhone, and Duo if installed)
./bin/bk build mac            # Release macOS bundle (use `build ios` / `build ios --device` for iOS)
./bin/bk archive ios --version 1.0 --build 1 --icon AppIcon.png  # Device release as .xcarchive, offline, with a dSYM
./bin/bk run mac              # Build and launch macOS app (use `run ios [--udid UDID]` for iOS)
```

**Notes:**
- **One build at a time per workspace.** Overlapping `blood build` calls can fail with `source was superseded by a newer owner`. `bk dev` builds into a private copy under `build/.dev/`.
- **Simulator selection:** without `--udid`, `run ios` prefers a booted ordinary iPhone, then any other booted simulator, or boots an available iPhone. Use `./bin/bk doctor` to list simulator UDIDs.
- **Look at the result:** `bk look ios` writes `build/look/contact-sheet.png` (or `--out FILE.png`) and restores the
  simulator's appearance and text size. `--scene NAME` starts the app with `BK_LOOK_SCENE=NAME`, so it can open that
  screen without a tap. Other options: `--udid`, `--duo-udid`, `--release`. Read the scene in `init_win()`, or in
  `init_data()` for sample data, and let unit tests call a plain `new_win()`:
  ```blood
  pub fn init_win() -> Win needs { std.sys.Env } {
      let win = new_win()
      if std.sys.Env.var("BK_LOOK_SCENE") is .Some(scene) && scene == "settings" { win.tab = "settings" }
      win
  }
  ```
  iOS entry points provide the environment only to `init_data()` and `init_win()`, in release builds too; `draw` and `on`
  don't have it, and a worker gets only what its own `needs` names.
- **App naming & options:** quote names with spaces (`./bin/bk new "Field Notes" com.example.notes ../notes`). The app's settings are in `bk.json`, which every `bk` command reads (`docs/API.md` lists them). Options win over it. Pass `--accent RRGGBB[,DARK_RRGGBB]` for an asset-catalog accent, and `--background-audio` for iOS background audio playback. iOS builds also take `--framework NAME` (another Apple framework to link), `--resource PATH` (a file or folder for the bundle) and `--icon FILE`, a PNG or a layered `.icon` from Icon Composer. The first two can repeat.
- **Trying a BloodKit change in an app:** run `bk dev`, `run`, `look` or `build` with `--bloodkit DIR`, the folder of a BloodKit clone. It builds a private copy and never changes the app's `package.blood` or `package.lock`. `bk dev` then reloads on saves in the clone too. An app that takes BloodKit from Git has no `bin/bk`: run the one of a clone from inside the app. Archives need that clone clean and at the revision in the app's `package.lock`; other commands warn.
- **Smaller releases:** `--small` on `build`, `run` or `archive ios` uses `--opt z --lto full` for Blood code (not with `--dev`). It disables loop unrolling, so hot numeric loops that index small stack arrays (e.g. 4-element SIMD accumulators) can regress heavily. Write them as scalar variables and measure.
- **Dev reload state:** `bk dev` preserves window frame, sidebar/inspector state, scroll positions, and bound `active_destination`, `nav_path`, `p.search`, `c.sort`, and `c.with_selection`. Use `fx.save_win_state` for extra `Win` state, `--reset-state` to clear it, or `BK_DEV_WARN=0` to silence dev ID warnings.
- **Native services:** In `package.blood`, use `common: Link` for shared C or Objective-C `extern service` sources and `macos: Link` for Mac frameworks. On iOS, use `--framework NAME` and `--resource PATH` for extra frameworks and bundle resources. See [iOS paths, backups and bundle resources](docs/API.md#native-services-and-the-ios-sandbox).
- **Offline vendoring:** generated apps use `vendor/bloodkit` with real `.Path` directories inside the workspace (no symlinks or `../`).

---

## 2. App shape (`draw` + `on`)

A generated app lives under `<pkg>/src/`:
1. **`state.blood`** — `Data` (shared across all macOS windows), `Win` (per-window selection, search, `NavPath`, active tab, open sheet draft), `Msg`, `init_data()`, `init_win()`, `on(mut data, mut win, move msg, mut fx)`, and unit tests. On iOS/iPadOS, apps run in a single scene.
2. **`draw.blood`** — `draw(mut data, mut win, mut app)` describing destinations, lists/tables/grids, forms, detail/inspector pages, Settings, and sheets from state.

```blood
namespace rows100k

pub struct Data { pub count: u64 }
pub struct Win { pub selected: bloodkit.SelectionSet }
pub enum Msg { Pick(str) }

pub fn init_data() -> Data { Data { count: 100000u64 } }
pub fn init_win() -> Win { Win { selected: bloodkit.SelectionSet.new() } }

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("100,000 Rows")
    app.page("rows", "100,000 Rows") { p =>
        p.virtual_list("rows", data.count) { r =>
            let n = r.index + 1u64
            let id = "row_${n}"
            r.id(id)
            r.title("Row #${n}")
            r.subtitle("Native Apple scroll, Metal pixels")
            r.value("${n}")
            r.selected(win.selected.contains(id))
            r.on_tap(.Pick(id))
        }
    }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Pick(id) => win.selected.set_single(id),
    }
}
```

### Runtime behavior
- **Bindings update immediately:** `mut` bindings (text fields, switches, pickers, sliders, etc.) update state and re-run `draw` before presentation, preserving IME marked text.
- **Adaptive layout:** one `draw` adapts across Mac (split view, sidebar, toolbar, menus, optional inspector), iPhone (tabs, navigation stack, search, swipe actions, sheets), and iPad / open iPhone Duo (side-by-side split detail).
- **Lists beside a detail:** `d.pages(win.path) { p, move id => ... }` puts the first level beside the list where there is room and pushes the others. Beside a detail pane, use list rows or `d.adaptive_collection` (tiles when wide, rows with a small picture when narrow), never a `grid`.
- **Virtual lists:** rows are measured lazily near the viewport. On iOS, titles, subtitles, and stacked long values wrap by default; on Mac, text stays single-line unless wrapping is enabled, and long values truncate while keeping up to half the width for title and subtitle.
- **Worker threads:** optionally define `pub fn work(w: bloodkit.Worker<Msg>)` beside `draw` and `on` (see [docs/API.md](docs/API.md#a-worker-thread)).

---

## 3. Blood language & BloodKit rules

- **No `as` casts:** use `.to_f32()`, `.to_f64()`, `.to_i32()`, `.to_i64()`, `.to_u32()`, `.to_u64()`.
- **Explicit `mut` at call sites:** `foo(mut x)` is required for `mut` parameters (method receivers are automatic: `sel.clear()`). Locals are mutable by default.
- **Second-class closures:** pass `{ x => ... }` directly as a call argument; do not store closures in `let` bindings or forward closure parameters into another `@inline` function.
- **Owned strings:** call `.clone()` when storing a borrowed `str` in a struct or `Vec`.
- **Dates & numbers:** use `app.format_date`, `app.relative_day`, `app.format_number`, `app.format_currency`, and `app.format_currency_code` (also on `fx` and `app.clock()`) instead of hand-formatting calendars or currency.
- **Control IDs are scoped to their container:** keep IDs unique within each page, pushed level, inspector, sheet, cover, Settings window, or toolbar (`./bin/bk dev` warns in the terminal about duplicate or changing IDs). In unit tests using `UiFrameInputs.empty()`, pass bare IDs (`inp.clicked_id = "water"`).
- **Dark-mode tint:** a dark `app.tint` makes buttons unreadable in dark mode — pick a lighter shade when `!app.is_light_mode()`.
- **Keep `draw` idempotent:** `draw` can run more than once in a frame (e.g. when a `mut` binding changes or a responsive canvas measures its width). Use `app.emit(msg)` for what follows from the state, and keep its condition true until `on` clears it. If `draw` clears the condition itself, use `app.emit_once(key, msg)`, which counts from any pass, once a frame (see [docs/API.md](docs/API.md#messages-scrolling-and-effects)).

---

## 4. Platform capabilities

| Capability | Status |
|---|---|
| Navigation, Tabs, Split View, Toolbar, Search, Sheets, Popovers, Alerts | **Native** (UIKit / AppKit) |
| Scroll Views, 100k+ Virtual Lists, Swipe Rows & Animated Delete | Native scroll/swipe with Metal-rendered rows |
| TextField, TextEditor, Switch, Slider, Segmented, Picker, Stepper, DatePicker, ColorPicker | **Native** (UIKit / AppKit, IME & VoiceOver) |
| Undo / Redo, Multi-window Mac, Settings (`Cmd+,`), Networking, Notifications | **Native** (`NSUndoManager`, `NSURLSession`, `UNUserNotificationCenter`) |
| Drag-to-reorder, Timers (`fx.after`/`fx.every`), Open/Save panels, Background wakes | **Native** (AppKit/UIKit drag, GCD timers, native panels) |
| Charts & Custom Drawing | `s.bar_chart` and `s.canvas(id, h, ax_label)` |
| Widgets, App Intents, Live Activities | Requires a thin Swift `.appex` sharing App Group data |
