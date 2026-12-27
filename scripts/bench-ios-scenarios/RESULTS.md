# iPhone Simulator Non-Scroll Scenarios: BloodKit vs UIKit

> Historical measurements. The old launch probe could report a timeout as a frame and sampled counters late. See the [current protocol](../../Benchmarks/README.md) and [replacement baseline](../../Benchmarks/RESULTS.md) before comparing results.

Measured on `main` (`9c1fa0c`, `BKTiledScroll = true`, release build) against a 1-to-1 native UIKit counterpart (`-O2`, same 10,000 items, inset-grouped list with SF Symbol icon + subtitle + chevron, `UISearchController` with `NSLiteralSearch`, pushed detail form with `UISwitch`/`UISlider`/paragraph/button, modal sheet with `UITextField`/`UISwitch`/`UIStepper`/`UISlider`).

- **Hardware / Simulator:** iPhone 17 Simulator (3x, iOS 27.2), `proc_pid_rusage` v6 (`ri_instructions` for app + simulator `com.apple.backboardd`, `ri_phys_footprint` for memory)
- **Protocol:** Alternating runs (`BK, UIKit, UIKit, BK, BK, UIKit, UIKit, BK`), **median of 4**, zero-polling Unix FIFO handshake (`scripts/bench-ios-scenarios/driver.m` linked identically into both apps)
- **Current runner with four pairs:** `./scripts/bench-ios-scenarios.sh --udid "$UDID" --runs 4`

---

## Baseline Results (`main` at `9c1fa0c`, Median of 4)

| Scenario | BloodKit Total (App + bb) | UIKit Total (App + bb) | Total Ratio | App Ratio | BK Mem (MB) | UIKit Mem (MB) | Mem Ratio |
|---|---:|---:|---:|---:|---:|---:|---:|
| Cold launch to first frame | 28,097.2M (27,476.8 + 603.7) | 8,020.6M (7,542.8 + 474.4) | **3.50x** (>1.3x) | 3.64x | 24.2 | 22.7 | 1.07x |
| Open page from row | 2,128.5M (1,218.3 + 911.7) | 1,084.5M (553.2 + 531.3) | **1.96x** (>1.3x) | 2.20x | 26.0 | 25.0 | 1.04x |
| Open sheet | 1,741.5M (797.2 + 946.4) | 1,081.5M (577.3 + 504.0) | **1.61x** (>1.3x) | 1.38x | 26.9 | 26.1 | 1.03x |
| Type 20 letters in search (10k rows) | 2,152.0M (754.1 + 1,404.2) | 2,711.2M (2,183.5 + 529.2) | **0.79x** | 0.35x | 32.1 | 31.4 | 1.02x |
| Rotate (portrait → landscape) | 880.4M (377.9 + 501.2) | 653.3M (412.2 + 242.1) | **1.35x** (>1.3x) | 0.92x | 32.5 | 30.9 | 1.05x |

**Memory:** BloodKit's physical footprint is within **2%–7% of UIKit** across every single scenario (`+0.7` to `+1.6 MB`).

---

## Proven Causes for Every Scenario >1.3x (and Elevated `backboardd`)

### 1. Cold launch to first frame (`3.50x`, `+20,077M`) — Eagerly linking `SafariServices` & `PhotosUI`
An instruction checkpoint at `__attribute__((constructor(101)))` proved **`24,398M` of BloodKit's `27,521M` launch instructions execute inside `dyld` before `main()` even runs** (post-constructor BloodKit launch is `3,123M` — **17% faster than UIKit's `3,745M`**, with `init_data()` for 10,000 items costing only `97M`).

Linking the exact same UIKit app against 4 vs 8 vs 19 frameworks proved the cause:
- UIKit (4 frameworks): `3,739M` pre-`main` → `7,483M` first frame (`22.5 MB`)
- UIKit + BloodKit's 8 core frameworks (`UIKit`, `Foundation`, `Metal`, `QuartzCore`, `CoreText`, `CoreGraphics`, `ImageIO`, `IOSurface`): `3,742M` pre-`main` → `7,499M` first frame (`22.5 MB`)
- UIKit + all 19 frameworks from `scripts/build-ios.sh`: **`24,381M` pre-`main` (+20,640M)** → **`28,268M` first frame (`23.9 MB`, +1.4 MB)**

Isolating each of the 11 optional frameworks individually (`-Wl,-needed_framework`):
- **`SafariServices`:** **`+20,517M`** (`24,274M` vs `3,757M` base)
- **`PhotosUI`:** **`+20,315M`** (`24,072M` vs `3,757M` base)
- `MediaPlayer`: `+376M` (`4,134M`)
- The other 8 (`UniformTypeIdentifiers`, `Security`, `UserNotifications`, `LocalAuthentication`, `AVFoundation`, `AVFAudio`, `CoreVideo`, `CoreMedia`): `~0M` each

