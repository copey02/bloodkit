# Relay

A Liquid Glass share sheet with a simulated AirDrop transfer. It shares one photograph, Tide, over that same photograph. Nothing leaves the page or the app: recipients, apps, actions and transfers are samples held in memory.

![Relay over Tide](captures/webgpu-dark-regular.png)

## Controls

- The top capsule switches between Light and Dark, and between Ultra Clear, Regular and Fully Tinted glass. Confirmations appear in its place for 1.8 seconds.
- **Options** replaces the rows with photo options. The format row cycles through Automatic, SLIDE Lossless and Original Quality, and the header follows it. Include Location and All Photos Data are switches. Choices survive closing the panel. Escape or Done closes it.
- **AirDrop** waits for 0.8 seconds, sends for 3 seconds, then shows Sent. Tap it again to restart.
- Swipe or scroll the people row, or use its arrow. Narrow sheets page the apps row the same way.
- Selecting an action marks it with a check. Selecting it again clears it.
- Arrow keys move between controls. Return or Space activates one.
- A press shows at once and acts on release. Sliding off cancels it, and sliding back arms it again.
- The sheet glides between its two heights and can turn around partway. Keyboard highlights and Reduce Motion skip the movement.

Wide windows center the sheet. Phones, short windows and folded panes attach it to the bottom. Short panes show fewer actions at once. The shortest show people, apps and actions one section at a time. Book and tabletop layouts keep the sheet on one side of the hinge.

## Dynamic Type

On iPhone and iPad the sheet follows the text size. Up to the largest standard size, glass, symbols and spacing zoom with the text. At the accessibility sizes, or where the zoomed sheet has no room, the same controls become one list with full-size wrapped text. Swipe up or down, scroll, or use the two arrow buttons to turn its pages. Beside a hinge the list takes the larger side. The default size looks exactly as before.

[Options](captures/webgpu-options.png) · [Pressed](captures/webgpu-pressed.png) · [Sending](captures/webgpu-sending.png) · [Sent](captures/webgpu-sent.png) · [Phone](captures/webgpu-phone.png) · [Book](captures/webgpu-book.png) · [Tabletop](captures/webgpu-tabletop.png)

## File sizes

Both sizes are measured. The JPEG is 769,896 bytes. The 1,648,049 byte SLIDE archive is a verified lossless encoding of its decoded pixels, measured for the Aperture prototype in PR #139. The archive is larger than the JPEG because the JPEG is lossy. Relay shows these recorded sizes and runs no encoder.

## Embed

Build first, then copy `Relay.mjs`, `Relay.css` and `Tide.jpg` next to the page. The host needs a position and a height.

```html
<link rel="stylesheet" href="./Relay.css">
<div id="share" style="position:relative;height:720px"></div>
<script type="module">
  import { mountChord } from "./Relay.mjs"
  const sheet = mountChord(document.querySelector("#share"), {
    images: { Tide: "./Tide.jpg" }
  })
  addEventListener("pagehide", () => sheet.close())
</script>
```

## Run and verify

From the repository root, with the pinned Blood toolchain and Node. The browser tests also need Chrome and the Node modules playwright and pngjs.

```sh
python3 -B prototypes/glass-share-sheet/build.py test
node prototypes/glass-share-sheet/tests/browser.cjs
```

Pass `WebGPU` or `Canvas` to the browser script to run one renderer. Open `Relay.html` in `build/glass-share-sheet`. Add `?renderer=canvas` for the software path, `?fold=book` or `?fold=tabletop` for a simulated hinge, and `?scene=sending` to hold the transfer at 68%.

The Wasm sweep checks target sizes, collisions, viewport bounds and the hinge. The browser run is offline. It compares the caption card and a strip of uncovered photograph byte for byte across the three clarity stops, and requires the glass to change.

The native app is staged from `bk new`. Scene names combine `options`, `sending`, `sent`, `light`, `clear` and `tinted`.

```sh
python3 -B prototypes/glass-share-sheet/build.py apple
cd build/glass-share-sheet/native
for scene in default options sending sent clear tinted light light-clear light-tinted light-options; do
  BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Live `bk look` and VoiceOver checks are still pending on an unlocked Mac. Cover macOS, iPhone, iPad and folded and unfolded Duo, in both orientations, Light and Dark, large text and increased contrast. The fold captures use a simulated hinge.
