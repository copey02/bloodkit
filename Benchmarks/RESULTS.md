# BloodKit benchmark results

[Mac input and presentation](#mac-input-and-presentation) · [Album grid](#album-grid) · [Resize, mixed heights and folding](#resize-mixed-heights-and-folding) · [First rotation](#first-rotation-in-a-fresh-process) · [iPhone 17 Simulator baseline](#iphone-17-simulator-baseline)

## Mac input and presentation

A wheel input can reach drawable return in under 1 ms or take almost a full refresh. We reproduced both timings on the same Mac. Both trials had a median presentation gap of 16.67 ms. The slow path spent most of its extra time waiting for a drawable. Only the separate presentation timestamp tells us when Metal reported the frame on screen.

The [Mac protocol](mac/README.md) and [288 trial summaries](mac/reference.csv) cover 22,464 synthetic inputs. Run `python3 -B Benchmarks/mac/reference.py` for the tables with ranges, or add `--run /tmp/bloodkit-mac-reference` to repeat the experiment in a new directory.

### The current host and the asynchronous control

BloodKit [marks scrolling as recent](../bloodkit/mac/appkit/canvas/input_and_drag.inc#L39) even without adjacent AppKit views. For [300 ms](../bloodkit/mac/appkit/canvas/scroll.inc#L364), [rendering follows the window transaction](../bloodkit/mac/appkit/rendering.inc#L29). All measured stock wheel frames used the step surface. It has no drawable presentation timestamp. The async control removes that one scroll marker in a temporary copy. It keeps the same text shaping, row drawing and pacing code.

The drag producer schedules against fixed 120 Hz deadlines. For wheel input, the relative producer waits at least 8 ms between injections on the main thread. The queued producer schedules 120 inputs per second on a separate queue and delivers them on the main thread. “Plain” means the host was built without probes.

Rates and times below are medians of per-trial statistics. Parentheses give the full range of trial medians. “All inputs” and P95 time injection to CPU return from drawing. “Newest” measures the same interval for only the last input in each batch. “Presented” runs from the newest input to a positive Metal presentation timestamp. Superseded inputs share a frame with a later one. A dash means the measurement was unavailable.

| Case | Link (Hz) | Inputs/s | All inputs (ms) | P95 (ms) | Newest (ms) | Presented (ms) | Superseded |
|---|---:|---:|---:|---:|---:|---:|---:|
| Drag | 60 | 119.98 | 7.17 (3.34–11.27) | 15.33 | 0.20 | 13.87 | 886/1,728 |
| Drag | 120 | 119.96 | 0.15 (0.12–0.38) | 0.24 | 0.15 | 13.84 | 24/1,728 |
| Drag, plain | 60 | 120.05 | 7.06 (3.34–12.03) | 12.29 | 0.18 | — | 451/864 |
| Drag, plain | 120 | 119.89 | 0.17 (0.12–1.04) | 0.61 | 0.16 | — | 49/864 |
| Wheel, relative | 60 | 102.36 | 1.55 (1.33–16.67) | 6.12 | 1.54 | — | 36/960 |
| Wheel, relative | 120 | 101.85 | 1.56 (1.32–4.09) | 8.41 | 1.55 | — | 16/960 |
| Wheel, queued | 60 | 120.00 | 1.38 (1.14–1.51) | 2.47 | 1.38 | — | 0/960 |
| Wheel, queued | 120 | 120.00 | 1.39 (1.14–1.89) | 1.67 | 1.39 | — | 4/960 |
| Wheel, queued plain | 60 | 120.00 | 1.49 (1.17–2.62) | 3.12 | 1.49 | — | 23/960 |
| Wheel, queued plain | 120 | 120.01 | 1.44 (1.23–2.25) | 1.83 | 1.44 | — | 2/960 |
| Async, relative | 60 | 112.63 | 8.76 (8.50–9.27) | 16.91 | 0.60 | 14.45 | 438/960 |
| Async, relative | 120 | 108.75 | 0.53 (0.49–0.65) | 0.72 | 0.53 | 13.52 | 0/960 |
| Async, queued | 60 | 120.00 | 4.86 (2.78–5.44) | 9.41 | 0.72 | 16.56 | 474/960 |
| Async, queued | 120 | 120.01 | 0.66 (0.59–4.90) | 1.31 | 0.66 | 15.37 | 18/960 |

At 60 Hz the drag test submitted 842 frames for 1,728 inputs. The median time to return from drawing was 8.74 ms for the oldest input in a batch and 0.20 ms for the newest. Keeping only the newest timestamp would hide most of that difference. At 120 Hz, 1,704 frames carried the same number of inputs.

### Changing the time a drawable must stay on screen

The control requested at least 1/60 s between presentations with `presentDrawable:afterMinimumDuration:`. The screen remained at 120 Hz. This puts pressure on the drawable queue without changing the screen mode. A trial has a stall when at least three consecutive acquisitions take 12 ms or longer. Long waits count all individual acquisitions of at least 12 ms. “Wait” covers only `nextDrawable`. “To drawable” also includes the time from the newest input through preparation.

| Producer | Link (Hz) | Pool | Inputs/s | Wait (ms) | To drawable (ms) | Presented (ms) | Trials with stalls | Long waits |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Relative | 60 | 2 | 83.98 | 0.33 (0.03–13.87) | 8.53 | 30.39 | 8/12 | 250/696 |
| Relative | 60 | 3 | 97.17 | 0.04 (0.03–12.69) | 1.13 | 31.38 | 4/12 | 100/622 |
| Relative | 120 | 2 | 61.19 | 14.01 (8.46–14.40) | 16.48 | 40.06 | 11/12 | 740/956 |
| Relative | 120 | 3 | 62.03 | 13.82 (1.79–14.41) | 16.50 | 56.71 | 11/12 | 758/952 |
| Queued | 60 | 2 | 120.10 | 0.04 (0.03–4.99) | 1.05 | 23.97 | 1/12 | 12/483 |
| Queued | 60 | 3 | 120.00 | 0.04 (0.03–0.04) | 1.03 | 20.42 | 0/12 | 1/487 |
| Queued | 120 | 2 | 119.69 | 12.98 (5.59–14.64) | 14.82 | 38.41 | 10/12 | 256/491 |
| Queued | 120 | 3 | 119.28 | 12.50 (0.08–14.73) | 14.34 | 54.07 | 10/12 | 264/513 |

Without a duration request, none of 5,456 traced drawable calls reached 12 ms. With it, 2,381 of 5,200 calls did, and 55 of 96 trials had sustained stalls. With relative input, a 120 Hz link and two drawables, the long calls took 14.75 ms of wall time but used 0.062 ms of rendering-thread CPU time. This is consistent with waiting for a free drawable. The CPU clock measures only the rendering thread.

The [frame records for two trials](mac/wheel_pair.csv) illustrate the difference. Both used relative input, a 60 Hz link request, two drawables and the same minimum duration. Both had 16.67 ms median gaps between displayed frames.

| First repetition | Inputs/s | Frames for 80 inputs | Median wait | Median to drawable | Median to display | Long waits |
|---|---:|---:|---:|---:|---:|---:|
| `r1-60hz-p1-d2` | 105.28 | 46 | 0.034 ms | 0.89 ms | 30.11 ms | 0 |
| `r1-60hz-p3-d2` | 65.55 | 72 | 13.574 ms | 16.46 ms | 39.80 ms | 49 |

The relative producer injects on the drawing thread. In the second trial, the first sustained wait started at frame 11, counting from zero. After all 49 long waits, the next injection arrived within 0.5 ms of the previous draw returning. More frames carried just one input, keeping pressure on the queue. The last release came from a pacing deadline in 36 batches and from another input in five. In the faster trial those counts were 12 and 32. With three drawables, the corresponding two trials took 1.03 and 16.35 ms to drawable return. The trials vary even at a fixed start phase.

The separate producer kept delivering close to 120 inputs/s. With a 60 Hz link, only one of its 24 trials stalled, compared with 12 of 24 on the relative producer. Requesting a 120 Hz link while still requiring 1/60 s per presentation led to stalls in 20 of 24 queued trials. The producer can amplify the difference, and a slow drawable queue can also stall the host independently.

### What the earlier 60 Hz traces measured

The earlier driver requested a 120 Hz link on a 2× Screens Virtual Display whose maximum was 60 Hz. The link periods in the [12 saved trials](mac/legacy_wheel.csv) were 16.615–17.382 ms. The driver called its last mark “commit” but took it when `nextDrawable` **returned**, before submitting the frame. Its shared pending timestamp retained only the newest wheel input. The files contain 769 records for 960 calls and **no positive presentation times**. They cannot establish input-to-display latency or a frame drop rate.

Two adjacent unoccluded runs, A1 and A2, had lower middle times of 16.535 ms and 0.601 ms to that mark. Grouping the individual records shows where the extra time was spent.

| Input to drawable return | Records | Through text shaping | After shaping | At least 12 ms after shaping | Next recorded input within 0.5 ms |
|---|---:|---:|---:|---:|---:|
| Under 2 ms | 206 | 0.540 ms | 0.049 ms | 0/206 | 0/204 |
| 15–18 ms | 270 | 0.718 ms | 15.684 ms | 258/270 | 250/264 |

These are medians of separate intervals in two selected bands. The other 293 records are in the CSV. A final record has no next input. Run `python3 -B Benchmarks/mac/legacy.py` for the individual trials and counts. The two bands also occur within one run. Occlusion alone cannot explain them.

The old interval after shaping includes work outside `nextDrawable`. The new probe brackets the call, times the rendering thread’s CPU use during it, and records command submission and presentation separately.

### Conditions and limits

- Recorded 2026-12-26 on an Apple M1 Max with a mirrored 1920 × 1080 display at 1×, 120 Hz. macOS 27.3 (26C5035r), Xcode 27.3 (27C47), Python 3.15.3. Measured revision `62b52a86f9555327cfbd8ebcb5e6b66b244c7f29`. The host and driver hashes and toolchain matched across all nine builds. Display identity matched at both endpoints of every trial.
- Three repetitions per setting with shuffled rates and starting phases. The traced drag test used eight phases. All other cases used four. Each trial opened a new background window. The warm-up link samples matched both requested rates. No hardware 60 Hz display was available. A minimum duration on this screen cannot establish the exact cause of the earlier virtual-display timings.
- The driver saw 17,563 frames and 4,901 superseded inputs. All 10,656 traced drawable frames had positive presentation timestamps, with zero reported drops or missing callbacks. The remaining frames were 3,784 traced step surfaces and 3,123 plain submissions. No frame was empty.
- The Mac was busy. One-minute load averages ranged from 21.39 to 156.84. The largest trial P95 for CPU return was 177.80 ms in the plain 60 Hz drag run `r2-60hz-p3`. All trials are included.
- Timing starts at synthetic event construction, after physical input and system routing. The driver calls real AppKit handlers and the Metal renderer. Application-specific Blood code is outside the sample. The plain runs omit the trace probes. The workloads ran one after another under varying load, so differences between them cannot isolate the cost of tracing.
- The table includes one complete invocation. A previous centered-window run stopped before its first wheel sample because the window was fully covered. The final driver placed the window near the right edge and required a live link plus four consecutive drawable frames before starting each trial.

## Album grid

On 2026-12-26 the [grid benchmark](albums/README.md) at `4710363` ran on an Apple M1 Max with macOS 27.3 (26C5035r), Xcode 27.3 (27C47) and Blood 0.0.22. The AppKit viewport was 1100 × 700 pt and Mac Catalyst was 1330 × 998 pt, both at 1×. Each host ran three pairs per size. Compare builds within a host because their viewport sizes and overscan differ.

All [528 steps](albums/reference.csv) across 24 processes passed the texture binding and residency checks. The 8,028 requests yielded 8,028 accepted replies and 1,188 evictions. Every trial visited all 320 covers and revisited cover 240 without decoding another image. Run `python3 -B Benchmarks/albums/report.py Benchmarks/albums/reference.csv` to check the recorded steps and reproduce both tables.

These measurements predate the 64 MiB per-window artwork budget introduced in #27.

The stock cache kept 256 of the smaller covers and 244 of the larger ones. Returning to the first cover took 17.66–18.99 ms across the four stock medians, including reloading the first screen. Keeping all 320 covers reduced the corresponding medians to 1.93–2.90 ms and required another 5.33 MiB or 25.33 MiB of texture data including mipmaps. Forward p95 varied in both directions. These are times to a matching CPU submission, with no scanout or physical phone measurement.

| Host | Side | Policy | Entries | Pool MiB | Forward p50 / p95 ms | Warm ms | Return ms | Reloaded |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| mac | 128 | stock | 256 | 21.33 | 11.72 / 32.93 | 1.69 | 18.99 | 18 |
| mac | 128 | retain | 320 | 26.67 | 11.61 / 36.69 | 1.31 | 1.93 | 0 |
| mac | 256 | stock | 244 | 81.33 | 15.10 / 36.66 | 1.51 | 18.93 | 18 |
| mac | 256 | retain | 320 | 106.67 | 11.85 / 31.88 | 3.08 | 2.72 | 0 |
| catalyst | 128 | stock | 256 | 21.33 | 10.88 / 18.99 | 1.32 | 17.66 | 40 |
| catalyst | 128 | retain | 320 | 26.67 | 11.24 / 19.71 | 2.02 | 2.01 | 0 |
| catalyst | 256 | stock | 244 | 81.33 | 19.34 / 19.74 | 3.36 | 17.81 | 40 |
| catalyst | 256 | retain | 320 | 106.67 | 18.63 / 21.74 | 2.25 | 2.90 | 0 |

| Host | Side | Policy | Hits ≤64 / ≥224 (ns) | Replies without / with eviction (µs) | Canceled | Late |
|---|---:|---|---:|---:|---:|---:|
| mac | 128 | stock | 115.41 / 1582.62 | 0.29 / 9.94 | 0 | 0 |
| mac | 128 | retain | 118.57 / 1833.63 | 0.43 / — | 0 | 0 |
| mac | 256 | stock | 113.95 / 1499.94 | 0.30 / 7.59 | 0 | 0 |
| mac | 256 | retain | 112.81 / 1219.25 | 0.36 / — | 0 | 0 |
| catalyst | 128 | stock | 91.55 / 607.44 | 0.22 / 4.54 | 0 | 0 |
| catalyst | 128 | retain | 90.39 / 606.67 | 0.29 / — | 0 | 0 |
| catalyst | 256 | stock | 91.90 / 591.41 | 0.22 / 4.45 | 0 | 0 |
| catalyst | 256 | retain | 93.06 / 631.12 | 0.31 / — | 0 | 0 |

The second table groups forward steps by their final cache size and whether they evicted any entries. The highest combined time spent in successful lookups and accepted reply handlers in a single forward step was 260.04 µs. This excludes misses, background decoding, GPU work and time waiting for a frame. These samples alone give little reason to increase the default limits or replace the eviction algorithm.

## Resize, mixed heights and folding

On 2026-12-27 the [layout benchmark](layout/README.md) on top of `0f1be94` ran on an Apple M1 Pro with macOS 27.2 (26B123), Xcode 27.2 (27B52) and Blood 0.0.24. Each scenario ran in five fresh processes. Times are CPU milliseconds per frame in a headless window, from `draw` to the committed Metal commands. They leave out native views, the wait for a drawable and the GPU.

The `form_resize_200` baseline predates the text-wrapping optimizations in #20 and #24.

| Scenario | Frames | p50 | p95 | p99 | Slowest 1% | Max | > 8.33 ms | > 16.67 ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `form_resize_200` | 600 | 16.72 | 18.71 | 19.77 | 20.28 | 21.14 | 600 | 307 |
| – narrow | 300 | 16.79 | 18.74 | 19.77 | 20.06 | 20.42 | 300 | 156 |
| – widen | 300 | 16.68 | 18.71 | 19.82 | 20.50 | 21.14 | 300 | 151 |
| `mixed_rows_100k` | 600 | 0.39 | 4.08 | 4.39 | 4.52 | 4.77 | 0 | 0 |
| – steady | 500 | 0.37 | 0.56 | 0.79 | 0.85 | 0.91 | 0 | 0 |
| – jump | 100 | 4.02 | 4.41 | 4.77 | 4.77 | 4.77 | 0 | 0 |
| `duo_width_flip` | 300 | 7.48 | 8.39 | 9.27 | 10.80 | 13.86 | 17 | 0 |
| – unfold | 150 | 7.89 | 8.70 | 9.28 | 11.57 | 13.86 | 17 | 0 |
| – fold | 150 | 2.31 | 2.53 | 2.79 | 2.79 | 2.79 | 0 | 0 |

Resizing a form of 200 wrapping rows misses the 120 Hz budget in every frame, and the 60 Hz budget in about half of them. Every row is measured again at every width, on screen or not. Encoding takes 0.03 ms of that at the median, so the time goes into `draw` and layout. The medians of the five runs were 16.71–16.77 ms.

The list of 100,000 mixed rows stays within 8.33 ms, also when it jumps to rows not measured before. Opening the foldable costs more than closing it, because it lays out two columns and the whole detail form at a new width.

## First rotation in a fresh process

On 2026-12-26 the [current protocol](README.md#what-each-pair-measures) ran at `d3fd681` on an Apple M1 Pro, macOS 27.2 (26B123), Xcode 27.2 (27B52), Blood 0.0.22 and iPhone 17 Simulator running iOS 27.2 (24B8117). The [60 raw samples](ios-fresh-process.csv) include all five scenarios, with PIDs recorded at launch and rotation. The memory columns use MiB.

All 24 processes had distinct PIDs. All 12 searches matched the expected query, count of 200 and first title. Each new rotation process drew its first frame and settled for 800 ms before the measurement. All 12 rotated from 402 × 874 to 874 × 402 points and returned to portrait.

Three pairs per mode. The table gives the median and full range for rotation alone. M = million instructions. Totals are computed within a run before taking the median.

| Tiles | App | App M | backboardd M | Total M | Footprint MiB |
|---|---|---:|---:|---:|---:|
| off | UIKit | 424.2 (424.1–458.5) | 242.7 (242.1–249.0) | 673.2 (666.3–701.2) | 23.2 (23.1–23.2) |
| off | BloodKit | 946.1 (853.3–966.6) | 396.1 (380.0–401.3) | 1326.0 (1254.6–1362.6) | 23.9 (23.7–24.0) |
| on | UIKit | 552.1 (486.8–552.7) | 238.3 (236.0–245.6) | 790.5 (722.8–798.3) | 23.3 (23.1–23.3) |
| on | BloodKit | 905.3 (894.0–918.7) | 312.7 (307.6–325.4) | 1218.0 (1201.7–1244.1) | 23.1 (22.9–23.3) |

BloodKit used more app instructions than UIKit in each of these six pairs. Only BloodKit uses tiles. Both apps share the simulator's backboardd, UIKit ran first and the sample is small. These counters cannot establish physical device frame rates. The earlier baseline below used a different revision and included prior interactions in the rotation process, so a change between tables cannot isolate the effect of verifying search.

## iPhone 17 Simulator baseline

Measured on 2026-12-25 with BloodKit at `e161b61` and the early simulator benchmark harness. Apple M1 Pro, 32 GiB, macOS 27.2 (26B123), Xcode 27.2 (27B52), iOS 27.2 Simulator (24B8117). The tables include every run of one complete invocation. The `v0.1.0` protocol used the same process for search and rotation. The [current runner](README.md) measures the first rotation in a fresh process.

All 12 searches passed. UIKit and BloodKit each reported this exact result in every pair with tiles off and on.

```text
DONE SEARCH_20 query="deliciosa - bed 11 #" count=200 first="Monstera Deliciosa - Bed 11 #11"
```

The host sampled search counters before the driver checked the rows. BloodKit's check scrolls through the virtual list, which can affect caches and memory in the subsequent rotation measurement. All 12 runs rotated from 402 × 874 to 874 × 402 points and returned to portrait.

3 UIKit/BloodKit pairs per mode. Median (min–max). M = million instructions.

### Tiles off

| Scenario | App | Launch ms | App M | backboardd M | Total M | Footprint MiB |
|---|---|---:|---:|---:|---:|---:|
| Cold launch to first frame | UIKit | 1179.6 (951.5–1220.5) | 6928.6 (6831.1–7441.0) | 402.6 (383.2–418.2) | 7346.8 (7214.3–7843.7) | 22.6 (22.6–22.6) |
| Cold launch to first frame | BloodKit | 952.2 (951.2–1026.7) | 6751.3 (6691.1–6997.8) | 394.8 (389.0–399.0) | 7146.1 (7090.1–7386.8) | 23.1 (23.0–23.3) |
| Open page from row | UIKit | — | 623.6 (577.3–624.7) | 638.5 (606.5–651.0) | 1231.2 (1215.8–1274.7) | 24.9 (24.8–24.9) |
| Open page from row | BloodKit | — | 751.2 (741.0–765.0) | 522.1 (514.3–565.1) | 1287.0 (1255.3–1316.3) | 24.6 (24.5–24.9) |
| Open sheet | UIKit | — | 566.6 (562.8–579.6) | 505.8 (505.8–506.9) | 1073.5 (1068.6–1085.3) | 26.0 (25.9–26.0) |
| Open sheet | BloodKit | — | 551.6 (550.8–553.6) | 320.1 (315.9–321.4) | 870.9 (869.6–873.0) | 25.9 (25.8–26.2) |
| Search 20 characters | UIKit | — | 2183.5 (2182.2–2193.9) | 539.4 (492.3–540.8) | 2721.6 (2686.2–2724.3) | 30.4 (30.2–30.5) |
| Search 20 characters | BloodKit | — | 484.0 (479.3–487.8) | 277.8 (275.7–288.8) | 763.6 (757.1–772.9) | 31.2 (31.2–31.7) |
| Rotate | UIKit | — | 375.9 (374.9–410.9) | 244.7 (243.5–256.2) | 620.5 (618.4–667.1) | 30.9 (30.6–31.0) |
| Rotate | BloodKit | — | 568.6 (568.0–612.5) | 388.5 (380.1–392.2) | 960.3 (957.1–992.6) | 31.8 (31.8–32.2) |

### Tiles on

| Scenario | App | Launch ms | App M | backboardd M | Total M | Footprint MiB |
|---|---|---:|---:|---:|---:|---:|
| Cold launch to first frame | UIKit | 919.4 (846.1–1139.5) | 7086.3 (6725.7–7489.3) | 394.5 (386.3–485.0) | 7480.8 (7112.0–7974.3) | 22.7 (22.6–22.8) |
| Cold launch to first frame | BloodKit | 1260.0 (847.3–2482.1) | 6794.4 (6533.9–6937.6) | 419.6 (392.1–477.1) | 7186.5 (6953.4–7414.7) | 22.8 (22.7–22.8) |
| Open page from row | UIKit | — | 580.3 (580.2–619.5) | 458.3 (407.5–530.5) | 1038.6 (1027.0–1110.7) | 25.0 (24.8–25.0) |
| Open page from row | BloodKit | — | 769.3 (613.6–771.0) | 414.3 (405.0–484.5) | 1176.0 (1098.0–1183.7) | 24.5 (24.3–24.5) |
| Open sheet | UIKit | — | 578.8 (561.9–580.4) | 503.0 (501.7–505.8) | 1080.5 (1067.7–1083.4) | 26.1 (26.0–26.1) |
| Open sheet | BloodKit | — | 550.1 (539.7–566.6) | 326.6 (323.5–327.3) | 877.5 (866.4–890.0) | 26.0 (25.7–26.0) |
| Search 20 characters | UIKit | — | 2184.7 (2183.7–2184.7) | 529.7 (516.1–536.3) | 2714.4 (2700.8–2720.1) | 30.4 (30.3–30.5) |
| Search 20 characters | BloodKit | — | 510.4 (510.4–515.7) | 365.2 (357.2–384.9) | 875.7 (867.6–900.5) | 31.2 (31.0–31.2) |
| Rotate | UIKit | — | 410.1 (376.9–410.2) | 240.1 (234.3–242.1) | 644.4 (617.0–652.3) | 30.9 (30.9–31.0) |
| Rotate | BloodKit | — | 521.8 (502.4–628.2) | 325.1 (315.4–331.9) | 837.3 (827.5–960.0) | 31.8 (31.7–31.9) |

### Raw measurements

Each row gives one scenario in execution order. Times include simctl startup and end at the first-frame signal. Instructions and bytes are unscaled. Footprint and resident size are snapshots at the end of each window.

| Tiles | Pair | App | Scenario | Launch ms | App instructions | backboardd instructions | Total instructions | Footprint bytes | Resident bytes |
|---|---:|---|---|---:|---:|---:|---:|---:|---:|
| off | 1 | UIKit | launch | 951.533875 | 7441031685 | 402620215 | 7843651900 | 23693664 | 195887104 |
| off | 1 | UIKit | open_page | — | 577262331 | 638494167 | 1215756498 | 26134880 | 204193792 |
| off | 1 | UIKit | open_sheet | — | 579583980 | 505761959 | 1085345939 | 27298144 | 211025920 |
| off | 1 | UIKit | search_20 | — | 2193914287 | 492317377 | 2686231664 | 32033216 | 274350080 |
| off | 1 | UIKit | rotate | — | 410905366 | 256159592 | 667064958 | 32459200 | 275906560 |
| off | 1 | BloodKit | launch | 952.18125 | 6997766493 | 388999003 | 7386765496 | 24480120 | 215056384 |
| off | 1 | BloodKit | open_page | — | 751178872 | 565098496 | 1316277368 | 26085752 | 221462528 |
| off | 1 | BloodKit | open_sheet | — | 553613039 | 315949771 | 869562810 | 27478416 | 228884480 |
| off | 1 | BloodKit | search_20 | — | 487816323 | 275747681 | 763564004 | 33212912 | 285605888 |
| off | 1 | BloodKit | rotate | — | 612509187 | 380120115 | 992629302 | 33786352 | 287555584 |
| off | 2 | UIKit | launch | 1220.54675 | 6831115941 | 383196844 | 7214312785 | 23660896 | 195149824 |
| off | 2 | UIKit | open_page | — | 624693472 | 606479737 | 1231173209 | 25987424 | 203833344 |
| off | 2 | UIKit | open_sheet | — | 566550677 | 506912105 | 1073462782 | 27117920 | 210649088 |
| off | 2 | UIKit | search_20 | — | 2183537370 | 540769504 | 2724306874 | 31689152 | 273874944 |
| off | 2 | UIKit | rotate | — | 375859782 | 244651711 | 620511493 | 32065984 | 275546112 |
| off | 2 | BloodKit | launch | 1026.68775 | 6691069351 | 399017895 | 7090087246 | 24234384 | 214286336 |
| off | 2 | BloodKit | open_page | — | 764954872 | 522073523 | 1287028395 | 25807248 | 220971008 |
| off | 2 | BloodKit | open_sheet | — | 551573904 | 321445672 | 873019576 | 27150760 | 228376576 |
| off | 2 | BloodKit | search_20 | — | 484025789 | 288842599 | 772868388 | 32705032 | 285442048 |
| off | 2 | BloodKit | rotate | — | 568047801 | 392219970 | 960267771 | 33327624 | 287293440 |
| off | 3 | UIKit | launch | 1179.616667 | 6928629865 | 418167213 | 7346797078 | 23693664 | 195510272 |
| off | 3 | UIKit | open_page | — | 623640520 | 651038520 | 1274679040 | 26102112 | 203915264 |
| off | 3 | UIKit | open_sheet | — | 562780012 | 505819211 | 1068599223 | 27248992 | 210763776 |
| off | 3 | UIKit | search_20 | — | 2182178363 | 539436827 | 2721615190 | 31918528 | 273743872 |
| off | 3 | UIKit | rotate | — | 374916059 | 243527226 | 618443285 | 32393664 | 275431424 |
| off | 3 | BloodKit | launch | 951.243916 | 6751274095 | 394795040 | 7146069135 | 24168824 | 214269952 |
| off | 3 | BloodKit | open_page | — | 741038753 | 514252561 | 1255291314 | 25659792 | 220839936 |
| off | 3 | BloodKit | open_sheet | — | 550790958 | 320069515 | 870860473 | 27019664 | 228245504 |
| off | 3 | BloodKit | search_20 | — | 479326711 | 277754095 | 757080806 | 32721392 | 285425664 |
| off | 3 | BloodKit | rotate | — | 568565047 | 388545418 | 957110465 | 33294832 | 287227904 |
| on | 1 | UIKit | launch | 846.082833 | 7489261986 | 485019021 | 7974281007 | 23873912 | 196018176 |
| on | 1 | UIKit | open_page | — | 580211740 | 530483096 | 1110694836 | 26233208 | 203816960 |
| on | 1 | UIKit | open_sheet | — | 580406466 | 502999479 | 1083405945 | 27363704 | 210698240 |
| on | 1 | UIKit | search_20 | — | 2184737956 | 529651082 | 2714389038 | 32033240 | 274071552 |
| on | 1 | UIKit | rotate | — | 410089472 | 234281047 | 644370519 | 32541144 | 275726336 |
| on | 1 | BloodKit | launch | 1260.000292 | 6533889044 | 419553157 | 6953442201 | 23775608 | 213467136 |
| on | 1 | BloodKit | open_page | — | 613568853 | 484463061 | 1098031914 | 25479568 | 220495872 |
| on | 1 | BloodKit | open_sheet | — | 539743562 | 326631517 | 866375079 | 26954152 | 227934208 |
| on | 1 | BloodKit | search_20 | — | 515677566 | 384862421 | 900539987 | 32475656 | 285114368 |
| on | 1 | BloodKit | rotate | — | 502378393 | 325112647 | 827491040 | 33212936 | 287014912 |
| on | 2 | UIKit | launch | 919.350875 | 7086329371 | 394483901 | 7480813272 | 23824736 | 195887104 |
| on | 2 | UIKit | open_page | — | 580273943 | 458344405 | 1038618348 | 26233184 | 203915264 |
| on | 2 | UIKit | open_sheet | — | 578791634 | 501688309 | 1080479943 | 27396448 | 210812928 |
| on | 2 | UIKit | search_20 | — | 2183724193 | 536341705 | 2720065898 | 31820224 | 273858560 |
| on | 2 | UIKit | rotate | — | 410186911 | 242099899 | 652286810 | 32377280 | 275693568 |
| on | 2 | BloodKit | launch | 2482.051667 | 6794396606 | 392090178 | 7186486784 | 23890296 | 213647360 |
| on | 2 | BloodKit | open_page | — | 771046806 | 404954363 | 1176001169 | 25708920 | 220381184 |
| on | 2 | BloodKit | open_sheet | — | 566580410 | 323451337 | 890031747 | 27265424 | 227835904 |
| on | 2 | BloodKit | search_20 | — | 510403045 | 357155135 | 867558180 | 32672264 | 284934144 |
| on | 2 | BloodKit | rotate | — | 521809649 | 315445002 | 837254651 | 33425928 | 286883840 |
| on | 3 | UIKit | launch | 1139.508834 | 6725685064 | 386276385 | 7111961449 | 23677280 | 194740224 |
| on | 3 | UIKit | open_page | — | 619518346 | 407450878 | 1026969224 | 26052960 | 203800576 |
| on | 3 | UIKit | open_sheet | — | 561903226 | 505812422 | 1067715648 | 27265376 | 210698240 |
| on | 3 | UIKit | search_20 | — | 2184707044 | 516126820 | 2700833864 | 31885760 | 273842176 |
| on | 3 | UIKit | rotate | — | 376944082 | 240098235 | 617042317 | 32426432 | 275677184 |
| on | 3 | BloodKit | launch | 847.349458 | 6937576750 | 477076989 | 7414653739 | 23873912 | 213975040 |
| on | 3 | BloodKit | open_page | — | 769334569 | 414328189 | 1183662758 | 25643384 | 220495872 |
| on | 3 | BloodKit | open_sheet | — | 550128306 | 327342370 | 877470676 | 27232680 | 227901440 |
| on | 3 | BloodKit | search_20 | — | 510449876 | 365224933 | 875674809 | 32688648 | 285016064 |
| on | 3 | BloodKit | rotate | — | 628188729 | 331855273 | 960044002 | 33393160 | 286916608 |
