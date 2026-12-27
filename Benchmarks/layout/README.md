# Resize, mixed heights and folding

Time the CPU work of a frame while a window is resized, a long list of uneven rows scrolls, or a foldable opens and closes. The windows are headless: nothing appears on screen, and the benchmark runs with the display locked or over SSH. It needs a Mac with a Metal GPU.

## Reproduce

Use an Apple silicon Mac, Xcode, the Blood version pinned in `workspace.blood`, and Python 3.9 or later. Leave the Mac idle while it measures.

```sh
./Benchmarks/run-layout.sh --out /tmp/bk-layout
python3 -B Benchmarks/layout/report.py /tmp/bk-layout
python3 -B Benchmarks/layout/test_report.py
```

The output directory must be new. Omit `--out` for a timestamped directory under `build/`. Each scenario runs in five fresh processes. Use `--runs N` for another number and `--scenario NAME` for one scenario. Together they take under a minute, including the release build.

The runner prints a table and writes it to `summary.md`. `results.json` has the same numbers, the median of each run, and the toolchain, source revision and file hashes from `run.json`. One CSV per process has every frame. The second command checks the logs and summarizes them again.

## Scenarios

| Name | Measured frames per run | Work |
|---|---:|---|
| `form_resize_200` | 120 | A Mac form of 200 wrapping text rows. The window goes from 800 pt to 360 and back to 796, about 7 pt a frame. No width comes twice. |
| `mixed_rows_100k` | 120 | A Mac list of 100,000 rows with wrapping titles and subtitles, badges and values. It scrolls 48 pt a frame, and every sixth frame jumps to a distant row. |
| `duo_width_flip` | 60 | An iOS page with a form above a list of 20 sections and 4,000 mixed rows, and a detail form. It alternates between one 390 pt page and an open 820 pt window with a 320 pt list column and a 500 pt detail. |

Every window is 800 pt high. The Mac scenarios draw at 2× and the iOS one at 3×. Each process first draws 20 frames that are not measured. Before each flip, the third scenario scrolls to new rows, opens another detail and waits for the list to come to rest. Those frames are in the CSV as `prepare` and not in the results.

New widths and new rows matter because the host remembers the line breaks of up to 4,096 texts. A form that returns to a recent width takes about 0.5 ms, so repeating widths would hide the cost of wrapping.

## What a frame time includes

`stage.py` copies the framework into a temporary workspace. There `bench.blood` calls the per-frame functions that apps run, `ui_mac_live_tick` and `ui_ios_frame`. A frame time covers `draw`, layout, text measurement, drawing the rows into buffers, and encoding and committing the Metal commands. Three things differ from an app:

- A texture of the same size takes the place of the drawable. Making it and waiting for the GPU are left out of the frame time. The CSV has `gpu_ms` and `wait_ms`.
- The window has no native views. AppKit or UIKit layout, native controls, accessibility trees and scroll views are missing, and controls would be drawn by Metal.
- Scroll tiles are off.

The iOS scenario runs the iOS layout code on the Mac, with the Mac's fonts and CPU. Its size class follows the width, and its safe areas are empty. So these numbers compare revisions on one Mac. They are not frame rates, and say little about a physical phone. Use the [Mac input tests](../mac/README.md) for live windows and presentation.

## Statistics

All measured frames of all runs are sorted together. p50, p95 and p99 are the values at position `count × p / 100`, counted from zero, as in the Mac tests. “Slowest 1%” is the mean of the slowest 1% of the frames, rounded up to a whole frame. The last two columns count frames over the budgets of 120 Hz and 60 Hz.

The report refuses a run with missing frames, an empty frame, the wrong number or width of surfaces, a repeated form width, form rows that do not get taller as the window narrows, or a list that was still moving before a flip.
