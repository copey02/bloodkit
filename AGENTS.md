# BloodKit

AppKit and UIKit own behavior and structure. Use native shells and controls through the declarative API. Never draw bars, scrolling, switches, text fields, sheets or alerts yourself. Metal renders content and BloodKit schedules frames.

## Start

Use the compiler pinned in workspace.blood. Add ~/.blood/bin and /opt/homebrew/bin to PATH. One build at a time per workspace.

- `./bin/bk doctor` checks the toolchain and simulators.
- `./bin/bk api` is the member index (`docs/llms.txt`); `./bin/bk api show p.virtual_list r.on_tap fx.undo` prints signatures.
- `./bin/bk recipe list` lists 17 verified idioms; `./bin/bk recipe show <id>` prints one (code only, no tests). In this repo pass `--app examples/rows100k` to dev/look.
- `./bin/bk dev mac|ios` reloads on saves. While it runs, `./bin/bk a11y` outlines the screen, `./bin/bk inspect [ID|REF]` gives JSON with bounds, `./bin/bk act tap|type|scroll` drives it without focus.
- `./bin/bk look mac|ios` makes contact sheets; `./bin/bk audit` finds clipped, overlapping, unnamed, tiny or pale controls without a window.

Hidden flags: `bk run mac --background` (also `BK_BACKGROUND=1` / app arg `--bk-background`) launches focusless; `bk dev mac --background|--foreground` selects it in dev; `bk dev --once` builds, waits for the first frame and stops; `BK_DEV_WARN=0` mutes dev ID warnings; `--bk-tiled-scroll` (`BK_TILED_SCROLL=1`) opts into tiled Mac scrolling; `--bk-scroll-log` (`BK_SCROLL_LOG=1`) logs scroll geometry; add Mac frameworks app-locally with `macos: Link { frameworks: [...] }` in package.blood's Ffi, never in vendor/bloodkit.

## Write the app

Keep shared Data, per-window Win, Msg, init_data, init_win and on in state.blood; describe the UI in draw.blood. BloodKit generates entry points. Add work only for a background worker.

- Keep draw idempotent (a binding can redraw before presentation); handle effects in on.
- Give controls stable IDs unique in their container; key virtual rows by item identity.
- Use app/fx formatters for dates, currency and numbers. Give canvases and icon buttons real accessibility labels; check tints in both appearances.
- Use `.to_u64()` etc. instead of `as` casts. Pass `mut` at call sites except on method receivers. Clone borrowed strings you store.
- Pass closures directly as arguments; never store or forward them into another inline function.

## Before finishing

Run `./bin/bk lint`, `./bin/bk test` and `./bin/bk check`; `./bin/bk verify --json` gives one compact verdict (exits 0, 1, 2, 3, 75, 124). All support `--json`. For UI changes verify Mac and iPhone, including Duo folded and open, both orientations where supported, dark mode and large text.
