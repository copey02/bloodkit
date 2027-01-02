# Lumen

An offline Spotlight workbench for Alpine Studio. Type **coast**, switch to
**Files** and choose **Photos**, or try **Actions → Focus**. The search
field accepts plain text. “Ask” is a placeholder, with no AI service.

![Lumen in Dark mode](captures/webgpu-dark-regular.png)

The 13 sample entries live in Blood. Apps, files and clipboard items report
a local selection or simulated open. Focus updates the library card,
Appearance switches the glass, and Reset filters clears the search.
Nothing reads personal files, writes the clipboard or changes system settings.

| Input | Effect |
| --- | --- |
| ⌘1 through ⌘4 | Toggle Apps, Files, Actions or Clipboard |
| Up, Down, wheel, drag | Move selection and scroll the visible window |
| Page Up, Page Down | Move the selection by a screenful |
| Tab, Shift-Tab in search | Move to the next or previous category. After the last one, Tab goes on to the buttons |
| Arrows, Return and Space on a button | Move between buttons and press them. Up and Down return to the list |
| Return | Show compact preview or invoke the selected item |
| Escape | Leave preview, clear feedback or filters, then collapse or restore results |
| Appearance and clarity buttons | Switch Light/Dark and cycle Regular, Fully Tinted and Ultra Clear |

Search, selection and every key land at once, as befits something opened all
day. Buttons and results light up as the pointer goes down and act on release.
Slide off to cancel. On small screens a tap turns from the results to the
preview on a critically damped spring that can turn around midway. Reduce
Motion removes it. Pressing a button leaves the caret in the search field.

The [Blood model](core/src/launcher.blood) drives the [layout and hit map](core/src/frame_lumen.blood).
Small screens switch from results to preview. A book fold puts preview on
the opposite page. Tabletop separates search and results vertically.
The idle library card appears where there is room. The narrowest panes
wrap browse modes and filters onto two lines.

## Build from the repository root

Use the pinned Blood compiler, Python 3 and Node. Chord's existing staging
helpers copy dependencies into the ignored build directory. The new code
shares the staged chordkit namespace, scene primitives, Quill editor,
glass renderers and existing Lift, Pond and Coast artwork. The generated
Apple project gets a private adaptation for foreground photos and search
field colors. All shipping sources stay unchanged.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 -B prototypes/glass-spotlight/build.py test
open build/glass-spotlight/Lumen.html
```

Both Lumen.html and Inline.html run offline from disk. Append
`?renderer=canvas`, `?fold=book` or `?fold=tabletop` to exercise a specific
layout. WebGPU falls back to Canvas when unavailable. The build also
produces Lumen.css and Lumen.mjs. To embed, serve them with three local
JPEGs. The module retains the staging helper's mountChord export.

```html
<link rel="stylesheet" href="./Lumen.css">
<div id="launcher" style="position:relative;height:720px"></div>
<script type="module">
  import { mountChord } from "./Lumen.mjs";
  const app = mountChord(document.querySelector("#launcher"), {
    images: { Lift: "./Lift.jpg", Pond: "./Pond.jpg", Coast: "./Coast.jpg" }
  });
  // Call app.close() when removing the host.
</script>
```

## Reproduce verification

The test target runs Blood checking, lint, core tests, the import-free
Wasm build and a geometry sweep. The Chrome test needs local Chrome,
Playwright and pngjs. It runs offline and rewrites the [captures](captures).
For each renderer and appearance it compares the entire opaque host card
pixel for pixel across three clarity stops, and checks that the glass
samples differ. It also measures the search bar, where a wash keeps text at
4.5:1 or better over the sky. The comparison covers web rendering only.

```sh
tools=$(mktemp -d)
npm install --prefix "$tools" playwright pngjs
NODE_PATH="$tools/node_modules" node prototypes/glass-spotlight/tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.
python3 -B prototypes/glass-spotlight/build.py apple
cd build/glass-spotlight/native
./bin/bk check
./bin/bk lint
./bin/bk test
for scene in default clear tinted light light-clear light-tinted typing \
    empty empty-light actions actions-light detail detail-light folder; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Native visual verification remains pending on an unlocked Mac. Check
`bk look`, keyboard focus, VoiceOver labels and announcements, large type,
contrast, both appearances and photo layering on Mac, iPhone, iPad and
Duo folded and unfolded in both orientations. Browser fold captures
exercise synthetic hinge geometry.
