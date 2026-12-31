# Glass toast

Relay is a photo-sharing demo built around one [Blood notification center](core/src/center.blood). It paints the toast over the [Headlands print](../composer/Headlands.jpg) or a local photo. The examples simulate saving and sending in memory. They never upload a photo or change the file.

| Example | Try it |
| --- | --- |
| Save | Press Undo. The same pill shrinks to confirm the change. |
| Send | Watch the spinner turn into a checkmark. |
| Error | Press Retry after the simulated upload fails. The new attempt succeeds. |
| Stack | Hover, focus or tap the front message to fan out three notices. Dismiss one to close the gap. |

The first example stays in place for inspection. Replay starts the normal lifetime. Swipe across the title or out toward the nearest vertical edge. A short, slow drag springs back. The leading icon dismisses the message. On Mac and web, use 1 through 4 to switch examples, R to replay and Escape to dismiss.

**Customize toast** changes the origin, shape, stack, color and optics. The six anchors use leading and trailing so they mirror in right-to-left layouts. Try quarter speed to see the trailing bead separate from the pill. Copy style emits a Blood expression accepted by the shared center. Appearance and playback belong to the host.

## Run

From the repository root, use Python 3 and Blood 0.0.25. Apple builds require Xcode and its Metal toolchain.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 prototypes/toast/build.py web
open build/toast/Toast.html

python3 prototypes/toast/build.py mac
open build/toast/native/build/Relay.app

python3 prototypes/toast/build.py ios
# Set UDID to a booted device listed by ./bin/bk doctor.
xcrun simctl install "$UDID" build/toast/native/build/ios-sim/Relay.app
xcrun simctl launch "$UDID" dev.bloodkit.toast
```

The full-window `Toast.html` and compact `Inline.html` contain the Wasm, artwork and shaders. Both work offline. Use `?v=2`, `?v=3` or `?v=4` to start on Send, Error or Stack. Add `&canvas` to force software shading. When clipboard access is unavailable the tuner selects the style text for manual copying.

## Use the component

Add [core](core) as a workspace member and depend on `toast`. Keep a center in each window. Give every notice a nonzero ID. Reuse it to update that notice in place.

```blood
let center = toast.Center {}
center.configure(toast.Style { origin: .TopTrailing, shape: .Pill, stack: .Compact })
let _ = center.show(toast.Notice { id: 7u32, title: "Sending photo…", kind: .Loading })
// On completion
let _ = center.show(toast.Notice { id: 7u32, title: "Photo sent", kind: .Success, action: "Undo" })
```

Pass elapsed milliseconds and the usable viewport in points once per presentation. A host that already mirrors its canvas should leave `rtl` false. Supply label widths at 15 points when you have them.

```blood
let view = toast.View { width: 390.0, height: 700.0 }
center.advance(view, 16.0)
for card in center.cards.view_of() {
    // Draw card.pose and card.notice in order, oldest first.
}
```

- Use `center.moving` to request another frame. When settled, schedule a single wake after `remaining_ms` if positive. Repaint after input or changes.
- Set `paused` while the user reads or focuses a notice. Pressing and opening a compact stack already pause its lifetime. Loading stays until updated or dismissed. A negative duration inherits the style and zero keeps a notice on screen.
- Pass `toast.Pointer` events to `center.input` in a stable coordinate space. Use `pose.interactive` for hit testing and keep the capture region fixed until release. Changing view size cancels a gesture.
- Use `center.action(id)` or `center.dismiss(id)` for buttons. Drain `center.take_closed()` for action, timeout, swipe, dismissal and replacement events. Ignored history is capped at 32 events.
- Compact and expanded stacks keep up to three live notices. Replace keeps only the newest. During a burst the center bounds the total to six surfaces, including any finishing their exits.

The [photo example](example/src/demo.blood) owns retry, undo and the simulated delays. In a real app the operation supplies its own completion and action handlers.

## Rendering

[Metal](apple/lens.metal) and [WebGPU](web/glass.wgsl) blend the signed distances and normals of a rounded body and trailing bead. The surface bends a blurred sample of the photo, with a moving highlight at the join. [Canvas](web/canvas.js) computes the same surface on the CPU using two cached blur levels. The native host uses AppKit and UIKit for its window, toolbar, settings and input, with native text shaping and accessible canvas regions. Web controls and labels stay in the DOM.

The Apple build stages a generated app under `build/toast/native`. It applies the canvas and shader hooks only to that copy of BloodKit. The stock library and installed templates stay unchanged.

## Use an existing Blood UI call

Add [compat](compat) and [core](core) to a workspace using Blood UI. The [adapter](compat/src/glass.blood) has the same call signature, tone values, scoped keys and optional dismissal message as `ui.kit.toast`.

```blood
glass.toast(mut v, "saved", .Ok, "Saved to Library", "Undo", .Light, .Some(.Undo))
glass.styled_toast(mut v, "failed", .Danger, "Send failed", "Retry", .Dark,
    toast.Style { shape: .Rounded, tint: 0.8 }, .Some(.Retry))
```

The stock view supplies its own glass material and overlay layout. Your caller owns the queue, placement and timing in that version. Use the shared center with the Metal or web host for fluid stacking, swipe physics and the custom refraction shader.

## Verify

```sh
python3 prototypes/toast/build.py test
# Optional integration suite with Chrome installed and Playwright resolvable by Node
node prototypes/toast/tests/browser.cjs

python3 prototypes/toast/build.py apple
cd build/toast/native
blood lint relay
blood test relay
./bin/bk check
./bin/bk audit
./bin/bk audit --stress
./bin/bk look mac --scene stack --record 1.5
./bin/bk look mac --scene settings --surface sheet
./bin/bk build ios --device --resource "$PWD/Headlands.jpg"
```

The test target runs the portable tests, compiles both offline previews, exercises the Wasm interface, compares the stock and glass callbacks in headless scenes and compiles a style copied from Wasm. The native capture scenes include `top`, `dark`, `rounded`, `stack`, `fan`, `loading`, `sent`, `error` and `settings`.
