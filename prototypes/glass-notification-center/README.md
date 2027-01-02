# Chime

Chime is a local Notification Center workbench. The live clock and calendar use
the host’s local time. The storage reading, reminders and seven notifications
are sample data. Replies, Focus and dismissal affect only this instance.
Reloading the page or reopening the app restores the demo.

![Chime in dark mode](captures/webgpu-dark-regular.png)

## Try it

- Open **3 more** under Messages. **Show less** folds the group back to
  the newest visible message. Use the chevrons, Page Up and Page Down, a
  vertical swipe or the wheel to move between pages. One swipe on a
  trackpad turns one page.
- Choose **Reply**, then **Thanks!** or **Cancel**. The canned reply stays
  local. **Mark Read** and **×** remove individual items. **Snooze** returns
  an item to the feed after ten minutes.
- Enable **Focus** to show only time-sensitive calendar alerts. **Clear All**
  removes every currently eligible item, including collapsed ones, and keeps
  filtered and snoozed items. **Restore** resets the sample inbox.
- Check the reminders, then cycle the appearance and clarity pills.
  The North Coast card stays opaque.
- Controls light up as the pointer goes down and act on release. Slide off
  to cancel and back on to take the press again. Blue only means on.
- Tab, Shift-Tab and arrows move between controls, Return and Space press
  them, and Escape closes the reply, then the groups, then the page. When a
  notification goes away, focus moves to the one that takes its place.
  Keyboard changes land at once.
- Rows glide on critically damped springs that turn around from wherever
  they are. Messages spread out from the newest one, and dismissing one
  closes the gap. Reduce Motion removes the travel.
- On short screens, switch between **Widgets** and **Inbox**. Narrow panes
  offer one widget at a time. Book mode places notifications to the right of
  the hinge. Tabletop puts them below it.

## Run from the repository root

Use the pinned Blood compiler, Python 3 and Node. All builds go under
`build/glass-notification-center/`. The staging script reads Chord's
packaging helpers and the existing Glint controls, glass renderers and
Coast artwork. The staged packages retain their original namespaces.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
python3 -B prototypes/glass-notification-center/build.py test
open build/glass-notification-center/Chime.html
```

Both Chime.html and Inline.html open offline from disk. Append
`?renderer=canvas` for software rendering or `?fold=book` and
`?fold=tabletop` for synthetic fold views. WebGPU falls back to Canvas.
For an embedded column, serve the generated module and stylesheet beside
the host page and supply an opaque local JPEG.

```html
<link rel="stylesheet" href="./Chime.css">
<div id="center" style="position:relative;height:920px"></div>
<script type="module">
  import { mountChord } from "./Chime.mjs";
  const center = mountChord(document.querySelector("#center"), {
    images: { Coast: "./Coast.jpg" }
  });
  // Call center.close() when removing the host to stop the timer.
</script>
```

## Verification

The [state model](core/src/center.blood), [widgets](core/src/widgets.blood)
and [drawer](core/src/drawer.blood) produce one frame and hit map for Wasm
and Apple. The test target runs checking, lint, the staged core suite,
a zero-import Wasm assertion, clock advancement and target sweeps.
The Chrome harness uses Playwright, pngjs and an installed Chrome.
It opens both pages offline, exercises the controls and rewrites the
[captures](captures). For each appearance and renderer it compares all
pixels of the host card across three clarity levels and separately checks
that the notification glass changes. It also measures the header, where a
wash keeps its text at 4.5:1 or better over the sunset.

```sh
tools=$(mktemp -d)
npm install --prefix "$tools" playwright pngjs
NODE_PATH="$tools/node_modules" node prototypes/glass-notification-center/tests/browser.cjs
# Add WebGPU or Canvas to run one renderer.

python3 -B prototypes/glass-notification-center/build.py apple
cd build/glass-notification-center/native
for scene in default clear tinted light light-clear light-tinted expanded \
    expanded-light reply reply-light focus empty empty-light widgets done; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

Native visual inspection is pending. On an unlocked Mac, run `bk look` and
check live clock updates, keyboard and VoiceOver navigation, enlarged text,
contrast, both appearances and gestures on Mac, iPhone, iPad and folded and
unfolded Duo in both supported orientations. Web fold screenshots and
pixel comparisons cover browser rendering only.
