# Cadence Mini

Press **Play** on the floating pill, then drag the album cover up. The play
button moves with the glass and the recording continues. Scrub the waveform
to preview a chapter, release to seek, then tap **1×** to change speed.
Pull the header back down to keep listening with the pill closed.

This prototype wraps [Cadence](../media-transport/) in a Blood `mini.Player`.
AppKit and UIKit host a Metal canvas. The web build runs the same player as
Wasm and draws with WebGPU or Canvas. Everything generated stays under
`build/glass-media-transport/`. The shipped BloodKit API is unchanged.

## Try it

From the repository root, use Python 3 and the pinned Blood compiler.
Apple builds also need Xcode and the Metal toolchain.

```sh
python3 -B prototypes/glass-media-transport/build.py web
open build/glass-media-transport/Mini.html

python3 -B prototypes/glass-media-transport/build.py mac
python3 -B prototypes/glass-media-transport/build.py ios
```

`Mini.html` fills the window. `Inline.html` is 510 px tall, or 604 px on narrow screens. Both include
the audio, art, Wasm and shaders for offline use. Append `?expanded` to
open the console or `?renderer=canvas` to force Canvas. The sliders button
opens the glass settings and lets you copy a Blood style. The list button
opens all five chapters.

| Action | Control | Keyboard |
| --- | --- | --- |
| Expand or collapse | Tap the title or chevron, or drag the header | E |
| Play or pause | Play button | Space |
| Preview and seek | Drag the waveform | Left or Right seeks 5 seconds |
| Go to start or end | Drag to an edge | Home or End |
| Replay or skip a chapter | Outer transport buttons | J or K |
| Skip 10 seconds | Circular arrows | |
| Select a mix | A or B, combined on narrow displays | A or B |
| Adjust volume | Drag the lower slider | Up or Down |
| Mute or restore volume | Speaker | M |
| Pick a speed | Tap the current rate, then a new rate | S |
| Slow down, speed up, reset | 0.5× through 2× | Comma, period, 0 |
| Cancel the current gesture, close speeds or collapse | | Escape |

The previous chapter button replays the current chapter after its first
two seconds. Press again to step back. VoiceOver can adjust position and
volume and select a rate. On the web, focused sliders use the arrows for
their own values. With focus on a speed, use Left or Right and Enter.

## Use the Blood player

`python3 -B prototypes/glass-media-transport/build.py stage` creates a
workspace with the `mini`, `transport`, `contextmenu` and `mini_web` packages.

```blood
let track = transport.Track {
    title: "Pacific Run", artist: "Night Signal", duration: 96.0,
    first: "Original", second: "Air mix",
}
let player = mini.Player.new(move track, 32.0)
player.deck.style = mini.defaults()
let start = player.handle(.Activate("play"))
player.report(start.seek, 32.25)
let faster = player.handle(.Key("faster"))
let _ = player.handle(.Key("expand"))
let frame = player.frame(contextmenu.View { width: 800.0, height: 420.0 }, 16.7)
assert(faster.rate == 1.25 && frame.expanded && frame.playing)
```

Keep a player per playback session. Supply chapter offsets in seconds and
optional `peaks` and `alternate` arrays of evenly spaced amplitudes from 0
to 255. Omit `second` for one recording. Omit `alternate` to share the same
waveform. See [Pacific.json](../media-transport/art/Pacific.json) for data.

- Use `frame.targets` for input and accessibility. Give `.Activate` a target
  ID. For a header drag, call `pull(phase, y, now)` with the y coordinate
  relative to the original header and a monotonic timestamp in seconds.
  Use `.Down`, `.Move`, `.Up` and `.Cancel` with one captured pointer.
- Send `.Drag(.Time, phase, fraction)` or `.Drag(.Gain, phase, fraction)`.
  Scrubbing pauses output while the frame shows a candidate time. Release
  commits one seek. Cancellation restores the previous state. Use
  `.Set(.Time, seconds)` to jump directly.
