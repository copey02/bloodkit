# Testing BloodKit

Repository-level native test harnesses for working on BloodKit itself. Generated apps created with `./bin/bk new` omit
these harnesses and use `./bin/bk test` and `./bin/bk check` instead.

Always put Blood and Homebrew on `PATH`:

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
```

## Main check suites

```sh
./bin/bk lint               # Blood and BloodKit diagnostics, including SF Symbol names
./bin/bk check              # Type checks, unit tests, native hosts (all 3 SDKs), shaders, text wrapping, dev host (no windows)
./bin/bk check --mac        # Background AppKit windows and pixel tests
./bin/bk check --ios        # iOS build cache and UIKit host tests on this Mac
./bin/bk check --all        # All three groups, without a simulator
```

`bk check`, `bk test`, `bk lint` and `bk doctor` take `--json` for one machine-readable report. While `./bin/bk dev`
runs, `./bin/bk a11y`, `./bin/bk inspect` and `./bin/bk act` read and drive the app: see [Drive a running app](#drive-a-running-app).

The repository defaults to `examples/rows100k` for `./bin/bk build` and `./bin/bk run`. Pass `--app`, `--name`, and
`--bundle-id` for a different example (`examples/log` or `examples/player`). For `./bin/bk dev` inside the repository,
always pass `--app` (e.g. `./bin/bk dev mac --app examples/rows100k`).

CI retries jobs that never got a hosted runner. To turn that off, run `gh workflow disable retry-runner-timeout.yml`.

## Before you push

`./bin/bk check` also catches what used to fail only in CI:

- **Privacy APIs** (`scripts/test-privacy-apis.py`): native source that calls an Apple API the privacy manifest doesn't
  declare, such as `systemUptime`. `test-ios-archive.sh` refuses the same list in the finished app.
- **Event dispatch** (`scripts/test-event-dispatch.py`): an event that a host or Blood doesn't handle.
- **Public struct literals** (`examples/log/src/public_literals_tests.blood`): a private field, or a new one without a default,
  in a struct that apps write as a literal. BloodKit's own tests can't see that, because they are in the same package.
- **Metal version**: `bloodkit/shaders/metal-version.txt` names the compiler that made the committed shader libraries, the
  one in CI. `./bin/bk shaders` stops with any other. `bk check` only wants the file to be there, so it passes on any Xcode.
  To move to a new Xcode, change `DEVELOPER_DIR` in `ci.yml`, run `BK_UPDATE_METAL_VERSION=1 ./bin/bk shaders`, and commit the
  libraries, `compiled.sha256` and `metal-version.txt` together.

### What CI runs

Verify isolated component prototypes locally using the instructions in each prototype's README. Include the test,
build and interaction results in the PR. Leave `[skip ci]` off the PR branch so GitHub can report the required
`ci-ok` check. A push to `main` that changes only `prototypes/` skips the workflow.

Other pushes to `main`, weekly runs and manual runs check everything. A PR that mixes prototypes with other
paths counts as code, as does an unknown file. For other changes the heaviest mode wins.

| Mode | Files | Runs |
|---|---|---|
| `prototype` | Only files under `prototypes/` | Classify the diff and report `ci-ok`. All builds and tests run locally. |
| `docs` | Guides, `docs/`, `skills/`, issue templates | Ubuntu: `VERSION`, changelog and README agree |
| `bench`, `meta` | `Benchmarks/`, `VERSION`, the retry workflow, and local tests that CI doesn't run | Also on Ubuntu: syntax, the workflow's own test, event dispatch, privacy APIs, the lock, benchmark reports |
| `tools` | `bin/bk`, the build and dev scripts | Also a Mac: `test-bk-cli.sh`, and the archive or shaders if their scripts changed |
| `code` | Everything else | Also a Mac: types, tests, native code, and the builds that the files need |

`./scripts/test-ci-workflow.py --print` shows the mode for typical changes, and fails if `ci-ok` would let a wrong result pass.

### One heavy test at a time

`test-bk-cli.sh`, `test-dev-loop.sh`, `test-ios-archive.sh`, `test-ios-host-catalyst.sh` and `test-now-playing.sh` share a lock
on each Mac, `/tmp/bloodkit-heavy.lock`. A second one says who it is queued behind, and gives up after two hours
(`BK_LOCK_TIMEOUT` in seconds). `BK_NO_LOCK=1` goes past it, and CI doesn't use it. A lock whose process is gone is taken over.

A runner can take the lock once for a whole gate. Its children see `BK_HEAVY_LOCK_OWNER` and run side by side:

```sh
#!/bin/bash
. scripts/lib-local-lock.sh
bk_heavy_lock "release gate" || exit
trap 'bk_heavy_unlock' EXIT
./scripts/test-ios-archive.sh --quick & archive=$!
./scripts/test-now-playing.sh & player=$!
bad=0
wait "$archive" || bad=1
wait "$player" || bad=1
exit "$bad"
```

## Tiered review

- **Tier 1**: docs, tests, scripts, small fixes, and shader libraries rebuilt from an unchanged `.metal` source.
  `./bin/bk check` and CI are enough.
- **Tier 2**: any change to a `.metal` source, native host behavior, or public API. Also run `./bin/bk check --all` and the
  focused tests of that area, and have somebody else look at it.

A code commit that comes after the full gate runs its area's tests again, however small it is.

### Before you hand over a UI change

- [ ] Narrow: `199 pt`, an iPhone Duo closed and in landscape, and `375 pt` in portrait
- [ ] Dynamic Type at AX Medium and AX XXXL
- [ ] Long labels on actions and buttons
- [ ] Right to left
- [ ] VoiceOver: `accessibilityLabel` has the whole text, also where the screen shortens it
- [ ] `./scripts/test-ios-archive.sh --quick` after any change to native code

## Test an app in the VM

`UiTestHarness.new(draw, on, data, win)` runs the app's own `draw` and `on` with scripted effects: no window, network or
disk.

```blood
let h = bloodkit.UiTestHarness.new(draw, on, init_data(), init_win())
h.start()
h.tap("add")
h.type_text("name", "Fern")
h.confirm_sheet()
h.assert_row("plants", "plant_1")
h.assert_audit_clean(bloodkit.UiAuditOptions { rtl: true, ax5: true })
```

Use `h.hover(id)`, `h.right_click(id)` and `h.click(id)` to hit-test the center of a control or row (for example
`"plants::plant_1"`). Each returns the id the pointer reached, or `""` on a miss. The VM uses the audit layout of the
active page. Pass the rendered hit regions as a second argument to check custom drawing or overlapping controls.
`h.hovered_id` holds the last hover result. The audit reports `unreachable-menu` if a right click at a menu region's
center misses its owner.
`h.drag(id, from, to)` drags on a `cv.drag_region`, between places in it from 0 to 1.

It also has `tap_toolbar`, `select_tab`, `select_sidebar`, `search`, `sheet_escape`, `cover_dismiss`, `select_row`,
`toggle`, `press_key`, `advance(ms)`, `undo`, `redo` and `accept`. `h.sim.env` scripts replies (`respond(url, status,
body)`, `net_rules`, `online`, `save_error`, `files`).

`UiScene` is the screen it draws for (`platform`, `compact`, `dynamic_type_scale`, `is_rtl`, `fold(closed)`);
`h.with_axes(options)` switches right-to-left and the largest text. `UiChaosSession.new(h, init_win)` adds windows
(`focus`, `reopen`, `close`) and `inject(axis, target)`, which applies one of `UI_CHAOS_AXES`; `ui_chaos_fuzz(mut h, mut tape, steps)`
presses at random from a replayable `std.Tape`.

**The clipboard.** A process that never had a window, such as `blood test` and `bk audit`, keeps what it copies to itself: copying
and pasting work, and your own clipboard stays as it is. `BK_TEST_CLIPBOARD=1` does the same for an app with windows, except for
what is copied in AppKit's and UIKit's own fields. `BK_TEST_CLIPBOARD=0` always uses the system's.

## Stress audit

`assert_audit_clean` audits the screen the harness is on. To audit an app from its start, call
`ui_audit_app_vm_ex(init_data, init_win, draw, on, bloodkit.UiAuditOptions { pseudo_double: true, rtl: true, hc: true,
dwc: true, ax5: true })` in a `@tag("vm")` test. The axes are doubled pseudo text, right to left, Increase Contrast,
Differentiate Without Color and the largest text. Its rules add `pseudo-truncated`, `hc-border`, `dwc-color-only`,
`rtl-unmirrored`, `rtl-bidi`, `ax-trait` and `label-duplicate`. It mirrors
positions as the renderer does, so `rtl-unmirrored` and `rtl-bidi` mean that a canvas mirrored itself as well. Bars and
text shaping are UIKit's and AppKit's, so look at those on a simulator too. `bk audit --stress` turns on all five axes.

## Drive a running app

`./bin/bk dev mac` keeps the app running behind your windows. From another shell in the same folder:

```sh
./bin/bk a11y                                      # an outline of the screen, with a ref for each control
./bin/bk act click "Today"                         # a real press of the mouse in the middle of it (Mac)
./bin/bk act click Groceries --right               # opens the context menu, prints it and closes it again. Or --double
./bin/bk act drag Travel Scheduled --before        # pin, unpin, reorder, put in a folder (Mac)
./bin/bk act type "Search library" rust            # tap, type and scroll also work on iOS
./bin/bk act --record out.png click "Toggle Inspector"   # and a picture of each frame that it changed (Mac)
```

**What it sees.** The controls that BloodKit draws, the native fields over them, and on the Mac AppKit's own sidebar and toolbar:
rows, pinned cards, folders and their triangles, sections, the button at the bottom, toolbar buttons, the inspector's tabs, and the
buttons that show and hide the sidebar and the inspector. `bk a11y --json` gives `app`, `page`, `path`, `sheet`, `width`, `height`
and `nodes`. Each node has `ref`, `id`, `role`, `label`, `value` if it has one, `frame` (`[x, y, width, height]` in points from the
top left of the window), `enabled`, `selected`, `focused` and `group` (such as `sidebar`, `toolbar`, `content`, `inspector`).
`expanded` and `pinned` are there where they mean something. A ref stays with its control for as long as `bk dev` runs.

**Naming a control.** A ref (`@e4`) comes first, then an ID, then a label. A label counts if exactly one control on screen that takes
input has it, in the same case or else in any. If more have it, the command fails and lists them:

```text
bk: "Save" is the label of several controls. Use a ref: @e29 button id="save" in content; @e30 button id="save_copy" in content
```

**Clicks and drags** are mouse events of AppKit that go through the window's own hit test. So a click fails if something lies over the
control or a sheet is open, and says what is in the way. The pointer doesn't move and the app stays behind. `tap` sends the
control's action without the hit test. `drag` ends on the target; `--before` and `--after` end at its edge. `nav/pinned` or `Pinned` is
the place for pinned cards, and a folder takes a row in. It works on the sidebar and on lists that can be reordered.

**Recordings.** `--record OUT.png` puts every frame that differs from the one before in one picture, in order, each with its time
since the action (`+0 ms`, `+16 ms`, ...). It ends when nothing has moved for a moment. `--mp4 [FILE.mp4]` writes a movie too. The
command prints JSON:

| Key | Meaning |
|---|---|
| `sheet_path`, `mp4_path` | The files. `mp4_path` only with `--mp4` |
| `capture_mode` | `sck`, `broker` or `window-backing`, see below |
| `note` | Always there with the last two, with the reason, and on stderr too: macOS 14.0 to 14.3, a locked screen, or a stream that macOS refuses, stops or leaves blank |
| `frames_captured`, `frames_changed`, `frames_shown` | All frames, those that differ from the one before, and those in the picture: the one before the action and the changed ones, evenly thinned out if they are too many |
| `duration_ms`, `last_change_ms` | How long it recorded, and when the last change was |
| `action` | `verb`, `target`, where the click went (`at`) and which view got it (`hit`) |

The first of these that works makes the recording:

1. `sck`: the app records its own window with ScreenCaptureKit, up to 60 times a second and also behind other windows. From macOS
   14.4 on that needs no Screen Recording permission.
2. `broker`: a capture broker of this Mac that has the permission, if its socket `/tmp/blood-visual.sock` is yours alone and
   `~/.local/bin/blood-visual` is there. About 30 frames a second in a compressed movie, and it takes 5 to 10 seconds. It can't
   record how an app starts.
3. `window-backing`: the app takes pictures of its window's own memory. Frames can be missing.

A frame of nothing but black, or of the one grey that macOS 27 gives without the permission, is only taken if the window really
looks like that. If every way gives only such frames, the command fails and writes no picture. `BK_RECORD_CAPTURE=sck`, `broker` or
`window` before `bk act` or `bk look` allows that way alone, and `BK_VISUAL_BROKER=0` leaves the broker out. The picture that floats
under the pointer in a drag belongs to macOS and isn't in a recording. While a window is recorded, macOS may show a sign in the
place of its three buttons.

**After a save**, the new app shows the same page with the same scroll positions, and what was typed and not yet sent is back in its
fields: pages, inspectors and sheets, also when a field comes later or its sheet is opened later. Password and secret fields are
never written to disk. An app that empties or changes a field keeps its say. `bk dev --reset-state` starts without any of it.

## Look at an app

```sh
./bin/bk look ios --app examples/log --name Log --bundle-id dev.bloodkit.log   # build/look/contact-sheet.png
```

Builds with the dev flags, starts the app in the simulator, and puts light, dark and the largest text side by side in one
labeled PNG. It takes the iPhone that `bk run ios` takes, and an iPhone Duo too if one is installed, in its current fold.
`--udid` limits it to one simulator and `--duo-udid` adds a second. The simulators stay on and get their appearance and
text size back, also after an error or Ctrl+C. `--scene NAME` starts the app with `BK_LOOK_SCENE=NAME`: `AGENTS.md` shows
how `init_win` reads it. `scripts/test-bk-cli.sh` tests all this without a simulator.

If a simulator doesn't report its appearance or text size, `bk look` stops before it changes anything there. If one can't
be given back, it tries again as it ends and exits with an error. One look runs at a time for each user, whatever their
`TMPDIR`: the lock is `~/Library/Caches/bloodkit/look.lock`.

`bk look mac` needs no simulator: it puts a narrow and a wide window, light and dark, in `build/look/contact-sheet-mac.png`.
The app runs behind the other windows with an empty home folder, and the command fails if it ever becomes the active app.
With `--baseline DIR` the first run stores its pictures there, and the next ones print how many pixels changed and where.
`bk look ios --baseline DIR` does the same and leaves out the status bar, whose clock would differ every minute.

`bk look ios --catalyst` takes the iPhone's three pictures without a simulator, from the app's iPhone host on this Mac. It works only
in this repository. Fonts, bars and sheets are close to the iPhone's but not the same, so finish on a simulator.

`bk look mac --record [SECS]` shows how the app moves instead: every frame that changes while it starts, in
`build/look/motion-mac.png`, with the JSON of [Recordings](#drive-a-running-app) and `scene`. It stops when nothing moves, so name a
number of seconds if something comes later, such as an answer from a server. `--act 'click "Toggle Inspector"'` records that instead
of the start. It can repeat, and the JSON then has `actions`.

A scene looks the same every time if its data does. `./bin/bk recipe show scene-fixtures` is an app that reads the answers to its
requests from files while `BK_LOOK_SCENE` is set, and asks its server otherwise. Nothing is patched for it.

### One component

```sh
./bin/bk preview inspector --dark          # build/preview/mac/shots/inspector-dark.png
./bin/bk preview --all --ios               # every scene through the iPhone host, in build/preview/ios/gallery.png
./bin/bk preview --all --baseline /tmp/a   # keeps the pictures, then finds what a change did to any of them
```

`scripts/gallery` is an app with 14 scenes and contents that never change. `bk preview` builds it when BloodKit or the gallery has
changed and only starts it after that, which takes under two seconds. A new component gets a place in one of the scenes, or a scene of
its own in `scenes.json`, `draw.blood` and the table of `scripts/test-look-gallery.py`.

### Faults without a window

```sh
./bin/bk audit --app examples/log          # layout and accessibility faults, no window and no simulator
```

`bk audit` draws each page in 28 combinations of size, appearance and text size, and checks what was drawn. It handles the
app's messages but carries out no effect. It doesn't see text that ends in `...`, bars and sheets that the system draws, covers,
text that lies wholly outside its box, or contrast on pictures. On glass it knows the contrast only roughly. `--stress`, or
`--rtl`, `--pseudo-double`, `--hc`, `--dwc` and `--ax5` one at a time, adds the stress audit above.
`bloodkit/src/ui_audit_tests.blood` plants faults and expects each to be found.

`scripts/gen-entry.sh` provides `std.sys.SystemEnv` while `bk_ios_app_open` runs, in every iOS build, releases too. So
`init_data()` and `init_win()` can read environment variables with `needs { std.sys.Env }`. `draw` and `on` run in
`bk_ios_app_tick`, which doesn't provide it, and neither does this reach a worker: `work` gets only what its own `needs`
names. Keep what they need from the environment in `Data` or `Win`.

## Focused test scripts

Run these from the repository root. For UIKit tests marked `--mac`, omit the flag to target a booted iOS Simulator.

```sh
# bk api and bk lint in a throwaway workspace, no windows
./scripts/test-api-lint.py                  # Member index parity, lint fixtures and JSON diagnostics

