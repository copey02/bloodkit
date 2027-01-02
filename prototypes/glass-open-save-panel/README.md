# Scribe

An offline Open and Save workbench for BloodKit. Each panel has its own in-memory tree of sample documents. Opening reports the selection count. Saving adds metadata and a reference to a bundled preview. New Folder creates a numbered directory and enters it. Closing the instance discards its workspace. No system picker, user file access, image encoding or cloud service is involved.

![Save panel](captures/webgpu-save.png)

## Try it

From this directory, with the repository's pinned Blood compiler and Node on PATH, run the following commands.

```sh
python3 -B build.py test
open ../../build/glass-open-save-panel/Scribe.html
```

The generated Scribe.html and Inline.html contain the Wasm module, artwork and both renderers. They work from a file URL. Append `?renderer=canvas`, `?fold=book` or `?fold=tabletop` to exercise specific paths.

- Use the three controls above the panel to switch Open/Save, Light/Dark and glass clarity.
- Use the current path to jump to a location. Back and Forward traverse history. Selecting another location after going back replaces the forward history.
- Each click toggles one file in Open mode. Search and tag filters clear hidden selections. Use the view button to cycle through list, icons and columns. A wide pane shows a preview. Compact panes prioritize the file names and actions. Scroll or swipe to reveal more files.
- In Save mode choose a source, edit Save As, toggle tag chips and cycle the format and preset. The size estimate is illustrative. Existing names are rejected case-insensitively. Cancel clears pending choices and retains saved entries.
- Arrow keys move the selection, or the highlight while the path menu is open. Return opens the selection, enters a selected folder or chooses the highlighted location. Escape closes the menu.
- Controls respond as the pointer goes down and act when it comes up. Slide off to cancel, slide back to re-arm.
- The path menu slides from the button that opened it and can turn around midway. Keyboard changes and Reduce Motion skip the movement. Results and errors replace the settings for about two seconds.
- Desktop lists use 24 pt rows. Touch lists use 44 pt rows. On a fold, the location rail and browser use separate panes. Short panes show fewer sidebar shortcuts. The path menu still offers all five locations.

## Implementation

The Blood model and layout in core/src own navigation, matching, selection, export metadata and the hit map. The build stages the existing Chord, Quill and glass packages into the ignored build directory. Changes to those copies stay local to Scribe. The ES module preserves the Chord bridge names. Pass an image URL map keyed by the bundled JPEG stems to mountChord, including BlueHour for the backdrop. Call close() on the returned instance when unmounting.

The Apple harness uses a generated bk new app, hosted Quill editors, accessibility targets and the Metal glass renderer. This prototype models file-panel interactions on a BloodKit canvas. It does not invoke NSOpenPanel or NSSavePanel.

## Verification

The test build checks and lints the staged code, runs the Blood suite, compiles Wasm and runs tests/wasm.cjs. The sweep checks module imports, bounds, target sizes, overlap and hinge exclusion. With Chrome installed and Playwright and pngjs available to Node, run `node tests/browser.cjs`, adding `WebGPU` or `Canvas` to run one renderer. It drives both offline pages, verifies the actual renderer, tests navigation and editing, and writes PNGs to captures/. For each renderer and appearance the test compares the host card byte for byte across three clarity settings and requires three distinct sidebar crops.

```sh
python3 -B build.py apple
cd ../../build/glass-open-save-panel/native
./bin/bk audit --engine native --no-cache --notes
./bin/bk audit --engine native --no-cache --stress --notes
for scene in save clear save-clear tinted grid light light-clear light-tinted \
    save-light save-light-clear save-light-tinted grid-light; do
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --notes
  BK_LOOK_SCENE=$scene ./bin/bk audit --engine native --no-cache --stress --notes
done
./bin/bk check
./bin/bk lint
./bin/bk test
./bin/bk build mac
./bin/bk build ios --resource "$PWD/media"
```

The `menu` and `menu-light` scenes open the path menu for captures. They are left out above because the audit flattens the menu and the list beneath it into one layer and reports them as overlapping.

Live acceptance remains pending on an unlocked Mac. Check the scenes with bk look, keyboard editing and VoiceOver. Exercise iPhone, iPad and folded and unfolded Duo in both orientations, with increased text size, contrast and both appearances. The browser fold captures are synthetic layouts.
