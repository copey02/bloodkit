# Trellis

A four-column Control Center prototype. The same Blood state, geometry and targets drive a generated Apple app and an offline browser workbench.

![Trellis with a lifted brightness lens](captures/webgpu-dark-brightness.png)

## Try it

Run from this directory with Blood 0.0.25, Python 3 and Node on PATH.

```sh
python3 -B build.py web
open ../../build/glass-control-center/Controls.html
open ../../build/glass-control-center/Inline.html
```

Controls fills the window. Inline provides a 556 px host. Each embeds its own import-free Wasm, shaders and underwater artwork. Add `?renderer=canvas` to force software rendering. The builder also emits Glint.mjs and Glint.css for the host adapter.

- The top-left module toggles Wi-Fi, Bluetooth, AirDrop and Personal Hotspot. The player cycles three local tracks with original miniature covers.
- Tap Focus to enable or disable the selected mode. Use the chevron to choose Do Not Disturb, Work or Sleep. Escape closes the picker without changing the mode. Stage Manager and Screen Mirroring are independent.
- Drag brightness or volume to lift the glass thumb. The glyph reflects the preview value. Try the arrow keys, Home and End with a slider focused.
- The bottom row toggles Light and Dark and cycles Regular, Fully Tinted and Ultra Clear. The browser host shows an opaque marine collection card when space permits.

Controls light up as the pointer goes down and act on release. Slide off to
cancel. Symbols without a caption show a name after half a second under the
pointer, then at once for their neighbors. Toggles, the Focus picker and track
changes ride critically damped springs that can turn around midway.

| Key | Action |
|---|---|
| Tab, Shift-Tab | Next or previous control, with a ring |
| Arrows | The nearest control on that side. On a slider, change its value |
| Return, Space | Press |
| Home, End, Page Up, Page Down | Slider limits and larger steps |
| Escape | Close the Focus picker |

Keyboard changes land at once. Reduce Motion removes all travel and keeps the
press highlight.

Everything is simulated locally. The demo does not change system settings, discover devices, start audio playback or connect to a network.

## Layout and rendering

The builder reads [Glint](../glass-controls/) and its dependencies and adds Trellis in the ignored build directory. The generated app retains the internal package name glint with the display name Trellis and bundle ID dev.bloodkit.trellis. There are no changes to the installed BloodKit runtime.

The grid uses two half-width modules above the four quick controls. Short panes move both sliders onto one row. The panel stays in a single pane and hides when the safe area cannot fit three 44-point transport targets in a half tile or is less than 254 points tall. Native hosts estimate a 12-point hinge at the unfolded viewport midpoint. Web hosts use the reported viewport segments.

## Reproduce the checks

```sh
python3 -B build.py test
npm install --prefix ../../build/glass-control-center/tools playwright pngjs
export NODE_PATH="$PWD/../../build/glass-control-center/tools/node_modules"
node tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.
```

The test builder runs Blood checks, lint and unit tests. The Wasm sweep checks every target size and overlap, drawn bounds, both fold axes, input dispatch, independent instances and zero imports.

The Chrome suite runs offline on WebGPU and Canvas in Light and Dark. It checks activation, keyboard input, drag previews, RTL, increased contrast, compact viewports and simulated folds. It compares the visible card interior and the full photo and card with glass hidden across all three clarity settings. It checks for changes in the visible glass separately. The [60 captures](captures/) include a pressed tile, a name, both sliders during scrubbing, the picker, playback and device layouts.

With Xcode and Metal installed, use the following commands for the generated app.

```sh
python3 -B build.py apple
cd ../../build/glass-control-center/native
./bin/bk check
./bin/bk lint
for scene in default clear tinted focus focus-clear focus-tinted \
    sleep sleep-clear name name-clear music; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

The stress audit reports controls without text measurements. Native bk look, Metal pixel comparison, simulator rotation and fold transitions, and VoiceOver traversal still require an unlocked session.
