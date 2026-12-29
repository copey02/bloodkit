# BloodKit

AppKit and UIKit own behavior and structure. Use native shells and controls through the declarative API. Never draw bars, scrolling, switches, text fields, sheets or alerts yourself. Metal renders content and BloodKit schedules frames.

## Start

Use the compiler pinned in workspace.blood. Add ~/.blood/bin and /opt/homebrew/bin to PATH. Run one build at a time per workspace.

- Run ./bin/bk doctor for toolchain and simulator checks.
- Run ./bin/bk api for the member index, also in docs/llms.txt.
- Run ./bin/bk api show p.virtual_list r.on_tap fx.undo for exact signatures.
- Search docs/API.md for examples and behavior. Use docs/LOW_LEVEL_API.md for RenderContext, media and native events. In the repository, see docs/TESTING.md for harnesses.
- Run ./bin/bk dev mac or ./bin/bk dev ios for live reload. In this repo add --app examples/rows100k. See ./bin/bk help for other commands.
- While ./bin/bk dev runs, ./bin/bk a11y prints what is on screen with a ref for each control, ./bin/bk inspect [ID|REF] gives it as JSON with bounds, and ./bin/bk act tap|type|scroll gives input by id or ref without taking focus.
- Run ./bin/bk look ios or ./bin/bk look mac for light, dark and large text contact sheets, and ./bin/bk audit to find clipped, overlapping, unnamed, too small or too pale controls and text without a window.

## Write the app

Keep shared Data, per-window Win, Msg, init_data, init_win and on in state.blood. Describe the UI in draw.blood. BloodKit generates entry points. Add work only for a background worker.

- Keep draw idempotent. A binding change can redraw before presentation. Handle effects in on.
- Give controls stable IDs unique in their container. Key virtual rows by item identity.
- Use app or fx formatters for dates, currency and numbers. Give canvases and icon buttons meaningful accessibility labels. Check custom tints in both appearances.
- Use numeric conversion methods such as .to_u64() instead of as casts. Pass mut explicitly at call sites except on method receivers. Clone borrowed strings when storing them.
- Pass closures directly as arguments. Never store them or forward them into another inline function.

## Before finishing

Run ./bin/bk lint, ./bin/bk test and ./bin/bk check. All three and doctor support --json. For UI changes, verify Mac and iPhone, including Duo folded and open, both orientations where supported, dark mode and large text.