# The place bk lint names when Blood gives no line, and the oldest iOS SDK of bk check. No build
python3 scripts/test-pidesk-s1-bugs.py

# New apps from `bk new`: verify, audit, ship, warm up, upgrade and scorecard. Boots a simulator, opens no window
python3 scripts/test-r4-p1-toolchain.py

# "platforms" in bk.json, and an upgrade that stops at its conflicts: --continue, --abort and --take-upstream. No window. Also in CI
python3 scripts/test-v070-polish.py         # `platforms` or `upgrade` runs one half

# bk act: labels, recordings, equal and blank frames, the JSON and its notes, and the scene recipe. Opens small windows behind the others. Also in CI
python3 scripts/test-v080-agent-dx.py       # --only labels,record,capture,frames,cli,recipe runs some of it

# bk preview: each scene draws something on the Mac and through the iPhone host, two runs are alike, one changed pixel is found, and a
# picture takes under two seconds. Opens windows behind the others. About half a minute. Also in CI
python3 scripts/test-look-gallery.py

# A new app with an accent, background audio and the SQLite recipe: audit, scorecard and lint. Builds for Mac and iOS
python3 scripts/test-gauntlet-p0-cli.py

# Typed lists, stacks, the stress audit and its time budget, API docs and recipes, on the VM
./scripts/test-r4-p2-docs-ergonomics-audit.sh               # --no-recipes leaves out scripts/test-recipes.py

