# BloodKit benchmarks

Run the [Mac input and presentation tests](mac/README.md) on a Mac with a visible display.
The [album grid comparison](albums/README.md) exercises both AppKit and Mac Catalyst with 320 local covers.
The [layout benchmark](layout/README.md) times window resizes, 100,000 rows of mixed heights and fold transitions without opening a window.
The [results](RESULTS.md) include both platforms and the limits of each measurement.

## iOS Simulator

[Fresh-process measurements](RESULTS.md#first-rotation-in-a-fresh-process) · [Earlier baseline](RESULTS.md#iphone-17-simulator-baseline) · [Shared driver](../scripts/bench-ios-scenarios/driver.m) · [Host sampler](../scripts/bench-ios-scenarios/measure.py)

### Run

Use an Apple silicon Mac, Xcode with the iOS Simulator SDK, the Blood version pinned in `workspace.blood`, and Python 3.9 or newer. Boot an iPhone simulator in portrait, unlock it and leave it idle. Pass its full UDID. The runner never selects or boots a device.

```sh
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
./Benchmarks/run-ios.sh --udid 8E613245-3A1C-4727-8A82-C4EDB2AB70BD --runs 3
```

Replace the example UDID on another Mac. The baseline used an Apple M1 Pro with 32 GiB, macOS 27.2 (26B123), Xcode 27.2 (27B52), iPhone 17 Simulator running iOS 27.2 (24B8117), and Python 3.14.7.

The wrapper builds and installs both apps once, runs three pairs per mode by default and removes both benchmark apps on exit. It prints each run and writes `summary.md` and `results.json` to `build/bench-ios-scenarios/`. Use `--out DIR` to keep separate runs. A failed run exits nonzero. Only use output from a successful invocation.

To measure just one mode, set `UDID` to the same simulator and use the underlying runner with `BK_TILED_SCROLL=0` or `1`.

```sh
BK_TILED_SCROLL=0 ./scripts/bench-ios-scenarios.sh --udid "$UDID" --runs 3 --out /tmp/bk-off
BK_TILED_SCROLL=1 ./scripts/bench-ios-scenarios.sh --udid "$UDID" --runs 3 --out /tmp/bk-on
```

### What each pair measures

The same driver runs in both arm64 Simulator apps. Blood builds a release static library. Clang builds the host and UIKit twin with ARC and `-O2`. Both apps create 10,000 plant records. UIKit uses a table view. BloodKit uses a virtual list. The controls and data are comparable, though row layouts and filtering implementations differ.

Each round launches UIKit and then BloodKit for the first four scenarios. It launches both again in the same order for rotation alone. Each app starts in a fresh process and only the first launch contributes to launch metrics. The full suite finishes all tiles-off pairs before repeating with tiles on and fresh UIKit controls. Only BloodKit uses tiles. No warm-up samples are discarded. Host load, fixed launch order and shared system caches can still affect the comparison.

1. **Launch.** Immediately before starting `xcrun simctl launch`, the host samples the simulator's backboardd counter and starts a monotonic timer. Each driver checks for a visible list on display ticks. UIKit requires visible cells. BloodKit requires a hosted list with content and a frame flag. Untiled mode checks for a drawn canvas with no outstanding draw or failed present. Tiled mode requires a visible tile with contents intersecting the viewport. After one further display tick the driver sends its PID over a FIFO. The host stops timing on receipt, samples the app and backboardd immediately, then verifies the PID against simctl. A 10-second driver deadline or 30-second host timeout fails the run. This includes command startup, process creation, dyld and FIFO overhead. It measures a first-frame proxy, without confirming physical display scanout. “Cold” means a fresh process with system caches intact.
2. **Open page.** Activate the first row through the UIKit table delegate or BloodKit accessibility action and check navigation depth.
3. **Open sheet.** Invoke New and check for a presented controller.
4. **Search.** Focus search before measuring. Insert `deliciosa - bed 11 #` one character at a time, sleeping 50 ms per character. After two display ticks and 400 ms, the host samples counters and asks the driver to verify the search. Both the driver and host require the exact query, 200 results and first title `Monstera Deliciosa - Bed 11 #11`. The raw `detail` field records all three.
5. **Rotate.** Wait for the new process to signal its first frame and settle for 800 ms. Request landscape right and verify a portrait-to-landscape change. Reset to portrait afterward and check that the window is taller than it is wide once the transition settles.

UIKit reports its table row count and the first cell's accessibility label. BloodKit exposes only nearby rows. The driver reads their accessibility titles in order, scrolling half a screen at a time and finding the previous screen's last title before counting new rows. Each title contains a unique record number. Missing overlap fails verification. The driver returns to the top, clears search and checks for portrait orientation. This walk runs after the search sample. Its app allocations and caches disappear when that process exits.

For the last four scenarios the host samples counters immediately before sending the action and upon receiving completion. Preparation and reset are outside the window. The driver polls for transitions and includes settling time of 450 ms for page and sheet, 500 ms for rotation. A transition still active after 60 polls at 25 ms intervals fails the run. The 800 ms post-launch settling delay is outside all measurements.

### Reading the numbers

The JSON records `rotation_protocol` as `fresh_process`. Each pair has distinct `launch.pid` and `rotate.pid` values for each app. The earlier [iPhone 17 baseline](RESULTS.md#iphone-17-simulator-baseline) measured rotation after search in the same process. The new protocol excludes all previous in-app interactions, so a difference between runs cannot be attributed to the search walk alone.

Run `python3 -B scripts/bench-ios-scenarios/test_measure.py` to check the host protocol without launching a simulator.

The host reads macOS `proc_pid_rusage` v6. Launch uses all app instructions since process creation. Other counts are deltas. Total is the sum of app and simulator backboardd instructions for **each run**, then summarized independently. Backboardd is shared and includes unrelated simulator activity. Physical footprint is the app's memory in MiB at the end of the window. JSON also records resident size. Both memory fields ending in `_mb` use 1,048,576 bytes per unit.

The tables show median and full min–max range across runs. JSON groups raw records by tile mode and app in pair order. Three pairs show variability but cannot establish a general speedup. Simulator instructions are host CPU work. They exclude other processes and GPU work, and say little about phone thermals, battery use or frame rate. Repeat on physical hardware before drawing device performance conclusions.