**Actionable fix:** `dlopen` `SafariServices` (`SFSafariViewController`) and `PhotosUI` (`PHPickerViewController`) lazily on first use in `bloodkit_uikit.m` and remove them from the unconditional link flags in `scripts/build-ios.sh`. Expected cold launch: **`~7.4B` (~0.92x UIKit)** and **`~22.8 MB` (~1.00x UIKit)**.

---

### 2. Open page (`1.96x`), Open sheet (`1.61x`), Rotate (`1.35x`), and Search `backboardd` (`2.65x`) — Two `CADisplayLink` spin loops + Sheet blur
Instrumented tick/present counts on `main` (`9c1fa0c`):
- **`open_page`:** `58` ticks, `86` full-screen `CAMetalLayer` frames presented
- **`open_sheet`:** `60` ticks, `120` full-screen `CAMetalLayer` frames presented (both main canvas behind sheet and sheet canvas every tick), **`60` full-screen 6-mip Metal compute blur passes** (`ctx_add_liquid_glass` in `ios_sheet_header` at `bloodkit/src/ios.blood:4150`)
- **`search_20`:** `93` ticks, `93` full-screen `CAMetalLayer` frames presented for 20 keystrokes (`backboardd` `1,404M` vs UIKit `529M`)
- **`rotate`:** `33` ticks, `33` full-screen `CAMetalLayer` frames presented for 1 rotation (`backboardd` `501M` vs UIKit `242M`, even though BloodKit's app is already faster than UIKit at `0.92x`)

**Two exact lines in `bloodkit/ios/bloodkit_uikit.m` drive this:**
1. **`bloodkit_uikit.m:7458` (`if (idle >= 0.75)`):** Keeps the 120 Hz `CADisplayLink` unpaused for `0.75 s` after every wake even when `wantsFrame == NO` (the iOS counterpart of Mac `#101`).
2. **`bloodkit_uikit.m:9120` (`if (nav && nav.transitionCoordinator != nil) return YES;` inside `hasActiveHostedScrollMotion`):** Keeps `CADisplayLink` spinning throughout the entire ~0.35 s `UINavigationController` push and `UISheetPresentationController` present transitions, re-presenting both static `CAMetalLayer`s on every vsync while CoreAnimation slides them.

**Counterfactual verification** (disabling only those two lines in a temporary test copy; no framework changes committed in this PR):

| Scenario | `main` (`9c1fa0c`) | Without `0.75s` + `transitionCoordinator` spin | UIKit baseline | Ratio after |
|---|---:|---:|---:|---:|
| Open page (1st push) | 2,128.5M (1,218 + 912) | 1,673.7M (1,075 + 598) | 1,084.5M (553 + 531) | 1.54x |
| Open page (2nd push, warm) | — | 1,031.6M (366 + 666) | — | 0.95x |
| Open sheet (1st open) | 1,741.5M (797 + 946) | **937.3M (604 + 334)** | 1,081.5M (577 + 504) | **0.87x** |
| Open sheet (2nd open, warm) | — | **466.0M (131 + 335)** | — | — |
| Search 20 letters (10k rows) | 2,152.0M (754 + 1,404) | **1,086.1M (585 + 502)** | 2,711.2M (2,184 + 529) | **0.40x** |
| Rotate (portrait → landscape) | 880.4M (378 + 501) | **724.5M (443 + 281)** | 653.3M (412 + 242) | **1.11x** |

**Remaining `+522M` app cost on the 1st `open_page` (`1,075M` vs UIKit `553M`; 2nd push is only `366M`):**
`sample` + step tracing during `OPEN_PAGE` showed two ~`440M` `SwiftUICore` `ViewGraph` / `SDFLayer.updateSDFEffects` (`DesignLibrary`) spikes outside `bk_ios_app_tick` — first right after `pushViewController:` (`+405M`), and a second time right after tick #2 (`+447M`). On tick #1, `ui_render_ios` instantiates the pushed page's `UISwitch`/`UISlider` before `pushViewController:` attaches the view controller and resolves safe-area insets; `viewDidLayoutSubviews` then wakes tick #2, re-laying out those newly attached iOS 27 Liquid Glass controls a second time. (Replacing `ctx_add_liquid_glass` in `ios_sheet_header` will also eliminate the remaining per-sheet offscreen blur pass.)
