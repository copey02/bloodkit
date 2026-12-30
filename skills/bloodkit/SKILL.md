---
name: bloodkit
description: Build native Mac, iPhone and iPad apps in the Blood language with BloodKit (draw + on, real AppKit and UIKit controls, Metal content). Use when creating, changing, building or testing a BloodKit app, or when asked for a macOS or iOS app in Blood.
---

# BloodKit

One pure-Blood source gives a Mac, iPhone and iPad app. **Read `AGENTS.md` for setup and rules, and `docs/API.md` for
the full declarative API** before writing code — both are in the BloodKit repository and in every app made with `bk new`.
Don't guess names from SwiftUI.

**AppKit and UIKit own behavior and structure. BloodKit’s Metal renderer owns content, including list rows and glass, and schedules frames.**
Never draw an imitation of system chrome or a standard control: a bar, scroll view, switch, text field, sheet or alert.
Content of your own, such as a player, timeline or board, is welcome on a canvas.

The built-in views (lists, tables, forms, chat) are optional: any view can draw its own Metal canvas (`p.canvas`, `d.canvas`,
`c.canvas` or `s.canvas`) while navigation, sidebar, toolbar and sheets stay native, and `docs/LOW_LEVEL_API.md` gives full
control of the window when needed.

Use it for apps with lists, tables, forms, a sidebar or tabs. For your own Metal passes, audio, video or raw events, read
`docs/LOW_LEVEL_API.md` too. Widgets, App Intents and Live Activities need a Swift extension. There is no built-in web,
PDF, map, camera or video view: check the Capability Matrix in `docs/API.md` before promising one.

To design a new screen or change a layout, read [`bloodkit-design`](../bloodkit-design/SKILL.md) first.

## Start

```sh
export PATH="$HOME/.blood/bin:$PATH"
./bin/bk new MyApp com.example.myapp ../my-app   # from the BloodKit repository
cd ../my-app && ./bin/bk doctor
```

Start UI work with `./bin/bk dev mac` or `./bin/bk dev ios`. Show the user screenshots of the main screens before polishing individual screens.

`./bin/bk recipe list [words]` searches compiler-verified idioms (lists, forms and validation, SQLite, Markdown, media,
windows); `./bin/bk recipe show <id>` prints one recipe's `state.blood` + `draw.blood` with no prose or tests.
`./bin/bk api show <Name>` prints a signature with its doc comment, or a type's fields. Look there before writing a helper. `./bin/bk verify --json` runs the cheapest changed-path tiers first and returns one
compact verdict (≤500 tokens; exits 0/1/2/3/75/124). `./bin/bk check --sweep --json` reveals hidden errors in a function.
Focusless runs and diagnostics: `bk run mac --background`, `bk dev mac --background|--foreground`, `bk dev --once`,
`BK_BACKGROUND=1`/`--bk-background`, `--bk-tiled-scroll`, `--bk-scroll-log`, `BK_DEV_WARN=0`. Add Mac frameworks in the
app's own `package.blood` (`macos: Link { frameworks: [...] }` in `Ffi`), not in `vendor/bloodkit`.

In the generated package (`my_app/` for `MyApp`), edit `src/state.blood` (`Data`, `Win`, `Msg`, `init_data`, `init_win`, `on`, tests) and
`src/draw.blood` (`draw`). On macOS, all windows share `Data` and each has its own `Win`. On iOS and iPadOS, apps
run in a single scene. Change state in `on` or through a control's `mut` binding. The build scripts generate `main()` and the `bk_*` entry points.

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

## Three shapes

### One page without tabs or a sidebar

```blood
app.page("rows", "Rows") { p =>
    p.virtual_list("rows", data.items.len()) { r =>
        r.id(data.items[r.index].id)
        r.title(data.items[r.index].name)
    }
}
```

### List and detail

Use the Mac inspector or the secondary column on a wide iOS screen. Keep a `bloodkit.NavPath.new()` in `Win`. On iOS, replace the current detail on each selection and declare the pushed page only in compact width. Use the same item ID in both layouts to preserve its scroll position through a fold. Read the iOS selection from the bound path so Back and swipe-back clear it.

