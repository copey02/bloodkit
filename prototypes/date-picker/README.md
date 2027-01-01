# Meridian · Date Picker

A glass date picker with single dates, inclusive ranges and a month chooser.
Try the same calendar in an AppKit or UIKit window, in an offline browser,
or inside a stock Blood `ui.View`. The picker lives in this prototype.
Building it leaves the installed BloodKit package and examples alone.

## Try it

Use Blood 0.0.25. Run these commands from the BloodKit checkout.

```sh
python3 prototypes/date-picker/build.py web
open build/date-picker/DatePicker.html

python3 prototypes/date-picker/build.py mac
open build/date-picker/native/build/Meridian.app

python3 prototypes/date-picker/build.py ios
xcrun simctl install booted build/date-picker/native/build/ios-sim/Meridian.app
xcrun simctl launch booted dev.bloodkit.meridian
```

The Apple builds require Xcode and its Metal toolchain. Use a simulator
UDID in place of `booted` if more than one device is running. The web
build also writes `build/date-picker/Inline.html` for embedding. Both
HTML files include the photo, shader and Wasm module. They work offline.

- **Single** selects one day. **Range** accepts two taps in either order
  or a drag across weeks. Tap the same day twice for a one-day range.
  Page to another month between taps for a longer range.
- Tap the heading to choose a month. The arrows now change the year.
  In Single, swipe horizontally on the day grid to change months.
- **Apply** commits the draft and collapses the picker. Tap the resulting
  date to reopen it. **Clear** followed by **Apply** saves an empty value.
  Escape first leaves the month chooser, then discards edits. A click on
  the background dismisses the whole picker.
- Use the sliders to set material, tint, blur, refraction, motion, width,
  corner radius, day shape, accent and week start. **Copy style** exports
  a Blood `datepick.Style`. The photo button accepts a local backdrop.
  Web and Mac also accept a dropped image.
- The Apple toolbar has a **Selection** menu. On Mac and web, **1** and
  **2** switch modes. Use arrows to move, Home and End for row edges,
  Page Up and Page Down for the previous and next page, and Return to
  select. On web, focus the grid first. Shift with Page Up or Page Down
  moves by a year on the day grid. On Mac, **M** toggles the month
  chooser, **T** selects today and **⌘ Return** applies the draft.

## Use the model

[The core](core/src/picker.blood) has no platform imports. Supply the
host's local calendar day. Values are Gregorian days since 1970-01-01.
They have no time of day or UTC offset. `parse` and `iso` convert
between day numbers and ISO dates in years 0001 through 9999.

```blood
let today = datepick.parse("2028-02-28")
let p = datepick.Picker.new(today, .Range)
p.style = datepick.Style { monday: true, accent: 0x006AE3u32 }
assert(p.limit(today, datepick.parse("2028-03-31")))
assert(p.act(.Open))
assert(p.act(.Choose(today)))
assert(p.act(.Choose(datepick.parse("2028-03-01"))))
assert(p.draft.length() == 3i32 && p.value.length() == 0i32)
assert(p.act(.Apply))
assert(p.value.length() == 3i32)
```

Keep one picker per field. `value` holds the last applied span, `draft`
holds edits and `shown()` includes the current hover or drag. A single
day has equal endpoints. An empty span uses `datepick.NONE` for both.
A pending range has only a start and cannot be applied. Use
`set_value(Span)` to load an existing value. Invalid dates, reversed
spans and bounds that would invalidate the saved value are rejected.
Both limits are inclusive.

[Layout](core/src/layout.blood) returns an outer frame in viewport points.
Every control inside it uses local coordinates. On short, wide screens
the actions move beside the calendar. The standard grid fits 44-point
targets in 320 × 396 points, or 506 × 296 in landscape. Constrained
embeds can shrink further. Pass elapsed milliseconds and the system's
motion preference to `advance`. Stop scheduling once it returns false.

## Hosts

- [Apple](apple/draw.blood) uses a generated app in
  `build/date-picker/native`. The staged
  [calendar attachment](apple/calendar.blood) adds one
  `CanvasScope.date_picker` with separately labelled, accessible targets
  for all enabled dates. Native navigation, photo selection and the
  customization sheet come from BloodKit. [Metal](apple/surface.blood)
  draws the plate and its contents. The builder installs the photo meter,
  key mappings and shader in the disposable app only.
- [Web](web/calendar.js) puts a DOM grid over a WebGPU or Canvas plate.
  [The Wasm bridge](web/bridge.js) creates independent handles with
  `pickerEngine(bytes)(today, range)`. Close the handle when unmounting.
  The demo dispatches `datechange` on `#demo` with `start`, `end` and
  `range` after Apply. Try `?v=2` to open in Range or `?canvas` to
  force the software renderer.
- [Stock Blood UI](compat/src/picker.blood) adds an inline control.
  Blood 0.0.25 lacks a stock `ui.kit.date_picker`. The adapter uses
  stock buttons, focus, glass and layout. It accepts taps, keyboard
  activation and completed range drags. Use a custom host for the
  photo-aware optics, live drag preview and animated page transitions.
  See [the headless example](compat/src/tests.blood) for a complete
  message loop.

```blood
glass.date_picker(mut v, "trip", p, .Light) { a => .Date(a) }
// In the update handler for .Date(a)
let _ = p.act(a, true)
```

The default Clear material has 5% tint and a 1.5-point blur. The builder
reuses the [Headlands print](../composer/Headlands.jpg),
[Relay optics](../toast/glass/optics.wgsl) and [Drift panel renderer](../popover/build.py).
The demos sample a still photograph. A host rendering a live scene
would need to refresh that backdrop. The Apple and browser hosts use
local date labels. The example's actions and stock adapter are in English.

## Verify

```sh
python3 prototypes/date-picker/build.py test
# Requires Playwright and Chrome with WebGPU.
node prototypes/date-picker/tests/browser.cjs

python3 prototypes/date-picker/build.py apple
cd build/date-picker/native
blood test meridian
blood lint meridian
./bin/bk lint
./bin/bk check
./bin/bk audit --engine native --no-cache
./bin/bk audit --engine native --stress --no-cache
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The model suite checks leap days, inclusive limits, cancellation,
range reversal and keyboard focus. The Wasm tests compare 400 years
of Sunday-first and Monday-first pages against a UTC reference, then
round-trip hit targets through the controller. The test build also
compiles an exported style and drives the stock adapter headlessly.
The offline browser suite exercises both renderers, checks contrast
under the glyphs and compares their output over four backgrounds.
