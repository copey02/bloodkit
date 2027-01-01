# Solstice

Pick one date and time or a range with two independent times. Solstice uses
[Meridian](../date-picker) for Gregorian dates, month paging, bounds and
selection. One Blood state machine builds the visible marks, glass lenses,
hit areas and accessibility labels for Metal and the browser.

## Try it

Use the Blood version pinned in the repository. From the repository root, run

```sh
python3 -B prototypes/glass-date-picker/build.py web
open build/glass-date-picker/Solstice.html
```

Both `Solstice.html` and the 556 px tall `Inline.html` work offline. To try
the software renderer even on a WebGPU machine, add `?renderer=canvas` to
the URL. The style button changes the refraction, blur, tint, radius, accent,
motion, week start and time-of-day lighting. **Copy Blood style** exports a
`solsticekit.Style` literal.

On a Mac with Xcode and the Metal toolchain, choose a native target.

```sh
python3 -B prototypes/glass-date-picker/build.py mac
python3 -B prototypes/glass-date-picker/build.py ios
```

The `apple` target stages a standalone app and compiles its shaders without
launching a window. Use this target to select an individual simulator.

```sh
python3 -B prototypes/glass-date-picker/build.py apple
cd build/glass-date-picker/native
./bin/bk run ios --udid "$UDID" --resource "$PWD/media"
```

## Interaction

- In **Date** mode choose a day. On touch screens, swipe horizontally across
  the grid to page through months. In **Range** mode, drag in either direction
  or choose two days, paging between them if necessary. Hover previews the
  pending range. The connecting pill follows the two ends across week rows.
- Open the month heading to choose a month. The same two arrows now change the
  year. Escape returns to the original month, while Done keeps the page.
- Select a date above the clock to edit that end. Drag hours or minutes up and
  down, tap an adjacent number, or tap the center to show twelve choices.
  The minute grid uses five-minute steps. The wheel reaches every minute.
  Hours, minutes and AM/PM wrap independently.
- Today and Tomorrow preserve the mode. **This Weekend** selects Saturday and
  Sunday, including the current weekend on Sunday. **Next Week** selects the
  next seven-day week using the configured start day. Both switch to Range.
  A preset must fit entirely inside the inclusive limits.
- **Apply** saves the draft. An incomplete range or an end earlier than its
  start on the same day disables Apply. **Clear** stages an empty selection.
  Escape dismisses an inner chooser first, then discards the draft. Activate
  the saved summary to edit again.

| Key | Action |
| --- | --- |
| Tab / Shift+Tab | Move between controls, with one stop per grid |
| Arrows | Navigate cells or adjust a wheel. Left and right switch wheels |
| Home / End | First or last cell in the row, or the limits of the wheel |
| Page Up / Page Down | Previous or next month, year or week. On a wheel, change by five |
| Digits | Enter an hour from 1–12 or a minute from 00–59 |
| Return / Space | Activate the focused control |
| Command+Return | Apply when available. The browser also accepts Ctrl+Enter |
| Escape | Go back or discard changes |

## Use the Blood model

Keep a `Picker` per window or control. Supply a local day and, optionally, a
saved value and inclusive limits. An invalid replacement returns false and
leaves the selection untouched.

```blood
let view = contextmenu.View { width: 820.0, height: 540.0 }
let picker = solsticekit.Picker.new(datepick.parse("2028-02-28"))
let model = solsticekit.Model {
    today: "2028-02-28", low: "2028-02-01", high: "2028-03-31",
    value: solsticekit.Value { start: "2028-02-28", start_time: 570i32 },
}
assert(picker.replace(model))
picker.configure(solsticekit.Style { accent: 0xFFCF92u32, monday: true })
let first = picker.frame(view)
assert(first.targets.len() > 0u64)
let action = picker.handle(.Activate("tomorrow"))
assert(action == "preset" && picker.draft().start == "2028-02-29")
assert(picker.handle(.Activate("apply")) == "apply")
assert(picker.saved.start == "2028-02-29")
```

Call `frame(view, elapsed_ms, reduced_motion)` before routing input and after
changes. Render the returned `glasscontrols.Frame` and request another frame
while `moving` is true. Pass pointer events, keys and accessibility actions to
`handle`. Consume `take_announcement()` once per event. The sample
[Apple adapter](apple/draw.blood) shows how the app draws the frame and
passes native input back to Blood.