# The database on the app's Undo, and what a window goes on with after Quit
./scripts/test-r4-p3-db-undo-kept.sh                        # Or one part: host, blood, mac or ios

# Local Git dependency, no windows or remote repository
./scripts/test-git-consumer.sh              # Pinned workspace Blood toolchain
./scripts/test-git-consumer.sh <version>    # Another installed Blood version

# bk archive ios: input validation, archive replacement, privacy and stubbed export/upload. No Apple account, simulator or windows
./scripts/test-ios-archive.sh               # Also plain builds, awkward names and a --small device link with HMAC and AES-GCM
./scripts/test-ios-archive.sh --quick       # One real archive and one with --small, as on pull requests

# Needs a GPU, opens no window. Part of ./bin/bk check and CI
./scripts/test-text-wrapping.sh        # Line breaks match TextKit at any width, and memory warnings drop cached layouts

# A booted iOS Simulator
./scripts/test-ios-swipe-scroll-sim.sh            # Swipe rows, scroll, VoiceOver, and split selection
./scripts/test-ios-button-row-sim.sh --udid UDID  # Dynamic Type while the app runs
./scripts/test-ios-search-text-size-sim.sh --udid UDID  # Dynamic Type and the search field. Needs an iPad simulator
./scripts/test-ios-large-title-text-size-sim.sh --udid UDID  # Dynamic Type and the large title. Needs an upright iPhone
./scripts/test-ios-notice-keyboard-sim.sh         # Notices above the keyboard on a page, sheet, and cover

