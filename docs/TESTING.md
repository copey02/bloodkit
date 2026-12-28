# Testing BloodKit

Repository-level native test harnesses for working on BloodKit itself. Generated apps created with `./bin/bk new` omit
these harnesses and use `./bin/bk test` and `./bin/bk check` instead.

Always put Blood and Homebrew on `PATH`:

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
```

## Main check suites

```sh
./bin/bk check              # Type checks, unit tests, native hosts (all 3 SDKs), shaders, text wrapping, dev host (no windows)
./bin/bk check --mac        # Background AppKit windows and pixel tests
./bin/bk check --ios        # iOS build cache and UIKit host tests on this Mac
./bin/bk check --all        # All three groups, without a simulator
```

The repository defaults to `examples/rows100k` for `./bin/bk build` and `./bin/bk run`. Pass `--app`, `--name`, and
`--bundle-id` for a different example (`examples/log` or `examples/player`). For `./bin/bk dev` inside the repository,
always pass `--app` (e.g. `./bin/bk dev mac --app examples/rows100k`).

CI retries jobs that never got a hosted runner. To turn that off, run `gh workflow disable retry-runner-timeout.yml`.

## Look at an app

```sh
./bin/bk look ios --app examples/log --name Log --bundle-id dev.bloodkit.log   # build/look/contact-sheet.png
```

Builds with the dev flags, starts the app in the simulator, and puts light, dark and the largest text side by side in one
labeled PNG. It takes the iPhone that `bk run ios` takes, and an iPhone Duo too if one is installed, in its current fold.
`--udid` limits it to one simulator and `--duo-udid` adds a second. The simulators stay on and get their appearance and
text size back, also after an error or Ctrl+C. `--scene NAME` starts the app with `BK_LOOK_SCENE=NAME`: `AGENTS.md` shows
how an app reads it. `scripts/test-bk-cli.sh` tests all this without a simulator.

If a simulator doesn't report its appearance or text size, `bk look` stops before it changes anything there. If one can't
be given back, it tries again as it ends and exits with an error. One look runs at a time for each user, whatever their
`TMPDIR`: the lock is `~/Library/Caches/bloodkit/look.lock`.

`scripts/gen-entry.sh` provides `std.sys.SystemEnv` while `bk_ios_app_open` runs, in every iOS build, releases too. So
`init_data()` and `init_win()` can read environment variables with `needs { std.sys.Env }`. `draw` and `on` run in
`bk_ios_app_tick`, which doesn't provide it, and neither does this reach a worker: `work` gets only what its own `needs`
names. Keep what they need from the environment in `Data` or `Win`.

## Focused test scripts

Run these from the repository root. For UIKit tests marked `--mac`, omit the flag to target a booted iOS Simulator.

```sh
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
./scripts/test-mac-tiled-jumps.sh      # Reports SKIPPED if it cannot find free screen space
./scripts/test-mac-varied-rows.sh
./scripts/test-mac-scroll-together.sh  # Check that text and controls move together
./scripts/test-mac-focus.sh            # Text fields, caret, and Tab
./scripts/test-mac-empty-state.sh      # Long empty-state text, list headers, and VoiceOver headings
./scripts/test-mac-toolbar.sh          # Toolbar buttons with and without a symbol
./scripts/test-mac-file-drop.sh        # File drops reach the receiving Mac window in pasteboard order. Also in CI
./scripts/test-mac-notice.sh           # Notices above the player bar, their action and outline. Also in CI

# Add --ios to run these with UIKit on this Mac
./scripts/test-player.sh               # Artwork, buttons, and scrubbing (Mac needs cua-driver)
./scripts/test-worker.sh               # 100,000 messages per batch, in order and exactly once
./scripts/test-together.sh             # Navigation, controls, dragging, Undo, and a worker

./scripts/test-now-playing.sh          # The iPhone's full player, with UIKit on this Mac

# Dev loop (use --skip-ios without a simulator)
./scripts/test-dev-host-dirfd.sh       # Headless dev host directory swaps, symlinks and concurrent state saves
./scripts/test-dev-loop.sh
./scripts/test-dev-git.sh              # An app that takes BloodKit from Git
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
