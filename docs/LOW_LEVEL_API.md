# BloodKit Low-Level Host API Reference

Most BloodKit apps should use the declarative `draw` + `on` layer documented in [API.md](API.md) (see [AGENTS.md](../AGENTS.md) for setup and rules).
Use this low-level reference only when you need direct control over `RenderContext`, custom multi-surface Metal passes, audio/video playback, or raw `Event` polling.

---

## 1. Platform Entrypoints & Frame Loops

### macOS (`AppKit` + Metal)

See [low.blood](https://github.com/copey02/bloodkit/blob/main/scripts/scroll-together/low.blood) for a complete Mac app that handles scroll events and redraws native controls as the page moves.

1. Create a window via `AppController.create(WindowConfig.standard("Title", 1100.0, 700.0))` (or multi-window `AppHost` + `app_host_new_window` + `app_host_open_settings`) and install menus with `menu_bar_begin` .. `menu_bar_install`.
2. Enable a real `NSSplitViewController` via `SplitChromeState.hosted(app.win, sidebar_w, inspector_w)` (use `0.0` for no inspector).
3. Run the event loop with **`app_run`** / **`app_run_multi`** and export **`@export("bk_macos_live_tick")`** calling **`app_live_tick`** / **`app_live_tick_multi`** so AppKit redraws in lockstep during live window resize, open menus, and split-view slides:
   ```blood
   @export("bk_macos_live_tick")
   pub fn bk_macos_live_tick(app_handle: u64, win_handle: u64) {
       provide { bloodkit.BkHost } {
           bloodkit.app_live_tick<AppState>(app_handle, win_handle, { st, app, evs =>
               tick_mac(mut st, mut app, evs)
           })
       }
   }
   ```
4. Frame order: `ctx_begin_frame` -> `mac_toolbar_begin`..`end` -> `mac_sidebar_list_begin`..`end` -> `mac_scroll_region` / `mac_scroll_region_2d` -> visible rows & hosted controls -> `mac_inspector_begin`..`end` -> `ctx_present(mut ctx, .None)`.

### iPhone, iPhone Duo & iPadOS (`UIKit` + Metal)
Export the three C ABI hooks (`symbols: ["bk_ios_app_*"]` in `package.blood`):
- `@export("bk_ios_app_open") pub fn bk_ios_app_open(win_handle: u64) -> u64`
- `@export("bk_ios_app_tick") pub fn bk_ios_app_tick(app_handle: u64, win_handle: u64, now_s: f64) -> u32` — return `IOS_REQ_WANTS_FRAME` only while animating (`0u32` drops `CADisplayLink` to 0 Hz).
- `@export("bk_ios_app_close") pub fn bk_ios_app_close(app_handle: u64)`

For background playback, pass `--background-audio` to `bk build ios`, `bk run ios` or `bk dev ios`. This sets `UIBackgroundModes = ["audio"]` in Info.plist. During a background audio tick, `uint32_t bk_window_in_background_tick(uint64_t handle)` returns 1 for that window even when `bk_window_is_suspended(handle)` returns 0. Drain events and apply state changes, then return `0u32` before beginning a Metal frame if either flag is set. The declarative loop runs `draw`, `on` and effects this way. UIKit can call back across batches to drain pending commands.

An app that calls another Apple framework itself links it with `--framework MediaPlayer`. `--resource data/words.bin` puts a file or a folder in the bundle, next to the program: `std.sys.Process.self_path()` says where that is. Both can repeat. A symbolic link goes in as what it points to. The build stops if two names would be the same file on an iPhone, or if one belongs to the bundle itself, like `Info.plist`.

**Multi-surface frame order on iOS:**
1. Sync native navigation chrome:
   - **Compact / iPhone / closed Duo:** `HostedBarsBuilder` + `ios_hosted_bars_sync`. Draw each nav level inside `if ios_page_begin(mut ctx, level) { ...; ios_page_end(mut ctx) }`.
   - **Regular / open Duo / iPadOS:** `IOSSplitBuilder` + `ios_split_sync` (and keep `HostedBarsBuilder` tabs active around it — never call `ios_hosted_bars_disable` to hide tabs while split is active). Draw columns inside `if ios_split_page_begin(mut ctx, col, level) { ...; ios_split_page_end(mut ctx) }`. Name what the second column shows with `ios_split_set_secondary_page(mut b, row_id)`: another row then opens on a new page.
   - A `TouchScrollState` keeps the place of a list while its page is gone. Give a page that was closed, or that shows another row, a new one (`TouchScrollState.new()`), or it opens where the last one was left.
2. Draw any presented modal sheet inside `if ios_sheet_begin(...) { ...; ios_sheet_end(mut ctx) }`.
3. Inside **every** surface, read `let lay = ios_surface_layout(ctx, host)` and `let sys = ios_system_colors(mut ctx)`. Filter incoming pointer/tap events via `ios_event_matches_surface(ctx, ev)`.

---

## 2. Hosted Native Control Mapping

| Apple / SwiftUI Control | iOS / iPadOS / Duo (`bloodkit.*`) | macOS (`bloodkit.*`) |
|---|---|---|
| `TabView` + `NavigationStack` | `HostedBarsBuilder` + `hosted_bars_enable_nav_pages` + `ios_hosted_bars_sync`, `ios_page_begin`/`end` | `SplitChromeState.hosted` + `mac_sidebar_list_begin`/`end` |
| `NavigationSplitView` | `IOSSplitBuilder` + `ios_split_sync`, `ios_split_page_begin`/`end` | `SplitChromeState.hosted` (`NSSplitViewController`) |
| `Toolbar` / Search in bar | `hosted_bars_add_button`, `hosted_bars_set_search` (`UISearchController`) | `mac_toolbar_begin`..`end`, `mac_toolbar_search`, `mac_toolbar_menu`, `mac_toolbar_segmented_item` |
| `ScrollView` / `List` | `ios_scroll_region` (`UIScrollView`) + `ios_grouped_card` / `ios_list_row_with_badge` | `mac_scroll_region` / `mac_scroll_region_2d` (`NSScrollView`) + `mac_table_header_inset_scrolled` / `mac_table_row_inset_scrolled` |
| `.swipeActions` + delete anim | `ios_swipe_row_actions_ex` + `ios_swipe_row_poll` (`UICollectionView`) | `ContextMenuBuilder` + `ctx_menu_show` (`NSMenu`) |
| `.sheet` / `.fullScreenCover` | `ios_sheet_begin`/`end` + `ios_sheet_header_form` + `ios_grouped_bg_in` | `mac_sheet_begin`/`end` (`NSWindow` sheet) |
| `.popover` | `ios_sheet_begin` / `ios_menu_button` | `mac_popover_begin`/`end` (`NSPopover`) |
| `TextField` / `TextEditor` | `ios_text_field`, `ios_text_view` (`UITextField` / `UITextView`) | `mac_text_field`, `mac_text_area`, `mac_search_field` |
| `Toggle` (Switch) | `ios_switch` / `ios_switch_hosted` (`UISwitch`) | `mac_switch_hosted` (`NSSwitch`) |
| `Slider` | `ios_slider` / `ios_slider_hosted` (`UISlider`) | `mac_slider_hosted` (`NSSlider`) |
| `Picker` (Segmented) | `ios_segmented_control` (`UISegmentedControl`) | `mac_segmented_hosted` / `mac_segmented_hosted_labeled` (`NSSegmentedControl`) |
| `Picker` (Menu / Pop-up) | `ios_menu_button`, `ios_picker_row` (`UIButton` + `UIMenu`) | `mac_popup_button_hosted` / `mac_popup_button_hosted_fitted_form` (`NSPopUpButton`) |
| `Stepper` | `ios_stepper` (`UIStepper`) | `mac_stepper_hosted` (`NSStepper`) |
| `DatePicker` | `ios_date_picker` (`UIDatePicker`) | `mac_date_picker` (`NSDatePicker`) |
| `ColorPicker` | `ios_color_well` (`UIColorWell`) | `mac_color_picker` (`NSColorWell`) |
| `.contextMenu` | `ios_context_menu_region` (`UIContextMenuInteraction`) | `ContextMenuBuilder` + `ctx_menu_show` / `ctx_menu_show_from` |
| `.alert` / `.confirmationDialog` | `host_alert_show_async`, `host_alert_prompt`, `host_action_sheet_show` | Same |
| Dates & Locale Formatting | `host_local_date_parts`, `host_format_date` (`NSCalendar` / `NSDateFormatter`) | Same |
| Audio + Now Playing | `AudioPlayer.open`, `audio_*`, `now_playing_set`, `now_playing_clear`, `media_commands_enable`, `media_commands_enable_skip`, `audio_session_set` (always `true` on Mac). Closing a window releases its remote commands. Its players transfer to another available window or detach until the next Play. | Same audio APIs |
| Video playback | `video_open`, `video_set_playing`, `ctx_add_video_card` | Same (`AVPlayer` + zero-copy `CVMetalTextureCache`) |
| Images (async) | `texture_load_file_async` + `ctx_add_image` | Same |
| Networking | `net_start`, `net_get`, `net_post_json`, `NetRequest.download`, `net_cancel`, `net_cache_*` | Same (`NSURLSession` + persistent `NSURLCache`) |
| Undo / Redo | `undo_register`, `undo_perform`, `redo_perform`, `undo_clear` | Same (`NSUndoManager`) |

---

## 3. Raw Event Payload Reference (`Event` from `window_poll` / `app_run*`)

On the Mac the host keeps an autorelease pool from one poll to the next. An app must not open and drain a pool of its own around its turns: the two would close in the wrong order, and the app stops with "Invalid or prematurely-freed autorelease pool".

The per-window ring coalesces `BK_EV_NET_PROGRESS` by request ID in the original queue position, even across intervening actions. Resize updates coalesce only within the trailing run of frame events. Under pressure, the ring discards replaceable samples first, preserving ordered events such as `BK_EV_NET_DONE`, `BK_EV_RESIZE` and ended or cancelled `BK_EV_SCROLL` gestures. A queue full of durable events drops incoming samples and grows for durable arrivals up to 16,384 events. At that limit or if allocation fails, a new durable event replaces the oldest one.

Copy UTF-8 payloads with `host_event_text(win_handle, ev.text_off, ev.text_len)` before polling again. Each queued event owns its bytes. `text_off` is an opaque ID local to the window. Queued text never ages. A poll returns at most 1,024 text payloads per window. Delivered text expires after 12 further polls with nonzero capacity, including empty polls, or sooner if displaced from the last 1,024 payloads. To fit a new field snapshot within the window’s byte budget, the host can reclaim earlier batches and fully copied payloads from the latest batch.

Native field edits and Return carry the full UTF-8 snapshot, up to 16 MiB per event with a 32 MiB retention budget per window. If the host cannot retain a nonempty snapshot, it logs the failure and skips that event. A zero-length snapshot represents an empty field. Compare the source surface as well as the field ID when reusing an editor. UIKit root events use surface 0. AppKit replaces 0 with the window handle when polling. A Return can share the revision of the preceding edit.

| Event Constant (`bloodkit.*`) | `ev.a` | `ev.b` / `ev.c` / `ev.d` | `ev.x` / `ev.y` / `text` |
|---|---|---|---|
| `EV_MOUSE_UP` / `EV_MOUSE_DOWN` | click count (`1` = tap) | `d` = `surface_id` | `x, y` in surface points |
| `EV_MENU_ACTION` | `item_id` | `b` = region id, `c` = `1` if preview tap | — |
| `EV_ALERT_RESULT` | `1` = OK (or action sheet `item_id`), `0` = cancel | `b` = `request_id` | `text` = prompt input |
| `EV_PANEL_RESULT` | `1` = confirmed, `0` = cancelled | `b` = `request_id` | `text` = path(s) separated by `\n`. Includes declarative photo picker results (`fx.pick_photo`), matched by request ID. |
| `EV_FILE_DROP` | — | — | `text` = file path from drag-and-drop, a successful raw photo pick or the raw iOS document picker. A multi-file drop delivers one `EV_FILE_DROP` per file. |
| `EV_HOSTED_TAB_SELECTED` | `tab_index` at tap time | `b`: bit0 `HTAB_EV_IS_SEARCH`, bit1 `HTAB_EV_RESELECTED` | `ev.mods` holds the stable owner token (`0` for legacy positional tabs). |
| `EV_HOSTED_NAV_ACTION` | Action ID or new depth after a pop | `b` is 0 for a button, 1 for a menu or 2 for `HNAV_ACTION_BACK_POP`. For Back, `c` identifies the split column. Buttons and menus use 0. `d` is the surface ID when available. | For Back, `ev.mods` holds the stack's owner token (`0` for legacy stacks). Remove one page per event from that stack. The active tab reports committed pops before the next touch. Hidden tabs can report them before a tab rebuild. A cancelled swipe sends none. |
| `EV_HOSTED_SEARCH_CHANGED` / `_SUBMITTED` | `nav_level` | `b`: `1` active / `0` inactive | `text` = live/submitted query |
| `EV_SWIPE_ACTION` | `row_id_hash` | `b` = `action_id_hash`, `d` = `surface_id` | `text` = `"${row_id}_${action_id}"` |
| `EV_NATIVE_TEXT_CHANGED` / `EV_NATIVE_TEXT_SUBMITTED` | `field_id_hash` | `b` = flags / return key, `c` = edit revision, `d` = source surface | `text` = full field snapshot |
| `EV_NATIVE_CONTROL_CHANGED` | `control_id_hash` | `b` = kind, `c` = integer value, `d` = source surface | `x` = value, `y` = tracking. For a stepper or date picker, add `x`, `dx` and `dy` in double precision. |
| `EV_NET_PROGRESS` | `req_id` | `b` = HTTP status | `x` = `progress_01`, `dx` = rx, `dy` = expected |
| `EV_NET_DONE` | `req_id` | `b` = HTTP status, `c` = `NET_DONE`/`FAILED`/`CANCELLED` | read via `net_response_*` |
| `EV_UNDO` | `action_id` | `b`: `0` undo / `1` redo; `d` = `win_handle` | — |
| `EV_SIGNIFICANT_TIME_CHANGE` | — | — | Local day / clock / timezone change |
| `EV_SHEET_DISMISS_ATTEMPT` | `sheet_id` | `d` = `surface_id` | Fired when `dismiss_disabled: true` sheet swiped |
| `EV_TEXTURE_LOADED` | `tex_id` (`0` = failed) | `b` = `request_id`, `c` = `1` ok, `mods` = dominant color | `x, y` = image width/height px |
| `EV_BIOMETRIC_RESULT` | `1` = authenticated, `0` = failed/cancelled | — | — |
| `EV_MEDIA_COMMAND` | `MEDIA_EV_*` | — | `x` = position in seconds for `MEDIA_EV_SEEK`, seconds to skip for `MEDIA_EV_SKIP_FORWARD` / `_BACKWARD`, resume hint (`x > 0.5`) for `MEDIA_EV_INTERRUPTION_ENDED` |

---

## 4. App data snapshots

With `BkHost`, use `host_data_read_result(filename: str) -> DataLoadResult` and `host_data_write_result(filename: str, text: str) -> DataSaveResult`. These calls use the filename as the result key. Blood decodes the snapshot as strict UTF-8 and reports malformed text or an invalid name as `.Error` on read. The C API handles bytes.

The snapshot API extends `bk_app_data_read` and `bk_app_data_write`. Find the C declarations in `bloodkit/mac/bloodkit_abi.h` in the BloodKit repository or `vendor/bloodkit/mac/bloodkit_abi.h` in a generated app.

1. `bk_app_data_read_begin(name, name_len, out_status, out_len, err_buf, err_cap, out_err_len)` opens the file once. Only `BK_DATA_OK` returns a nonzero `uint64_t` token and an exact `uint32_t` byte count in `out_len`. For `BK_DATA_MISSING`, `BK_DATA_EMPTY`, `BK_DATA_INVALID_NAME` or `BK_DATA_ERROR`, both are zero. Regular files larger than `UINT32_MAX` bytes fail before snapshot allocation. Growth beyond that limit during the read also fails.
2. Call `bk_app_data_read_finish(token, out_buf, cap)` exactly once per nonzero token. It returns the number of bytes copied (`uint32_t`) from that snapshot even if the path has been replaced. A short buffer consumes the token too. Pass `NULL, 0` to discard the snapshot.

For an atomic save, `bk_app_data_write_ex(name, name_len, data, data_len, err_buf, err_cap, out_err_len)` returns a `uint32_t` status of `BK_DATA_OK`, `BK_DATA_INVALID_NAME` or `BK_DATA_ERROR`. For both reads and writes, `out_err_len` counts UTF-8 bytes copied into `err_buf` without a terminator.

---

## 5. Low-Level Traps & Gotchas

1. **`mac_scroll_region` returns `content_y`, NOT `offset_y`.** Compute row Y as `(content_y + r.to_f64() * row_h.to_f64()).to_f32()` and visible start index from `sc.offset_f64`.
2. **Draw inside `mac_inspector_begin` on `LAYER_GLASS_CHROME`.** `mac_inspector_begin` punches a cutout through `LAYER_BASE_CHROME`.
3. **Virtualize any list over ~100 rows** using `VirtualListLayout` / `VariableListLayout` and `f64` scroll offsets.
4. **Never copy `ios_scroll_region` velocity when idle.** Use `ios_scroll_to_top(ctx, id, mut st, true)` for smooth scroll-to-top.
5. **Use per-surface layout & colors on iOS:** always call `ios_surface_layout(ctx, host)`, `ios_system_colors(mut ctx)`, `ios_grouped_bg_in(mut ctx)`, and `ios_card_x(lay)` / `ios_card_w(lay)`. Align card interiors & `1 pt` dividers to `20 pt`; pass `card_x` directly to `ios_section_header_in`.
6. **Inside `@export` callbacks**, use `provide { bloodkit.BkHost }` for app data and `host_defaults_set` / `host_defaults_get`. The legacy `host_data_write_str` returns a `bool`. `host_data_read_str` decodes lossily and returns `.None` for missing, empty or unreadable files.
7. **Overlay clipping:** shapes on a later layer cut hosted controls beneath them; open choices via `ctx_menu_show_from` or `mac_popover_begin`.
8. **Window without stealing focus:** `WindowConfig { activate: false, .. }`.
9. **Discovering exact signatures:** `blood map bloodkit --docs` or `blood show bloodkit.<symbol> --sig`.
10. **`BKTiledScroll` (`BK_TILED_SCROLL=1`) does nothing here.** Only lists of the declarative layer are drawn in tiles. A low-level app draws its rows itself, in every frame of a scroll.
11. **Text and controls that scroll together on the Mac:** place both from one offset in one frame, controls first and `ctx_present` last. The host puts such a frame on screen as one, so an app needs no transaction, wait or frame rate of its own. A second frame for the same offset is only work.

---

## 6. Hidden Launch Flags, Environment & App-Local Frameworks

These are implemented in the native host and the dev loop, and are the supported knobs for backgrounded/agent runs:

| Switch | Effect |
|---|---|
| `--bk-background` / `BK_BACKGROUND=1` (or `0` to force foreground) | Launch without activating or stealing focus from the editor. `bk run mac --background` builds and opens the app with `open -g -n ... --args --bk-background`; `bk dev mac` sets `BK_BACKGROUND=1` unless `--foreground` is passed (`bk dev mac --background` is the explicit default). |
| `--bk-tiled-scroll` / `BK_TILED_SCROLL=1` | Opt-in IOSurface tiled scrolling for declarative Mac lists (`bk_tiled_scroll_set_enabled(1)`). Off by default. |
| `--bk-scroll-log` / `BK_SCROLL_LOG=1` | Log scroll geometry and frame/offset diagnostics for scroll-parity debugging (`bk_scroll_log_set_enabled(1)`). |
| `bk dev --once` | Build and start the app once, wait for its first frame, then stop. Useful for checks and CI smoke tests. |
| `BK_DEV_WARN=0` | Silences dev-loop terminal warnings (duplicate or changing control IDs in `draw`). |
| app-local `package.blood` `macos: Link { frameworks: [...] }` | Add extra Mac frameworks inside your app's `Ffi { ... }` block (with `c_sources`/`c_flags` in `common: Link` when shared with iOS) instead of editing `vendor/bloodkit/package.blood`. `bk` has no Mac `--framework` flag; `--framework` and `bk.json` `ios.frameworks` are iOS-only. |

`bk verify --json` (default fast, or `--full`) plans changed-path tiers `T0 lint -> T1 type/clang -> T2 vm -> T3 audit -> T4 visual -> T5 live -> T6 heavy`, caches only `ok:true` stages at `build/.verify/cache.json`, locks `build/.verify/locks/{verify,heavy,blood,entry_gen,out_dir,sim_udid}.lock` in that fixed order, and writes the full report to `build/.verify/last.json`. Exit codes: `0` pass, `1` test/audit fail, `2` usage, `3` compile/tool failure, `75` busy lock, `124` budget exceeded.
