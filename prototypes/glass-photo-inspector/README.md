# Aperture

A photo viewer and inspector workbench. Open the offline demo, switch photographs with the top capsule, and try the viewer bar at the bottom. The prototype stages its own generated app and web bundle. It reads shared glass code and four existing photographs without changing the source packages.

![Aperture showing Last Light](captures/webgpu-dark-regular.png)

## Controls

- The photograph button cycles through Last Light, Water Lilies, Trail Study and Rising Tide. The other two controls switch appearance and glass clarity.
- The viewer starts at 100% of the scale needed to fill the viewport. Minus and plus adjust that scale in 25-point increments. The percentage button resets to fill. Fit shows the whole photograph and Rotate turns it clockwise.
- Compare shows a monochrome rendition on the left and the color source on the right. Drag the divider or use its left and right arrow keys. It keeps the point where you grabbed it, and it stretches a little past its limits and springs back. Inspector closes Compare and Markup to keep the controls clear of the panel.
- Turn on Markup and draw directly on the photo. Pen and Highlighter use different colors, widths and opacity. Undo removes a whole stroke. Marks stay attached to image coordinates when zooming or rotating. The demo holds up to 4,096 sampled points per photo session. Switching photos clears marks and resets the crop.
- A press shows at once and acts on release. Sliding off cancels it. Zoom, Fit, Crop, Compare and the panels glide and can turn around partway. Keyboard changes and Reduce Motion skip the movement. On the Mac, arrow keys move between controls and Return activates one.
- Crop cycles through square, 4:3, 16:9 and the viewport aspect. All edits are previews in memory. The viewer never saves or overwrites a user photo.
- On short screens the inspector prioritizes archival data. Small panes wrap the bar. Book and tabletop layouts keep controls clear of the hinge.

[Compare](captures/webgpu-compare.png) · [Markup](captures/webgpu-markup.png) · [Pressed](captures/webgpu-pressed.png) · [Phone](captures/webgpu-phone.png) · [Book](captures/webgpu-book.png) · [Tabletop](captures/webgpu-tabletop.png)

## Measurements

The inspector follows the selected source. Its chart shows 64 bins per channel from decoded RGB8 pixels. Heights use a shared square-root scale so shadow detail stays visible. Rotation swaps the displayed dimensions. Preview crops and strokes leave the source measurements unchanged.

The bundled JPEGs lack camera EXIF. The camera, focal length, aperture, shutter and ISO examples are labeled **Sample EXIF**. The profile label describes the sRGB working space.

The SLIDE panel compares unpacked RGB bytes (width × height × 3) with the measured size of a verified SLD2 archive of those pixels. The percentage does not describe compression of the existing JPEG file. Each fixture was exported as RGB8 PNG, encoded with the SLIDE Wave 34 preset and verified losslessly. The measurement script checks every tile for Mode 17. The viewer uses the checked-in measurements and runs no encoder.

To refresh measurements, use ImageMagick and a Wave 34 SLIDE executable. The script uses temporary files during measurement. The normal build needs only the saved results.

```sh
python3 -B measure.py /path/to/slide
```

## Run and verify

From this directory with the repository-pinned Blood toolchain and Node available, run the following commands. The browser tests also require Chrome and the Node modules playwright and pngjs.

```sh
python3 -B build.py test
node tests/browser.cjs
```

Pass `WebGPU` or `Canvas` to the browser script to run one renderer.

Open Aperture.html or Inline.html under the repository's build/glass-photo-inspector directory. Both include all four images and the import-free Wasm core. Use `?renderer=canvas` for the software path or `?fold=book` and `?fold=tabletop` for simulated hinges. The generated Aperture.mjs and Aperture.css support embedding. Pass mountChord a positioned host with nonzero height and an images object keyed by BlueHour, Pond, Trails and Tide. Call close() when removing the viewer.

The Wasm sweep checks target sizes, collisions, viewport bounds and hinge exclusion. The browser run uses offline Chrome and verifies the selected renderer, changes to histogram and archive data, zoom, rotation, comparison dragging, pen, highlight, undo and the crop control. It compares the opaque caption card byte for byte across clarity stops and requires the inspector pixels to change. PNGs are kept under captures/.

The native build uses ImageMagick for rotated and monochrome display assets. It stages the Blood model and Metal adapter in a generated bk new app. No changes to the installed framework are required.

```sh
python3 -B build.py apple
cd ../../build/glass-photo-inspector/native
for scene in inspector-default markup compare clear tinted light light-clear light-tinted light-markup light-compare; do
  BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE="$scene" ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Live acceptance remains pending on an unlocked Mac. Use bk look and VoiceOver on macOS, iPhone, iPad and folded and unfolded Duo. Check both orientations where supported, Light and Dark, large text and increased contrast. The browser captures demonstrate simulated layouts.