```blood
// In draw, before declaring the destination
app.active_destination(mut win.tab)
app.nav_path(mut win.path)
let compact = app.is_compact()
let ios = app.is_ios()
let selected = if ios { win.path.top_id() } else { win.selected_id.clone() }
let title = if ios { win.path.top_title() } else { win.name.clone() }
app.destination("plants", "Plants", "leaf.fill") { d =>
    d.keep_detail()
    d.virtual_list("plants", data.items.len()) { r =>
        let plant = data.items[r.index]
        r.id(plant.id)
        r.title(plant.name)
        r.selected(plant.id == selected)
        r.on_tap(.Pick(plant.id.clone(), plant.name.clone(), ios))
    }
    if selected.len() > 0u64 {
        d.detail(selected.clone(), "Plant") { p => show_plant(mut p, title) }
        if compact && !win.path.is_empty() {
            d.pushed_page(selected.clone(), title.clone()) { p => show_plant(mut p, title) }
        }
    }
}

// In on, handle Pick(str, str, bool)
.Pick(id, name, ios) => {
    if ios {
        win.path.pop_to_root()
        win.path.push(id, name)
    } else {
        win.selected_id = id.clone()
        win.name = name.clone()
    }
},
```

Here `show_plant` is an app helper that fills a `mut bloodkit.Page<Msg>` with the selected plant's details.

### Show a form while editing

```blood
if win.editing {
    app.sheet("edit", "Edit Plant") { sh =>
        sh.cancel(.Cancel)
        sh.confirm("checkmark", win.name.len() > 0u64, .Save)
        sh.form { f => f.section("") { s => s.text_field("name", "Name", mut win.name, "Fern") } }
    }
}
```

## Messages from `draw`

`draw` can run several times for one frame. `app.emit(msg)` is for a message that follows from the state. It is handled on the first
pass and on each further input or load pass, so it can arrive several times in one frame: keep its condition true until `on` clears it.

```blood
if data.loading { app.emit(.Load) }        // .Load sets data.loading = false in on
```

If `draw` clears the condition itself, use `app.emit_once(key, msg)`. It is handled whichever run sends it, at most once a frame for
each key, in the order sent. What comes too late for its frame is handled first in the next one.

## Storage and media

Use `fx.load_data(key, filename)` and `fx.save_data(key, filename, text)` in `on`. In `draw`, match `app.data_read(key)` and `app.data_saved(key)` with `.Some(result)`. Each returns the latest result for that key in this pass. Only seed a new file on `.Missing`. Handle `.Empty` and `.Error` separately, parse `.Ok` text and check `ok` before marking edits saved. Legacy `fx.load_json` gives no reply for missing, empty or unreadable files.

Claim remote controls with `fx.media_commands(bloodkit.MEDIA_CMD_ALL)` and release them with `fx.media_commands(0u32)`. Add `Media(bloodkit.MediaCommand)` to `Msg` and call `app.on_media_command { cmd => .Media(cmd.clone()) }` once in `draw`. Each command emits one message in native order, including duplicates. Redraws before presentation do not replay the batch. Use `app.media_commands()` for direct access instead. Publish metadata with `fx.now_playing(title, artist, album, duration_s, elapsed_s, playing)` and clear it with `fx.clear_now_playing()`.

For podcasts and other apps with their own audio engine, the worker calls `bloodkit.audio_session_set(.SpokenAudio)` before each start of the engine, starts it only if that returns `true`, and calls `.Inactive` when done. An app that starts the engine in `on` calls it there too: `fx.audio_session(mode)` runs only after `on`, and reports a refused activation as `.SessionLost` (a refused `.Inactive` not at all). Set `data.playing` and publish `playing: true` only when the worker answers that the engine has started, and ignore answers to an earlier start. After `false` or `.SessionLost`, build the engine again at the next Play. Interruptions, unplugged headphones and a restart of the media services (`.SessionLost`) arrive as `MediaCommand`s. After an interruption, resume only if the app was playing before it. `fx.media_commands_skip(mask, 30.0, 15.0)` adds skip buttons, and `fx.now_playing_info(bloodkit.NowPlayingInfo { title: t.clone(), playing: data.playing, rate: 1.5, artwork: path.clone() })` sets the speed and a picture. Publish it again with `playing: false` on every pause.