# UIKit on this Mac
./scripts/test-ios-host-catalyst.sh                 # Frame pacing, input, split collapse, compact multi-page navigation, sheets, and notices over them
./scripts/test-ios-tiled-jumps.sh --mac             # Long jumps with and without tiles
./scripts/test-ios-tiled-jumps.sh --mac --refresh   # Pull to refresh
./scripts/test-ios-tiled-jumps.sh --mac --pages     # Deletion, mixed content, tabs, and split view
./scripts/test-ios-tiled-jumps.sh --mac --sections  # 100 sections, inserts, and larger text
./scripts/test-ios-varied-rows.sh --mac             # Variable heights and scrolling to a row
./scripts/test-ios-page-stack.sh --mac              # Back gestures, cancelled swipes, and rapid taps
./scripts/test-ios-form-look.sh                     # Artwork, tint, accessibility sizes, and VoiceOver

# AppKit in background windows
./scripts/test-mac-tiled-jumps.sh       # Reports SKIPPED if it cannot find free screen space
./scripts/test-mac-tiled-and-resize.sh  # Tiled scroll pool, window resize, split panes, Settings, and accent colour
./scripts/test-mac-varied-rows.sh
./scripts/test-mac-scroll-together.sh   # Check that text and controls move together
./scripts/test-mac-input-pacing.sh       # Refresh-paced input bursts, a real app, and shared data across windows
./scripts/test-mac-pacing-and-split.sh   # One-frame-per-change pacing and inspector/split view transitions
./scripts/test-mac-effects-and-wake.sh   # Idle timers, background wakes, reorder accessibility actions, and lifecycle events
./scripts/test-mac-wakes-and-panes.sh    # Menu/panel wakes, sidebar picks, pane widths, and the loading spinner
./scripts/test-mac-media-and-controls.sh # Media loading/cache/JPEG/Display P3/retries, player bar and cover, timers, wakes, drag/drop
./scripts/test-mac-focus.sh              # Text fields, caret, and Tab
./scripts/test-mac-empty-state.sh        # Long empty-state text, list headers, and VoiceOver headings
./scripts/test-mac-picture-viewer.sh     # A small picture in the middle, the Close button, zoom, light and dark, and 0 Hz at rest. Also in CI
./scripts/test-mac-sidebar-interactive.sh # Pinned cards, clicks, folders and drags in the sidebar, and an app that uses them. Also in CI
./scripts/test-mac-toolbar.sh            # Toolbar buttons with and without a symbol
./scripts/test-mac-signing.sh            # Which certificate a Mac build is signed with, and the way back to none. Also in CI
./scripts/test-mac-file-drop.sh          # File drops reach the receiving Mac window in pasteboard order. Also in CI
./scripts/test-mac-notice.sh             # Notices above the player bar, their action and outline. Also in CI

