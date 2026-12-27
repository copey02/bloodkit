# Album grid

Compare the shipped photo cache with a control that can retain a whole library. Both builds use the same declarative grid, local PNGs, watch and decode paths, Metal renderer and measurement probes. Every build runs in its own temporary workspace. No SDK files in the source checkout change.

## Reproduce

Use an Apple silicon Mac with an unlocked desktop, Xcode with Mac Catalyst support, the Blood version pinned in `workspace.blood`, and Python 3.9 or later. Allow background windows to draw, keep the display configuration fixed and avoid interacting with the benchmark windows.

```sh
./Benchmarks/run-albums.sh --out /tmp/bk-albums
python3 -B Benchmarks/albums/report.py /tmp/bk-albums
python3 -B Benchmarks/albums/test_report.py
```

The output directory must be new. Omit `--out` for a timestamped directory under `build/`. Use `--host mac` or `--host catalyst` to select one host. The default runs three pairs per host and side length, 24 processes total. Use `--runs 1` for a short check. Catalyst exercises the UIKit host on the Mac.

Keep the per-trial logs and `run.json` together. The manifest records the source revision when available, uncommitted state, toolchain, probe hashes and trial order. Replaying the directory validates the logs and regenerates `steps.csv` and `summary.md`. The standalone CSV reader expects the published design with both hosts and three pairs per size.

## Workload

- Each fresh process starts at cover 0 in a library of 320. Deterministic square PNGs have a unique fill and stripe. The 128 px set fits in 26.67 MiB including mipmaps. The 256 px set needs 106.67 MiB. Only 192 of those covers fit in 64 MiB.
- Both builds allow 320 entries. The `stock` build budgets 64 MiB per window. The `retain` control raises this to 128 MiB in the temporary SDK. The runner alternates which build goes first by size and pair, and reverses the size order between pairs. File system caches are shared.
- After each complete submission the driver waits 30 ms, posts a wake and the app scrolls without animation to the first unseen cover. After reaching all 320 covers, it revisits resident cover 240, then returns to 0. Cover 0 must load twice for 256 px stock and once in all other trials.
- For a complete submission the target must intersect the clipped viewport by at least one pixel along each axis. Every grid lookup in that frame, including overscan, must resolve. The driver checks request IDs, dimensions, per-cover texture IDs, actual Metal bindings, the cache and texture pool counts and byte totals and the absence of pending requests. Missing artwork, reordered textures, timeouts and partial trials fail the run.
- The reporter checks pair coverage, viewport stability, forward progress, visit counts, completed and canceled requests, the first cover's load count, evictions, resident pixels and mip-chain sizes. A step marked `late` includes callbacks for canceled requests seen through its submission, including any arriving in the preceding gap. The process exits at its last complete submission.

## Metrics and limits

Times run from posting the wake through CPU submission of the first matching frame. Some host paths also wait for scheduling. The marks exclude the 30 ms gap and do not establish GPU completion, physical presentation, scrolling fps or user input latency. The initial load is timed from the first grid draw and is excluded from forward percentiles. The table pools later forward steps per treatment, takes the median and nearest-rank p95, and reports separate medians for warm and return visits. Reloaded counts are distinct observed successful decodes on return, including overscan.

The log keeps the base pixel count for comparison with the published reference, which used 256 entries and 16 million base pixels. Pool MiB sums four bytes per texel over every mip level, excluding allocation padding, staging, deferred releases and unrelated memory. It describes the final forward step. Visible covers and requested covers can differ, especially when the UIKit host preloads an extra row and later cancels it.

The second table groups forward steps by their ending cache size and by whether any eviction occurred in the step. Hit time is the total time in successful `ui_load_photo_info` calls divided by hit count. Reply time is total time inside `ui_picture_loaded` divided by accepted replies. This includes eviction work and instrumentation. These are weighted means, including initial load, with a dash for empty groups. Clock reads, path lengths, cache order, prefetch, other work on the Mac and the use of simple generated PNGs all affect the result. At 256 px the control changes residency as well as the need to decode on return. The experiment cannot isolate the cost of a single eviction or predict remote artwork performance.
