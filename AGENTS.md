# BloodKit

AppKit and UIKit own behavior and structure. Use native shells and controls through the declarative API. Never draw imitations of system chrome or standard controls: bars, scroll views, switches, text fields, sheets, alerts. Content of your own is welcome on a canvas. Metal renders content and BloodKit schedules frames.

The built-in views (lists, tables, forms, chat) are optional: any view can draw its own Metal canvas (`p.canvas`, `d.canvas`, `c.canvas` or `s.canvas`) while navigation, sidebar, toolbar and sheets stay native, and `docs/LOW_LEVEL_API.md` gives full control of the window when needed.

## Start

Use the compiler pinned in workspace.blood. Add ~/.blood/bin and /opt/homebrew/bin to PATH. One build at a time per workspace.

- `./bin/bk doctor` checks the toolchain and simulators (`--fix` repairs what it can); `./bin/bk warmup` builds the host caches and boots a simulator so the first build is quick.
- `./bin/bk api` is the member index (`docs/llms.txt`); `./bin/bk api show p.virtual_list Db.tx UiTextLayout` prints signatures, their `///` docs and type fields. Short names are the ones the docs use, such as `cv.image` (canvas), `g` and `i` (grids), `a` (player bar), `n` (Now Playing), `b` (button row) and `w` (worker).
- `./bin/bk new <Name> <bundle-id> <dir>`, in the BloodKit repository, makes an app. `--accent RRGGBB[,DARK_RRGGBB]` and `--background-audio` set those in its `bk.json`.
- `./bin/bk recipe list [words]` lists or searches verified idioms; `./bin/bk recipe show <id>` prints one (code only, no tests). In this repo pass `--app examples/rows100k` to dev/look; `examples/notes` is a whole app.
- `./bin/bk dev mac|ios` reloads on saves. While it runs, `./bin/bk a11y` outlines the screen, `./bin/bk inspect [ID|REF]` gives JSON with bounds, `./bin/bk act tap|type|scroll` drives it by ref, ID or unique label without focus; on Mac also `click` and `drag` (real mouse events, sidebar and toolbar included) and `--record OUT.png` (each changed frame).
- `./bin/bk look mac|ios` makes contact sheets (`look mac --surface sheet|popover` takes that one alone); `./bin/bk audit` finds clipped, overlapping, unnamed, tiny or pale controls without a window (`--craft` finds what Apple's own apps wouldn't do, `--beauty` both with a score; `--stress` adds long, right-to-left, high-contrast and largest text; `--store` checks what App Review would refuse).
- `bk look --scene NAME` opens a screen directly: declare `init_win() -> Win needs { std.sys.Env }` and read `std.sys.Env.var("BK_LOOK_SCENE")` there. `bk recipe show scene-fixtures` answers its requests from files; `bk look mac --record` shows motion.
- `./bin/bk plan check` checks a `ui_spec.json` before you write code; `./bin/bk verify --plan` shows what verify would run; `./bin/bk mcp` serves these tools without a shell.
- `./bin/bk scorecard` grades an app in an isolated copy; `./bin/bk upgrade [--dry-run]` merges a newer BloodKit into an app and rolls back if `bk check` fails; conflicts stay as markers for `--continue` or `--abort`; `./bin/bk ship mac|ios [--dry-run]` audits, signs and packages a release.

Hidden flags: `bk run mac --background` (also `BK_BACKGROUND=1` / app arg `--bk-background`) launches focusless; `bk dev mac --background|--foreground` selects it in dev; `bk dev --once` builds, waits for the first frame and stops; `BK_DEV_WARN=0` mutes dev ID warnings; `--bk-tiled-scroll` (`BK_TILED_SCROLL=1`) opts into tiled Mac scrolling; `--bk-scroll-log` (`BK_SCROLL_LOG=1`) logs scroll geometry; add Mac frameworks app-locally with `macos: Link { frameworks: [...] }` in package.blood's Ffi, never in vendor/bloodkit.

## Taste (what Apple's apps keep to)

A toolbar holds at most 5 items; from 4, put the less-used ones in `p.toolbar_menu`. Exactly one `.Primary`, declared last, for the page's confirmation or single main action; never for Add or Delete (`.Plain`). Outline symbols only; word labels only for Edit, Done, Cancel, Save and Select. On a detail page: a hero picture only for one media entity; form sections hold fields and values; the item's action is a toolbar `.Primary`, a button in `p.header`, or one filled button in an untitled section of its own, which has no box. Never among fields, nor under a section title. Call `d.keep_detail()` on every list+detail destination, so the Mac inspector stays as the person left it. Empty data: `empty_state` (a noun title of 2–5 words, one sentence of 4–14 words, a button of at most 3 words that says what it does). Filtered to nothing: `no_results`, no button. Sidebar: at most 8 places, 3 headings and 20 letters a name, never the app's name. Run `./bin/bk audit --beauty` before calling a screen done.

## Write the app

Keep shared Data, per-window Win, Msg, init_data, init_win and on in state.blood; describe the UI in draw.blood. BloodKit generates entry points. Add work only for a background worker.

- Keep draw idempotent (a binding can redraw before presentation); handle effects in on.
- Give controls stable IDs unique in their container; key virtual rows by item identity.
- Use app/fx formatters for dates, currency and numbers. Give canvases and icon buttons real accessibility labels; check tints in both appearances.
- Use `.to_u64()` etc. instead of `as` casts. Pass `mut` at call sites except on method receivers. Clone borrowed strings you store.
- Pass closures directly as arguments; never store or forward them into another inline function.

## Before finishing

Run `./bin/bk lint`, `./bin/bk test` and `./bin/bk check`; `./bin/bk verify --json` gives one compact verdict (exits 0, 1, 2, 3, 75, 124). `bk check --sweep --json` shows errors hidden behind the first. All support `--json`. Where `draw` cost or a directional symbol is intended, put `// bk-lint: allow <rule>` on that line or the one above, such as `// bk-lint: allow draw-sort`. For UI changes verify Mac and iPhone, including Duo folded and open, both orientations where supported, dark mode and large text.
