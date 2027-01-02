# Beacon

In-app notification banners and export progress for the Headlands photo workspace. The demos simulate an export, a failed send with retry, and a three-message burst. Reply and View acknowledge local actions. No files are written or messages sent by the examples.

## Try it offline

From this directory, use Blood 0.0.25 from the workspace pin and Node.

```sh
python3 -B build.py test
open ../../build/glass-toast/Toast.html
```

The build also writes a compact Inline.html and an embeddable Beacon.mjs plus Beacon.css. Both pages carry the artwork, shader and import-free Wasm inline. Append `?canvas` to force the fallback or `?v=4` to start on Stack. Choose a local photograph or drop one onto the page.

Use 1–4 to switch examples and R to replay. Hover or tap the stack to expand. Arrow Up and Arrow Down move through notifications. Escape dismisses the selected card. Swipe sideways or toward the presentation edge to dismiss. A swipe of 45 points or a flick dismisses, and pulling back 10 points keeps the card. Arrow keys and Escape land at once, while the pointer springs. Hover, focus and the tuner pause expiry. Export work continues while expiry is paused. Reduced Motion skips the springs. Increased contrast and reduced transparency select an opaque surface.

Appearance & Physics exposes material, tint, blur, refraction, spring strength, lifetime, accent, placement and stack behavior. For the capture endpoints choose Clear with tint 0 or Tinted with tint 1. Copy Blood initializer gives the resolved style for the current settings.

## Use the model

Include core as a workspace member and add `Dep { name: "beaconkit" }` to the host package. This function is compiled in example/src/tests.blood.

```blood
fn export_center() -> beaconkit.Center {
    let c = beaconkit.Center {}
    c.configure(beaconkit.Style { origin: .TopTrailing, material: .Regular })
    let _ = c.show(beaconkit.Notice {
        id: 7u32, title: "Exporting", kind: .Loading,
        fraction: 0.0, total_mb: 64u32, action: "Cancel"
    })
    move c
}
```

Call `c.advance(view, elapsed_ms)` to get poses. Use `c.progress(7u32, 0.5)` for a tick, then show a Success notice with the same ID to complete in place. Drain `take_closed()` to handle actions and stop cancelled work. Loading stays until replaced or dismissed. A positive duration is in milliseconds, zero pins a notice, and a negative value uses the style lifetime.

The pure Blood center owns identity, time, spring motion, drag release, hit areas and keyboard selection. Three live notices fit in the queue. A folded phone uses its ordinary compact viewport. For two panes pass the local hinge center in fold_x or fold_y. The layout reserves six points on either side. The Apple sample estimates the midpoint from the unfolded canvas and orientation.

## Use the browser adapter

Link Beacon.css. Give a positioned host a definite size, with a full-size, centered, object-fit cover image whose pixels are readable. Import the generated module in the host's own bundle.

```js
import {mountBeacon} from "./Beacon.mjs";
const host = document.querySelector("main");
const notices = await mountBeacon(host, host.querySelector("img"), {
  onClosed({id, reason}) { console.log(id, reason) }
});
notices.show({id: 7, title: "Exporting", kind: 1, fraction: 0, total_mb: 64, action: "Cancel"});
notices.progress(7, 0.5);
// On successful completion, provided the job is still active
notices.show({id: 7, title: "Saved", kind: 2, body: "Headlands.jpg · 64 MB"});
// Call notices.close() on teardown.
```

The adapter reads the host direction and motion preferences. Options include canvas, dark, scale, style and a fold callback returning local hinge coordinates. Remount when replacing the image. Each mount owns its own Wasm instance. Use current browsers with CSS @scope support.

## Reproduce the checks

With Playwright, pngjs and installed Chrome available to Node, run the following after the test build.

```sh
node tests/browser.cjs
node tests/proof.cjs
python3 -B build.py apple
cd ../../build/glass-toast/native
./bin/bk check
./bin/bk build mac
./bin/bk build ios --resource "$PWD/Headlands.jpg"
for scene in save stack fan error loading sent rounded settings \
  save-clear save-tinted fan-clear fan-tinted loading-clear sent-tinted error-clear; do
  BK_LOOK_SCENE="$scene" ./bin/bk audit
  BK_LOOK_SCENE="$scene" ./bin/bk audit --stress
done
```

The browser tests check both offline renderers, gestures, keyboard, contrast, refraction and the standalone embed. The proof script writes 28 PNGs in captures. It measures every line of text against the real pixels behind it, at least 4.5:1 in Light and Dark at each clarity setting. It compares every decoded host pixel with notifications hidden across clarity settings and compares the visible composite outside the card and shadow to that reference. It also checks that Regular changes over the bright sky between appearances. The Wasm sweep covers 21,504 card layouts plus separate fold, gesture and progress cases.

Beacon builds on Relay's queue and the #122 optics in prototypes/toast. The build reads the existing shaders, Canvas renderer, controls, photo and hinge helper. Apple hooks and compiled Metal libraries are staged only in the generated bk new workspace under build/glass-toast. The captures are Chrome evidence. Native visual inspection, device rotation and spoken VoiceOver verification remain pending.
