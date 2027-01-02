# Prism

A floating Liquid Glass view switcher and multi-select file filters. The workbench pairs a moving glass lens with an opaque photo-library card so the effect on the background and the host can be checked separately.

![Prism during a drag](captures/webgpu-dark-drag.png)

## Try it offline

Use Blood 0.0.25, Node and Python 3. From this directory run

```sh
python3 -B build.py web
open ../../build/glass-segmented-control/Segments.html
open ../../build/glass-segmented-control/Inline.html
```

The two self-contained pages share the same import-free Wasm and embedded artwork. The second uses a fixed-height host. Append `?renderer=canvas` to force software rendering. The generated PrismClear.mjs and PrismClear.css expose the original host API with optional toggle support.

- Drag the lens to preview a view in the collection summary. Release to commit. Escape or pulling away cancels. Use arrow keys, Home and End to skip disabled items.
- Switch between two and five items, Both, Labels and Icons, or Compact, Regular and Large. Try disabling List before crossing it with the lens.
- Toggle the RAW, JPEG and HEIF pills independently. Counts are simulated and disjoint. Clearing the last filter restores all 32 photos.
- Use the thumbnail to switch between Headlands and Daybreak. The sun or moon changes appearance independently of Ultra Clear, Regular and Fully Tinted. The card stays opaque. The example updates the view name and count without opening a separate library.

## Implementation

The builder stages copies of [Prism Clear](../segmented-control/) and [Prism](../segments/) in the ignored build tree. The shared rail supplies gesture tracking, layout and critically damped springs. The prototype adds file scope state, appearance-specific tint and a toggle variant of the glass and glyph passes. Each web filter owns a single-item rail with button semantics. The lens is hidden when the filter is off. The independent scopes and their totals are computed in Blood on both platforms.

Native hosts retain their photo treatment example. Select the format in the toolbar and open Customize glass for size, count, badge, disabled state, appearance and continuous optical controls. A fourth and fifth segment add Warm and Cool treatments to the generated Metal shader. File types use the native multi-select toolbar menu and update the Original badge. Web presets and the opaque collection card belong to the browser workbench. Native hosts estimate a 12-point fold at the unfolded viewport midpoint. The browser uses reported viewport segments.

## Checks

```sh
python3 -B build.py test
npm install --prefix ../../build/glass-segmented-control/tools playwright pngjs
export NODE_PATH="$PWD/../../build/glass-segmented-control/tools/node_modules"
node tests/proof.cjs
```

The test build runs the Blood and compatibility suites, compiles the copied style, checks Wasm imports and sweeps layouts, targets and folding geometry. The browser suite needs Chrome with WebGPU. It opens both pages offline, tests dragging, cancellation, keyboard selection, disabled choices and combined filters, and refreshes [44 captures](captures/).

The pixel test compares the decoded Headlands background with overlays hidden and the opaque card interior with the changing clarity selector hidden. With glass visible it compares the collection header, including its thumbnail, and an exposed strip of Daybreak. It separately checks that glass pixels change across presets and between Regular Light and Dark.

On macOS with Xcode and Metal installed, run

```sh
python3 -B build.py apple
cd ../../build/glass-segmented-control/native
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/Headlands.jpg"
```

The generated app uses the internal package prism_clear and bundle identifier dev.bloodkit.prismworkbench. Native visual checks with bk look, Metal pixel comparisons, simulator rotation and fold transitions, and VoiceOver traversal remain pending on an unlocked Mac.