# Add --ios to run these with UIKit on this Mac
./scripts/test-player.sh               # Artwork, buttons, and scrubbing (Mac needs cua-driver)
./scripts/test-worker.sh               # 100,000 messages per batch, in order and exactly once
./scripts/test-together.sh             # Navigation, controls, dragging, Undo, and a worker
./scripts/test-pidesk-s2.sh            # Detail on request, tabs over the inspector as it slides, bare and secret areas, lists while typing, pictures, notifications. Also in CI
./scripts/test-pidesk-s3-richtext.sh   # Markdown, code and diffs: selecting, Copy, Services, links, find, streaming. --ios runs it with UIKit. Also in CI
./scripts/test-v080-chat-and-cards.sh  # Cards, and a chat: following the end, composer, completions, questions, find, copying, 0 Hz at rest. --ios runs it with UIKit. Also in CI
./scripts/test-v080-canvas-and-fixes.sh # Canvases on a page, a cover and in the inspector: pictures, buttons, drags, 0 Hz at rest. Mac: keep_detail, an inspector turned round as it slides, Cmd+C for drawn text. --ios runs it with UIKit. Also in CI

./scripts/test-now-playing.sh          # The iPhone's full player, with UIKit on this Mac
./scripts/test-ios-sidebar-interactive.sh # The iPad's sidebar with pinned cards, folders and drags. --udid runs it on a simulator. Also in CI

