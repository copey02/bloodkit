# Mac input and presentation

Run from the repository root on an Apple silicon Mac with Xcode, Python 3.9 or later and an unlocked display. Each trial opens a background window near the right edge of the available desktop. Leave that area visible and avoid interacting with the window. A display change, a hidden window at either endpoint, a foreign input, an unexpected rendering path or a missing input invalidates the run. Use a new output directory for every invocation.

Warm-up requires a live display link and four consecutive drawable frames. If it times out with `visible=0`, check for a locked screen or a window covering the benchmark. A covered window can still receive display-link ticks while Metal drops every probe frame.

```sh
python3 -B Benchmarks/mac/test_metrics.py
./Benchmarks/run-mac.sh
```

The default measures a 120 Hz sequence of 72 drags. It requests 60 and 120 Hz from the window’s display link at eight start phases, three times each. Each repetition shuffles rates and phases using the repetition number as its seed. The actual display mode stays unchanged. Check the measured rate in each result. A request can be capped by the system.

## Repeat the full comparison

The [reference script](reference.py) runs 288 trials with 22,464 inputs. It includes the default drag run and uses four phases for the other eight configurations. It checks for one record per planned trial and verifies input and presentation counts, including empty frames. It compares the source and toolchain before each build and checks the display at both ends of every trial. It writes `reference.csv` only after all nine runs succeed.

```sh
# Keep the trace files and a combined CSV in a new directory.
python3 -B Benchmarks/mac/reference.py --run /tmp/bloodkit-mac-reference
# Read the retained trial summaries without opening a window.
python3 -B Benchmarks/mac/reference.py
# Summarize a local run again.
python3 -B Benchmarks/mac/reference.py --csv /tmp/bloodkit-mac-reference/reference.csv
```

Each table gives the median and range of per-trial statistics. The stalled column counts trials containing three consecutive waits of at least 12 ms. Only those trials have a first-stall index. A trial with one or two isolated long waits contributes to the long-wait timings even when it has no sustained stall.

## Choose a workload

| Workload | Input and content | Expected presentation |
|---|---|---|
| `drag` | 72 synthetic AppKit drags moving a single rectangle | Asynchronous drawable |
| `wheel` | 80 continuous 10 pt wheel inputs moving 18 shaped rows with alternating backgrounds | Synchronous step surface |
| `wheel-drawable` | The same wheel inputs and rows with the recent-scroll flag omitted in a temporary host copy | Asynchronous drawable |

The stock wheel follows the synchronous scroll-with-views path. The drawable variant isolates the earlier presentation choice. It uses the current shaping, drawing and pacing code. Both set the layer counts and send real glyphs and rectangles to Metal. All trials use `BK_TILED_SCROLL=0`.

The [driver](driver.m) calls the real canvas’s event handlers on the main thread. It checks the ordered coordinates or unique wheel timestamps that come through the BloodKit event queue. This measures the host from synthetic input through rendering. Hardware, the system’s input routing before the handler and a Blood application’s own `draw` and `on` work are outside the measurement.

## Separate the clocks

- **Input.** `--source loop` schedules against fixed 1/120 s deadlines on the polling thread. `--source queued` schedules on an independent serial queue and delivers to AppKit on main. Its record includes scheduled, produced and injected times. `--source relative` repeats the older wheel test’s 8 ms main-thread pump with 2 ms app-wide polls. A slow draw delays the next input in that mode. Window polling is the default for drags and app polling for wheel input.
- **Display link.** `--hz 0` preserves the host’s requested range. `--hz 60 120` compares two requests on the same screen. Warm-up samples actual link intervals after the window appears. An idle link can pause during input. The first injection is scheduled at the requested fraction of the estimated period after a warm-up tick. Scheduling delay is recorded.
- **Drawable presentation.** `--present-hz 60` requests at least 1/60 s per presented drawable in the temporary trace build. This controls queue pressure on a faster screen. It cannot reproduce the hardware, compositor or input schedule of a different display. Use `--drawables 2 3` to interleave two pool sizes on the test window. Both settings are diagnostic and apply only to drawable workloads.