- Apply the returned `mini.Command` to the audio engine. Its `rate` is a
  multiplier. Speed changes preserve the seek serial. Return the decoder's
  serial, elapsed seconds and end flag to `report`. Late reports from before
  a seek are ignored. Send `.Suspend` when the host goes into the background.
- Pass canvas bounds and a local hinge rectangle to `frame`, followed by
  elapsed **milliseconds** and the reduced motion flag. Redraw while
  `moving` or when the decoder advances. The spring can reverse in flight.
  A drag follows the pointer directly. One pane holds the whole transport.

[draw.blood](apple/draw.blood) and [state.blood](apple/state.blood) show
the Apple adapters. Staging extends a generated `bk new` app with Cadence's
glass, input and audio hooks. For diagnostic launches, set `BK_LOOK_SCENE`
to `expanded`, `rates`, `air`, `scrub` or `settings`.

## Mount the web component

Copy `CadenceMini.mjs` and `CadenceMini.css` from the build directory and
load the CSS once. Use a positioned host over an image with
`object-fit: cover`. Allow at least 294 × 232 CSS pixels in one pane to
expand. A pane as small as 242 × 90 can still show a play button and
title. For an overlay, set `pointer-events: none` on the host to let taps
outside the glass reach the page. The controls and the area between them
still intercept presses. A missing background uses a solid surface.

```js
import { mountMini } from "./CadenceMini.mjs";

const ui = mountMini(document.querySelector("#controls"), {
  track: { title: "Pacific Run", artist: "Night Signal", duration: 96,
           first: "Original", second: "Air mix" },
  image: document.querySelector("#background"),
  cover: document.querySelector("#album"),
  onCommand: state => audio.apply(state),
  clock: () => audio.position(), // { seek, time, finished } or null
});
ui.update({ style: { refraction: 0.94, blur: 1.5, accent: 0xff8751 } });
ui.send("key", "expand");
ui.send("set", "time", 43.2);
ui.send("press", "1.25×");
// When removing the player
ui.close();
```

`audio` is your host adapter. An event-driven decoder can call
`ui.report(seek, time, finished)` instead of providing a clock. Export
`ui.literal` for a matching Blood style. Shortcuts stay local by default.
The full demo uses `globalKeys` and blocks shortcuts while menus are open.
Pass `expanded` at mount, or supply `hinge`, `scale`, `solid` and `reduced`
as needed. Remount for a new recording. The module also exports
`createMini(track, start)` for hosts that draw their own controls.

## Audio and art

Cadence supplies the two 96-second stereo mixes of *Pacific Run*, the
chapter markers, measured waveforms and album cover. The new sunset
backdrop was made with OpenAI ImageGen. Both audio adapters share a
clock between mixes and crossfade for 18 ms. The demos use varispeed,
so changing speed also changes pitch. Supply a time-stretching decoder
in the host if pitch must stay constant.

The Apple demo decodes both tracks into memory. Set `BK_CADENCE_OFFLINE=1`
to render the graph manually during testing. If the simulator build
detects a stalled Mac output, choose **Play muted** to try the player.
Restore output and rebuild to listen. The web demo can retry silently
in browsers with AudioContext sink selection. Unmuting retries the output.

## Verify

```sh
python3 -B prototypes/glass-media-transport/build.py test
node prototypes/glass-media-transport/tests/browser.cjs
python3 -B prototypes/glass-media-transport/build.py apple
cd build/glass-media-transport/native
blood test cadence_mini
./bin/bk check
./bin/bk lint
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --stress --no-cache --notes
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
./bin/bk build ios --device --resource "$PWD/media"
```

The test build checks the Blood packages and Wasm geometry, including
interrupted gestures, hinge clearance and hit targets through the
transition. On Mac it also compares rendered samples at all six speeds.
The browser suite needs local Playwright and Chrome with WebGPU. It checks
both offline pages, renderer selection, audio, touch, keyboard, right-to-left
layout, stalled output recovery and independent mounts.