# Dev loop (use --skip-ios without a simulator)
./scripts/test-dev-host-dirfd.sh       # Headless dev host directory swaps, symlinks, state saves and control-plane requests
./scripts/test-dev-loop.sh
./scripts/test-dev-git.sh              # An app that takes BloodKit from Git
./scripts/test-v080-record-and-act.sh  # Clicks, drags, recordings and typed drafts in a real Mac app. Or one part: act, drafts or look. Also in CI
```

- The Catalyst host test adds two pages to a wide split detail. It also opens three pages from a compact root,
  once with separate page surfaces and once with a single canvas. On the first main-queue turn after each change,
  the full stack must be present with no transition in progress. Back reveals one page at a time after split
  collapse and on the compact multi-surface stack. The test forces compact traits without simulating the iPhone Duo
  hinge or the timing of a device resize.
- Pass `--ref REV` to `test-ios-page-stack.sh`, `test-ios-form-look.sh`, `test-mac-scroll-together.sh`, or
  `test-mac-empty-state.sh` to compare an older revision.
- `test-ios-page-stack.sh` also accepts `--reference` for UIKit alone.
- `test-ios-form-look.sh` accepts `--cost` to count instructions.
- If a long-running accessibility reader suddenly reports `-25204` for a working Mac app, check for a reused process ID
  and relaunch the test app.