On Mac, the last window to claim remote controls owns them. Closing it clears the mask. A surviving window can reclaim them by calling `fx.media_commands(mask)` with a nonzero mask when the user presses Play.

Pass `--background-audio` to `bk build ios`, `bk run ios` or `bk dev ios` for background playback. Background audio ticks run `draw`, `on` and effects without a Metal frame.

Put what the bundle needs in `bk.json`: `icon` (a PNG or a layered `.icon`), `accent`, and under `ios` the `frameworks`, `resources`, `entitlements` and `background_audio`. `bk dev`, `run`, `look`, `build` and `archive` all read it. The options `--icon`, `--framework NAME` and `--resource PATH` do the same for one build.

### Repository examples

- [`examples/rows100k`](../../examples/rows100k/src/app.blood) shows a virtual list with selection.
- [`examples/log`](../../examples/log/src/state.blood) (Roast Log) handles keyed storage outcomes and retries.
- [`examples/player`](../../examples/player/src/state.blood) (Blood Tunes) connects media commands to a player accessory and a Now Playing cover. For anything that plays, use `app.accessory` with `a.on_tap` and `c.now_playing` in the cover it opens: you get the full player, its transition and its gestures without drawing any of it. It simulates built-in tracks and uses `AudioPlayer` for local audio files you open.

## Every day

```sh
./bin/bk test          # type check and unit tests
./bin/bk check         # check native source for all three SDKs and verify Metal shaders
./bin/bk dev mac       # rebuild and restart on every save, or use dev ios
./bin/bk run mac       # build and launch on Mac
./bin/bk run ios --udid UDID  # omit --udid UDID for automatic selection
./bin/bk look ios      # one PNG of the app in light, dark and the largest text
./bin/bk look mac --surface sheet  # that sheet alone; also popover, or main for the window
./bin/bk audit --beauty  # layout, accessibility and taste, with a score; --craft is taste alone
./bin/bk audit --stress  # layout also with long, right-to-left, high-contrast and largest text
./bin/bk doctor --fix  # repair the toolchain where possible, then warm up
./bin/bk warmup        # build the host caches, start the daemon and boot a simulator, so the next build is quick
./bin/bk upgrade --dry-run  # what a newer BloodKit would change in this app; without --dry-run, merge it
./bin/bk scorecard --brief  # grade the app in an isolated copy
./bin/bk build mac     # build only, or use build ios
./bin/bk archive ios --version 1.0 --build 1 --icon AppIcon.png  # .xcarchive with a dSYM, needs a 1024x1024 PNG or a .icon
./bin/bk ship mac --dry-run  # check a release; without --dry-run, audit, sign and package it (mac or ios)
```

`bk archive ios` is experimental (#7): offline `.xcarchive` creation works, while `--export` and `--upload` remain
experimental until end-to-end App Store Connect processing is verified.

`run ios` boots the selected simulator if needed. `./bin/bk dev ios --udid UDID` needs one already running. Find its ID with `./bin/bk doctor`.
To try a BloodKit change in an app, add `--bloodkit DIR` with the folder of a clone. An app that takes BloodKit from Git runs the `bk` of a clone. Archives need that clone clean and at the revision in the app's `package.lock`; other commands warn.
Run one `blood build` at a time in each workspace. In the repository, `./bin/bk dev` needs `--app`.
Use `./bin/bk --help` for commands and `blood show bloodkit.<symbol> --sig` for an exact signature.
The scripts in `scripts/` also work on their own.

## Before you say it's done

1. `./bin/bk test` passes, with a test for each new `Msg` in `on`.
2. The Mac and the iOS Simulator builds both work.
3. `bk dev` prints no warnings about repeated or changing ids, and `./bin/bk audit --beauty` finds nothing.
4. Check the Mac, an iPhone and an open and closed iPhone Duo. Try light and dark modes, the largest text size and both orientations where supported.
5. Say what you did not run. A simulator does not prove scrolling, haptics, memory or launch time on a real phone.