```sh
./Benchmarks/run-mac.sh --workload wheel --source relative --phases 4
./Benchmarks/run-mac.sh --workload wheel-drawable --source relative --phases 4
./Benchmarks/run-mac.sh --workload wheel-drawable --source queued --present-hz 60 --drawables 2 3 --phases 4
./Benchmarks/run-mac.sh --workload wheel --source queued --plain --phases 4
```

[The builder](build.py) compiles the repository’s Mac host with ARC, strict Clang warnings and `-O2`. It inserts timestamp probes in temporary source copies and requires each site to match exactly once. `--plain` compiles directly from the checkout to check the cost of tracing. It omits the diagnostic controls, presentation handlers and internal timestamps. The window’s first reveal and at least 360 ms of warm-up precede measurement. The driver allows 400 ms for outstanding callbacks after the last input.

## Read a run

The runner prints a new temporary folder or uses `--output DIR`. Check for successful exit before using its results. A failed trial may leave partial files to diagnose.

- `environment.json` records Git revision, source hashes, host, tool versions and options. Each trial JSON includes display information before and after, warm-up ticks, all inputs, frame membership, host marks and GPU and presentation callback data. Raw monotonic times are seconds.
- `trials.csv` and `summary.md` report each trial. `lower_ms` and `upper_ms` are the two central observations of **injection to CPU return from drawing**, using all inputs. An even sample can straddle two latency bands. The median averages these values. P95 uses zero-based index `floor(0.95 * n)`. `producer_hz` and `input_hz` divide the number of intervals by elapsed time between the first and last samples.
- `batches.csv` records every submitted frame, including empty frames. In one batch the image represents the newest input. The earlier inputs are counted as superseded. `oldest_ms` and `newest_ms` preserve both ends. A release is classified by the last join or deadline mark since the preceding poll. The raw records retain every mark.
- `wait_ms` times only the call to `nextDrawable`. `wait_cpu_ms` is the rendering thread’s CPU time around that call, including the adjacent clock reads. `slow_count` counts waits of at least 12 ms. `first_stall` gives the zero-based start of the first three consecutive such waits. `slow_wait_ms` and `slow_cpu_ms` summarize the same long calls. `to_acquire_ms` and `to_commit_ms` start at the newest input and end at drawable return and command-buffer commit respectively.
- `present_ms` covers the newest input in batches with a positive drawable presentation timestamp. Coverage counts displayed, reported zero and missing callbacks separately. A zero timestamp is a reported drop. A missing callback is unknown. Empty submissions have separate counts. `display_gap_ms` uses adjacent submissions with two positive timestamps. A missing or dropped submission breaks the series. Step surfaces and plain runs have no drawable presentation sample.

[Two retained wheel trials](wheel_pair.csv) show every frame behind the comparison in [the results](../RESULTS.md#changing-the-time-a-drawable-must-stay-on-screen). These are the `min` cases in `reference.csv`. The `frame` and `first` columns count from zero. The latter identifies the first input in the batch. The last two columns give the gap from the previous presentation and the time from CPU return to the next input. The first gap and the last follow-up are blank in each trial.

## Earlier 60 Hz wheel traces

```sh
python3 -B Benchmarks/mac/legacy.py
```

[The retained measurements](legacy_wheel.csv) cover 12 runs of 80 wheel calls on a 2× Screens Virtual Display. A, B and C distinguish capture sets. The four trials in each set preserve their original pairing. The exact source snapshots cannot be recovered from the shared Git revision, so these labels carry no before/after claim.

The old harness stamped the start immediately before constructing the wheel event, “tick” after text shaping and “commit” just after `nextDrawable` returned. The CSV names those elapsed times `prepared_ms` and `acquired_ms`. The interval between them includes work before acquisition. It does not isolate time inside Metal. `event_us` uses a zero origin for each run. `until_next_us` is the interval from drawable return to the next recorded input, blank for the last record. The driver shared a single pending input stamp and omitted some calls from the output. Its writer also discarded the callback-completed flag. Every saved presentation timestamp was zero, so actual drops and missing callbacks cannot be separated.

See [the results and limits of the comparison](../RESULTS.md#mac-input-and-presentation).
