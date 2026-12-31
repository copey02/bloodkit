# Floating Tab Bar

Cove is a four-stop tour of the [Headlands print](../composer/Headlands.jpg).
Tap a destination or scrub across the bar. The lens follows your finger while
the picture stays still. Release to change views. Move away from the bar or
press Escape to cancel. Try the trip from Coast to Sunset in Split.

| Layout | Shortcut | Behavior |
| --- | --- | --- |
| Labels | **1** | Symbols and captions inside a floating pill |
| Icons | **2** | A shorter pill with accessible names and hover titles |
| Split | **3** | The last destination gets its own round lens |

Use the arrow keys or **R** to move between destinations. On the web,
Home and End move to the first and last tab. The photo button accepts a
local picture. Dropping an image works too. The demo keeps it on the device.

## Run Cove

From the repository root, use Blood 0.0.25, Python 3 and `wasm-ld`. Apple
builds also require Xcode and the Metal toolchain.

The builder reads the shared renderer in `prototypes/toast`. For parallel
review before Relay lands, it can also read those seven files from local
Git commit [72eabc7](https://github.com/copey02/bloodkit/tree/72eabc7e4c0165120e4bd45d4b083a088dde0143/prototypes/toast).
A shallow checkout without either source needs `git fetch origin feat/glass-toast` once.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 prototypes/tab-bar/build.py web
open build/tab-bar/TabBar.html

python3 prototypes/tab-bar/build.py mac
open build/tab-bar/native/build/Cove.app

python3 prototypes/tab-bar/build.py ios
# Choose a booted simulator using ./bin/bk doctor.
xcrun simctl install "$UDID" build/tab-bar/native/build/ios-sim/Cove.app
xcrun simctl launch "$UDID" dev.bloodkit.cove
```

Both `TabBar.html` and the 532 px high `Inline.html` embed the photo,
Wasm, WebGPU shader and software renderer. They work offline. Start the page
with `?v=2` or `?v=3` to switch layouts, or `?canvas` for software rendering.

## Use the Blood component

Add [core](core) to the workspace and depend on `tabbar`. Keep a bar per
window. Configure it with the expression from **Copy style**. Supply the
usable viewport in points and elapsed milliseconds. Schedule frames while
`moving` is true. Request a new frame after input, style or size changes.

```blood
let bar = tabbar.Bar.new(4u32, 0u32)
bar.configure(tabbar.Style { layout: .Split, material: .Clear, accent: 0x329DFFu32 })
let view = tabbar.View { width: 390.0, height: 720.0 }
bar.advance(view, 0.0)
let first = bar.track.cell(0u32)
let _ = bar.input(tabbar.Pointer { phase: .Down, x: first.x, y: first.y, ms: 0.0 })
let last = bar.track.cell(3u32)
let _ = bar.input(tabbar.Pointer { phase: .Move, x: last.x, y: last.y, ms: 92.0 })
bar.advance(view, 16.0)
let changed = bar.input(tabbar.Pointer { phase: .Up, x: last.x, y: last.y, ms: 104.0 })
assert(changed && bar.selection.active == 3u32)
```

Use `highlight()` for the provisional icon, `selection.active` for the
committed screen, and `track.hit(i)` for the accessible target. `select(i)`
also handles keyboard or accessibility activation. Input coordinates are
absolute within the viewport. Use `view.rtl` if your host draws in physical
coordinates. BloodKit mirrors its canvas automatically.

With less room the bar first rejoins the final item and hides captions as
needed. If even 44 points per item or 44 points of height are unavailable,
`track.count` becomes zero. Supply fewer destinations or an overflow menu
in that case. The bar never silently removes just one destination.

## Hosts and materials

- [Apple](apple/draw.blood) uses an AppKit or UIKit window, native toolbar,
  sheet and color picker. BloodKit paints the symbols and text. The canvas
  exposes one selectable region per destination. The build stages its Metal,
  photo meter and input hooks only in `build/tab-bar/native`.
- [Web](web/tabs.js) uses a roving tab stop, pointer capture and an
  `onSelect(index)` callback. The [Wasm bridge](web/bridge.js) leaves the
  backdrop still unless the host opts into Cove's [photo tour](example/src/scene.blood).
- [Stock Blood UI](compat/src/tabs.blood) can replace `ui.kit.tabs` with
  `glass.tabs` at the same call site. It keeps the indexed keys, captured
  callback and underline variant. The stock renderer supplies its own
  label-only glass. The custom optical pass and live scrub need the
  BloodKit or web host.

The plate and selected lens independently sample the original photograph.
They share [Relay's optics](https://github.com/copey02/bloodkit/blob/72eabc7e4c0165120e4bd45d4b083a088dde0143/prototypes/toast/GLASS.md) for refraction, subtle channel
separation, highlights and a soft shadow. The two-row layout extends the
contrast correction behind both the icon and caption. A host displaying live
content must also refresh the backdrop and brightness sample.

Clear starts at 5% tint and 1.5 pt blur. Regular uses 20% and 9 pt. Tinted
uses 28% and 4 pt with the lens color. The controls accept zero overrides.
Reduced motion preserves direct tracking. Reduced transparency or increased
contrast uses solid surfaces. Playback speed and appearance belong to the host.

## Verify

```sh
python3 prototypes/tab-bar/build.py test
# Requires Playwright and locally installed Chrome.
node prototypes/tab-bar/tests/browser.cjs

python3 prototypes/tab-bar/build.py apple
cd build/tab-bar/native
blood check --all-errors && blood lint cove && blood test cove
./bin/bk lint && ./bin/bk check
./bin/bk audit && ./bin/bk audit --stress
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The test build runs the Blood and Wasm suites, checks the stock UI adapter
and compiles an expression copied out of the real Wasm module. Browser tests
run both renderers offline and sample the glass under the hidden glyphs on
sea, sky, light, dark and striped backdrops.
