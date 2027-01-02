# Quill

A floating message composer for BloodKit. Start with **Composer.html** and type `@` or `/`. Move with the arrow keys, accept with Return or dismiss with Escape. Shift+Return adds a line. Return sends a message when completion is closed. The send arrow changes to Stop during a local reply.

With a mouse, press a menu, drag and release to pick, or click twice. Touch and the keyboard open it on release. In a menu use the arrows, Home and End, or type the first letters. Tab and Escape close it and return to its button. Buttons act on release and cancel when you slide off. A control without a caption shows its name after half a second, then at once for its neighbors. Changes made with a key land at once. The others run on springs that can turn around midway.

Use **+** to add a photo or file. The browser also accepts paste and drop. Try the waveform twice to insert sample dictation. Neither demo records audio, uploads files or calls a messaging service. Commands insert text and never execute it.

![Quill with slash suggestions](captures/webgpu-light-commands.png)

## Build and run offline

From this directory with Blood 0.0.25, Python 3 and Node on PATH, run

```sh
python3 -B build.py test
open ../../build/glass-composer/Composer.html
open ../../build/glass-composer/Inline.html
```

The build checks and lints the workspace, runs the core tests and exercises 48 Wasm layout combinations, Unicode drafts, hit targets, queue ownership and instance isolation. Both pages include their assets and import-free Wasm. Append `?canvas` to force software rendering. The main page includes the appearance and motion controls and **Copy Blood initializer**. Inline demonstrates a composer inside another document.

## Embed

Add the core package as a dependency named `quillkit`. This example runs in the core test suite.

```blood
test "embed an inline composer" {
    let state = quillkit.State {}
    let motion = quillkit.Motion.new()
    let input = quillkit.Input { width: 390.0, room: 680.0, layout: .Pill, touch: true }
    state.draft.text = "Hello @mi"
    state.control("accept")
    let plan = quillkit.frame(mut motion, input, 1u32, 0.0, false)
    assert(plan.surface.h == 48.0 && state.draft.text == "Hello @Mira ")
}
```

Keep State and Motion per editor. Supply the measured line count, available space and elapsed time on each frame. Use the resulting boxes for placement and pointer targets. The host retains text selection, marked text, font metrics and file handles. The core completes the last whitespace-delimited token at the end of the draft. The counter reports Unicode scalars and estimates tokens by rounding UTF-8 bytes divided by four up to the next integer.

For the browser, copy the generated **Quill.mjs** beside a page with a sized container. The module creates a self-contained iframe with its own editor, renderer and Wasm instance.

```html
<main style="height: 480px"></main>
<script type="module">
  import { mountQuill } from "./Quill.mjs";
  const view = await mountQuill(document.querySelector("main"), {
    text: "Host draft",
    onSend: message => console.log(message.text, message.files)
  });
  view.focus();
  // Call view.setText("…") to replace the draft and view.close() on teardown.
</script>
```

Pass `direction: "rtl"` for a mirrored editor or `canvas: true` to opt out of WebGPU. The host receives local File objects with the message.

## Reproduce the browser proof

Install Chrome and make Playwright and pngjs available to Node. From this directory run

```sh
npm install --prefix ../../build/glass-composer/tools playwright pngjs
export NODE_PATH="$PWD/../../build/glass-composer/tools/node_modules"
node tests/browser.cjs
node tests/proof.cjs
# Add WebGPU or Canvas to run one renderer.
```

The offline Chrome tests exercise both renderers, the module lifecycle, simulated IME composition events, shortcuts, mirrored controls, simulated viewport segments and increased contrast. The browser suite also covers press, drag and release, slide-off, names, mid-flight reversal, menu keys and the single suggestion highlight. The proof measures text contrast on real pixels, 4.5:1 or better at all three clarity stops in Light and Dark, and regenerates [40 captures](captures/). It compares the unobstructed opaque photo byte for byte across clarity presets and separately checks the visible exterior outside the shadow. It also checks that the surface changes with clarity and that Regular differs between appearances.

The builder reads the shared #122 optics from the toast prototype and stages the Metal hook only in a generated app. WebGPU and Canvas sample the opaque photo. The scrolling HTML conversation uses browser backdrop filtering. The browser pixel assertions cover the photo path. Native Metal pixels still need visual and pixel verification.

## Generated Apple app

Run from this directory on a Mac with the BloodKit toolchain and Xcode. Staging recreates the disposable app under the ignored build directory.

```sh
python3 -B build.py apple
cd ../../build/glass-composer/native
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --framework QuickLook --resource "$PWD/Headlands.jpg"
for scene in default default-clear default-tinted desk desk-clear desk-tinted \
    suggest voice stack stack-clear stack-tinted files chat settings; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --stress --no-cache --notes
done
```

The audit does not judge text over a picture, and the stress run reports no text on a canvas, so the browser proof carries the contrast check for the photo.

The native editor displays the current completion and moves voice into the Add menu on narrow panes. The Apple adapter estimates the fold at the midpoint on an unfolded Duo. Web hosts can expose two viewport segments. The audits and simulated browser geometry do not verify physical fold behavior. Mac visual inspection, simulator rotation and fold checks, and VoiceOver remain pending on an unlocked desktop.
