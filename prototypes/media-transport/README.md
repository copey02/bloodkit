# Cadence

Play *Pacific Run*, then toggle **A** and **B** in the middle of a beat.
The two mixes stay in time. Drag the waveform to enlarge the bars under
your finger and see the chapter and time. Release to seek. Use the list
button to jump to a chapter or the sliders button to change the glass
and copy a Blood style.

This prototype lives outside the shipped BloodKit package. One Blood
control drives Metal in AppKit and UIKit shells, and Wasm with WebGPU or
Canvas on the web. All generated files go under `build/media-transport/`.

## Run from the repository root

Use the workspace's pinned Blood compiler and Python 3. The Apple targets
also need the repository's Xcode and Metal toolchain.

```sh
python3 -B prototypes/media-transport/build.py web
open build/media-transport/Player.html

python3 -B prototypes/media-transport/build.py mac
python3 -B prototypes/media-transport/build.py ios
```

`Player.html` fills the window. `Inline.html` fits an embedded preview.
Both work offline and include the recording. Append `?renderer=canvas` to
force Canvas. The glass settings show the selected renderer.

| Action | Control | Shortcut |
| --- | --- | --- |
| Play or pause | Center of the transport cluster | Space |
| Skip 10 seconds | Circular arrows | |
| Seek 5 seconds | | Left or Right |
| Start or end | Drag to an edge | Home or End |
| Change mix | A or B | A or B |
| Show or hide volume | Speaker | V |
| Adjust volume | Drag the expanded slider | Up or Down |
| Mute or restore the last level | Drag to zero or back | M |
| Cancel a scrub or gain preview | Cancel the gesture | Escape |

The web range inputs use their arrow keys for their own axis when focused.
A VoiceOver user can select either source and adjust time or gain. The time
value includes the current chapter. The visible control and the accessible
region use the same Blood layout, with targets at least 44 points across.
A narrow pane puts the waveform above the playback controls. On Duo the
whole transport and the time preview fit in one pane.

## Use the Blood control

Stage a small workspace with `python3 -B prototypes/media-transport/build.py stage`.
It contains `core` (the `transport` package), Folio's `contextmenu` geometry
and glass types, and an optional Wasm bridge.

```blood
let track = transport.Track {
    title: "Pacific Run", artist: "Night Signal", duration: 96.0,
    first: "Original", second: "Air mix",
}
let deck = transport.Control.new(move track, 32.0)
deck.style = transport.Style { width: 742.0, tint: 0.075, blur: 1.3,
    refraction: 0.97, accent: 0xFF8751u32 }
let play = deck.handle(.Activate("play"))
deck.report(play.seek, 32.25)
let frame = deck.frame(contextmenu.View { width: 800.0, height: 420.0 }, 16.7)
```

- Keep one `Control` per player. Chapter offsets and duration are in seconds.
  Supply `peaks` and `alternate` as evenly spaced values from 0 to 255.
  Omit `second` for a single recording. Omit `alternate` to share one waveform.
- Pass `.Activate` a target ID or `.Key` a shortcut name. For a slider,
  send `.Drag(.Time, .Down, fraction)` and continue with `.Move`, `.Up`
  or `.Cancel`, keeping the initial pointer captured. `.Set(.Time, seconds)`
  jumps directly. The gain axis takes 0 to 1 for both drag and set.
- Apply the returned `Playback` to your engine. During a scrub it asks for
  a pause while the frame shows the candidate position. The release sends
  one seek. Cancellation restores the previous state. A gain drag previews
  the volume continuously.
- The decoder owns elapsed time. Pass its `seek` serial, time and end flag
  to `report`. Old reports are ignored. For a source swap the demo changes
  gains on a shared clock. A host with independent sources can instead cue
  the new decoder at the returned time. Streaming and VIAL/VESSEL integration
  belong in this adapter.
- Supply a local viewport and any hinge rectangle to `frame`. The second
  argument is elapsed animation time in milliseconds. Request another frame
  while `moving` or while the media clock advances. Pass `true` as the
  third argument for reduced motion. Send `.Suspend` on backgrounding.

The staged Apple app provides `CanvasScope.media_transport`, native hit
regions, keyboard shortcuts and settings. See [draw.blood](apple/draw.blood)
and [state.blood](apple/state.blood). The staging script extends a fresh
`bk new` copy. It reuses the lens from Relay, the contrast treatment from
Prism Clear and the fold observer from Folio.

## Mount the web component

Copy `Cadence.mjs` and `Cadence.css` out of the build directory.
The module embeds the Wasm and shaders. Load the CSS once. Place an image
with `object-fit: cover` and a positioned host with the same bounds in the
page. The host needs space for the transport, at least 262 × 202 CSS pixels
in the compact layout. A missing image uses the solid treatment.

```js
import { mountTransport } from "./Cadence.mjs";

const ui = mountTransport(document.querySelector("#controls"), {
  track: { title: "Pacific Run", artist: "Night Signal", duration: 96,
           first: "Original", second: "Air mix" },
  image: document.querySelector("#artwork"),
  onCommand: state => audio.apply(state),
  clock: () => audio.position(), // { seek, time, finished } or null
});
ui.update({ style: { refraction: 0.88, blur: 2, accent: 0xff8751 } });
ui.send("set", "time", 43.2);
// On unmount
ui.close();
```

`audio` is the host's player. [demo.js](web/demo.js) is a complete Web Audio
example. An event-driven player can use `ui.report(seek, seconds, finished)`
in place of `clock`. Shortcuts are local unless `globalKeys` is enabled.
Mount a new control to replace the track. Set `solid`, `reduced`, `scale`
or `hinge` explicitly as needed. `ui.literal` returns the resolved Blood style.

## Demo recording

`art/` contains two original 96-second stereo mixes made for this prototype.
The Air mix drops the drums and brings the keys forward. `Pacific.json`
includes the five chapter markers and two 576-point envelopes measured
from the audio. The landscape and portrait covers were generated with
OpenAI ImageGen for this demo.

The Apple sample adapter decodes the two bundled 44.1 kHz recordings
into memory. Web Audio starts both buffers at the same sample. Both
adapters crossfade over 18 ms. On an unavailable output, **Play muted**
lets you try the transport without sound. Unmute to retry the output.
On Apple, starting muted renders the decoded samples directly through
the mixer, so a stalled sound driver cannot block the preview. Set
`BK_CADENCE_OFFLINE=1` to exercise the full graph in manual mode for
tests. A simulator build checks the host output in a separate process
before signing. If it times out, choose **Play muted** or restore the
output and rebuild. This avoids a fatal simulator audio service timeout.
The browser's silent output uses `AudioContext` sink selection
where supported. The component itself has no file or audio dependency.

## Verify

```sh
python3 -B prototypes/media-transport/build.py test
node prototypes/media-transport/tests/browser.cjs
python3 -B prototypes/media-transport/build.py apple
cd build/media-transport/native
blood test cadence
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The first command checks Blood, tests the core and sweeps the Wasm layout
and interaction bounds. On Mac it also renders and compares PCM samples
with the Apple engine offline. The browser test uses local Playwright and
Chrome with WebGPU, exercises both pages and renderers, and checks stalled
output recovery as well as multiple independent mounts.