Dates are ISO calendar days in years 0001–9999. An empty string means no date.
A single selection leaves `end` empty. `start_time` and `end_time` are integers
from 0 through 1439 in local wall-clock minutes after midnight. The host owns
the time zone and any daylight-saving ambiguity. The sample uses English
labels and a 12-hour clock. Set `today` from your app clock when replacing
the model. Apple refreshes it on draw and the browser demo reads it at mount.

## Embed on the web

The web build emits `Solstice.mjs` with the import-free Wasm engine embedded,
plus `Solstice.css`. Serve both from your application. Give each picker a
positioned host with an explicit size. The host below fills the available width.

```html
<link rel="stylesheet" href="./Solstice.css">
<div id="booking" style="position:relative;height:720px"></div>
<script type="module">
  import { mountSolstice } from "./Solstice.mjs";

  const picker = mountSolstice(document.querySelector("#booking"), {
    label: "Booking dates",
    image: "./Coast.jpg",
    model: {
      today: "2028-02-28",
      value: {
        range: true, start: "2028-02-29", end: "2028-03-03",
        start_time: 570, end_time: 1080
      }
    },
    style: { daylight: false, accent: 0xFFD49A },
    onApply(value) { console.log(value) }
  });
</script>
```

Use an image from your app or one that permits cross-origin reads. The demo
photo is embedded only in the two HTML files. Omit the image to use an opaque
material. The web renderer samples this image, so DOM content behind the
host is outside the glass pass. The renderer defaults to WebGPU when available
and falls back to Canvas. To select Canvas explicitly, pass
`renderer: "canvas"` at mount.

- `snapshot()` returns the saved `value`, live `draft`, focus and commit state.
  A bubbling `datechange` carries the saved value in `detail` on Apply.
- `replace(model)` resets the draft from an application value. Include
  `opened: false` for a compact summary. `configure(style)` sets a whole
  style, with defaults for omitted properties.
- `update({ image, scale, hinge, reduced, opaque, rtl })` changes host options.
  A hinge is an optional rectangle in CSS pixels with `x`, `y`, `w` and `h`.
  The picker respects reduced motion, increased contrast and reduced
  transparency when the platform reports those preferences.
- `close()` releases observers, listeners, canvases and the Wasm handle.
  `createSolstice(model)` exposes the underlying engine for another renderer.

## Fit and integration

Provide at least 188 × 364 points or CSS pixels, or 534 × 286 in a wide host.
Short or narrow hosts show a week at a time. Tap a date stamp to open the
clock, or the bolt to reach quick dates when the four pills would not fit.
On a spanning display the calendar and time controls can occupy separate
panes. If they cannot fit separately, leave room in one pane for the minimum
size. Changing the layout keeps the draft and cancels unfinished drags.

This prototype lives outside the published package. `build.py` stages the
shared modules under `build/glass-date-picker/`. It uses Meridian's date logic,
Folio's geometry and Glint's glass surfaces and input types. AppKit and UIKit
own the window, native settings sheet, accessibility and platform events.
The generated Apple app uses Glint's Metal passes. The browser uses the same
Blood layout and value logic, with a DOM grid and range inputs providing
keyboard and accessibility semantics. The original coastal background in
`art/Coast.jpg` is generated demo artwork. Hosts supply their own artwork.

## Verification

Run one build at a time in each workspace. The browser test expects Playwright
on Node's module path and a local Chrome installation.

```sh
python3 -B prototypes/glass-date-picker/build.py test
node prototypes/glass-date-picker/tests/browser.cjs
python3 -B prototypes/glass-date-picker/build.py apple
cd build/glass-date-picker/native
blood test solstice
./bin/bk check
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The Wasm tests check hit areas, fold clearance, calendar dates over a
400-year cycle and independent controls. The browser tests open both demos
offline, compare rendered pixels and exercise mouse, touch, keyboard, style
export, assistive activation and teardown. For Apple interaction testing,
try dragging back across a week, unfolding while editing the end time,
rotating the display, then applying and reopening the saved value. Check the
spoken start and end times and try the largest text size with increased contrast.
