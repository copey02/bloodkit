# Glass composer

One Blood component for a text draft, its files, an optional tool row, and messages waiting above the editor. The demo keeps messages in memory. Sending adds them to the local conversation. The model names are examples and there is no network client.

| Layout | Behavior |
| --- | --- |
| **Pi Desk** | Keeps the model, effort, and queue controls below the editor. |
| **Pill** | Starts on one line, grows upward on wrap, and keeps Add and Send inline. The other actions live under Add. |
| **Adaptive** | Starts as a pill. The first character or file reveals the tool row. Clearing or sending the draft tucks it away. |

## Run it

From the BloodKit repository root, use the Blood version in `workspace.blood`, Python 3, and Xcode for the Apple builds.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"

python3 prototypes/composer/build.py web
open build/composer/Composer.html

python3 prototypes/composer/build.py mac
open build/composer/native/build/Composer.app

# Use a booted simulator. Replace booted with its UDID if more than one is running.
python3 prototypes/composer/build.py ios
xcrun simctl install booted build/composer/native/build/ios-sim/Composer.app
xcrun simctl launch booted dev.bloodkit.composerprototype
```

The web build produces a self-contained HTML file with the Wasm module, shader, and sample print embedded. It also writes a fixed-height `Inline.html` for embedding. No local server is required.

On Apple platforms, the script stages a fresh `bk new` app and a copy of this checkout’s BloodKit under `build/composer/native`. Edit the sources here and rerun the build. The experimental chat hook, Quick Look bridge, and resource wiring apply only to that generated copy. The package in the repository and existing apps are unchanged.

To check compilation for an arm64 iPhone after staging, run the following from the repository root. Installing on a physical device requires provisioning.

```sh
cd build/composer/native
CODESIGN_IDENTITY=- ./bin/bk build ios --device --framework QuickLook --resource "$PWD/Headlands.jpg"
```

## Try it

- Change layouts in the top picker or the native toolbar. On Mac and web, **1**, **2**, and **3** work outside the editor. On the web, **R** replays growth without touching the draft.
- Drop or paste files, use **+** to browse, or choose **Attach this print**. On iOS you can also use the photo library. Tap the chip to preview, its × to remove, or **+N** to see all files. A file alone can be sent.
- Use the clock to queue a draft. Tap the queued text to edit it, the arrow to send it immediately, or × to discard it. When several drafts are queued, the count cycles through them. Editing with an unsent draft swaps the two. Each keeps its files, model, and effort.
- **Return** sends on desktop, **Shift+Return** inserts a new line, and **Option+Return** queues. Touch keyboards insert a new line. The native or browser editor handles selection, composition, and scrolling after the line limit.
- Switch between the print and a scrollable conversation to check legibility. The sliders start at the Pi Desk values of 6 points of blur, 0.47 tint, and 2.3 saturation. The browser’s **Copy Blood style** gives you the `compose.Style` literal.

## Component boundary

[The core package](core/src) has no platform capabilities. Keep one `compose.State` and `compose.Motion` per composer. The host measures text at `compose.text_width(input)`, calls `compose.frame`, and positions the glass above the bottom safe area or keyboard. A frame includes the radius, editor, touch targets, visible lines, queue, and attachment strip. Request another frame only while `moving` is true. The host can pass reduced motion to snap directly to the destination.

```blood
let style = compose.Style { blur: 6.0, tint: 0.47, saturation: 2.3, radius: 16.0, max_lines: 5u32 }
let input = compose.Input {
    layout: .Adaptive, style, width: 385.0, room: 640.0, touch: true, line: 22.0,
    writing: state.draft.text != "" || state.draft.files.len() > 0u64,
    files: state.draft.files.len().to_u32(), queued: state.waiting.len() > 0u64,
    agent_width: 118.0, effort_width: 74.0,
}
let width = compose.text_width(input)
// Measure the native text at width, including a trailing empty line.
let plan = compose.frame(mut motion, input, lines, elapsed_ms, reduce_motion)
```

The host owns file access. `state.attach` receives a key, display name, and image flag. Apple hosts use paths and the browser uses opaque keys to local `File` objects. `state.act(.Send)` and `state.act(.SendNow)` return the complete message for the caller’s transport. The demo provides neither persistence nor upload.

Browser previews use the installed image, audio, video and PDF viewers. Text previews read the first 64 KiB. Other files show their type and size. Closing a preview releases its object URL. Queued and sent files remain available for the current session.

- [Apple](apple/draw.blood) binds the real text editor and menus through `Chat.composer`. [The Metal adapter](apple/surface.blood) paints the surface and controls with BloodKit’s renderer and registers hit regions and accessibility labels. The names `add`, `agent`, `effort`, and `queue` select slots. Omit either secondary tool to reclaim its space. Pictures use the native lightbox and documents use Quick Look.
- [The Wasm adapter](wasm/src/main.blood) exports the same state transitions, measurement, and frame to [the browser](web/bridge.js). [WebGPU](web/glass.wgsl) samples the print and draws the tint, edge, divider, and send face. For the scrolling DOM, the browser filters the pixels behind the GPU layer. With no GPU adapter, CSS draws the surface using the same Blood geometry.

## Verification

```sh
# Shared tests, actual Wasm ABI, independent mounts and layout checks (requires Node.js)
python3 prototypes/composer/build.py test

# Optional end-to-end tests with installed Chrome and Playwright on NODE_PATH
node prototypes/composer/tests/browser.cjs

# Native tests and accessibility checks in the generated workspace
python3 prototypes/composer/build.py apple
cd build/composer/native
./bin/bk lint
./bin/bk test
./bin/bk check
./bin/bk audit --stress
BK_LOOK_SCENE=stack ./bin/bk audit --engine native --no-cache --stress
```

Use `BK_LOOK_SCENE=pill`, `chat`, or `stack` to open a reproducible state. On the simulator prefix the variable with `SIMCTL_CHILD_` when calling `xcrun simctl launch`. For resizing, keep the stacked draft open while rotating or folding. At short heights the add menu keeps the hidden file and queue actions available.
