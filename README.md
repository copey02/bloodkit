<img src="assets/logo.png" width="96" height="96" alt="">

# BloodKit

[![BloodPkg](https://bloodpkg.org/badge/copey02/bloodkit.svg)](https://bloodpkg.org/pkg/copey02/bloodkit/)

BloodKit is a UI framework for building native Mac, iPhone, and iPad apps in
[Blood](https://github.com/anomalyco/blood). You write one `draw` function to describe what is on screen and one `on`
function to handle user events. On macOS, your app gets a native sidebar, toolbar, menus, and inspector. On iOS and
iPadOS, it gets tabs, navigation stacks, search, and sheets.

The shell and controls are Apple's own AppKit and UIKit views, because people notice immediately when a custom text
field, swipe gesture, or menu feels slightly off. Everything between them — virtual lists, tables, forms, charts, and
Liquid Glass — is rendered by BloodKit in Metal so large lists and custom visuals stay fast.

The built-in views — lists, tables, forms, chat — are optional: any view can draw its own Metal canvas (`p.canvas`,
`d.canvas`, `c.canvas` or `s.canvas`) and keep native navigation, sidebars, toolbars, and sheets, and
[docs/LOW_LEVEL_API.md](docs/LOW_LEVEL_API.md) gives you the whole window when you need it.

The goal is a simple way to ship native Apple apps: one codebase for every screen size, no Xcode project to maintain,
and one CLI (`bin/bk`) to create, run, test, and build.

> BloodKit is currently at [v0.7.0](CHANGELOG.md#070---2026-12-29). Both Blood and BloodKit are early-stage and APIs
> can still change before 1.0.

## Screenshots

Two of the built-in examples in the iOS Simulator, each from one `draw` function: iPhone, iPhone Duo folded, and iPhone Duo
unfolded.

**Roast Log** ([examples/log](examples/log/))

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/roast-log-dark.png">
  <img src="docs/images/roast-log-light.png" alt="Roast Log: a list of coffee roasts on iPhone and folded iPhone Duo, and the list beside a roast's form on unfolded iPhone Duo">
</picture>

**Blood Tunes** ([examples/player](examples/player/))

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/blood-tunes-dark.png">
  <img src="docs/images/blood-tunes-light.png" alt="Blood Tunes: a song library with a player bar and tabs on iPhone, folded iPhone Duo and unfolded iPhone Duo">
</picture>

## How it works

| Layer | What it handles | Rendered by |
|---|---|---|
| **Native shell & controls** | Mac: `NSSplitViewController`, `NSToolbar`, `NSMenu`, AppKit sheets. iOS & iPadOS: `UITabBarController`, `UINavigationController`, `UISplitViewController`, `UISearchController`, swipe actions. Both: scroll views, switches, sliders, steppers, pickers, text fields (with IME), VoiceOver | Apple |
| **Content** | Virtual lists (100,000+ rows), tables, forms, grids, charts, chat, your own canvases (`p.canvas`, `s.canvas`), Liquid Glass shaders | BloodKit (Metal) |
| **Escape hatch** | `RenderContext`, custom Metal passes, audio, video, and raw events — see [docs/LOW_LEVEL_API.md](docs/LOW_LEVEL_API.md) | You |

Most apps only need the first two layers. `draw` runs when state, input, window size, or appearance changes — an app at
rest draws nothing.

## Example

This is the entire [examples/rows100k](examples/rows100k/src/app.blood) app, shared across Mac, iPhone, and iPad:

```blood
namespace rows100k

pub struct Data { pub count: u64 }
pub struct Win { pub selected: bloodkit.SelectionSet }
pub enum Msg { Pick(str) }

pub fn init_data() -> Data { Data { count: 100000u64 } }
pub fn init_win() -> Win { Win { selected: bloodkit.SelectionSet.new() } }

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("Rows")
    let clock = app.clock()
    app.page("rows", "100,000 Rows") { p =>
        p.virtual_list("rows", data.count) { r =>
            let n = r.index + 1u64
            let id = "row_${n}"
            r.id(id)
            r.title("Row ${clock.format_number(n.to_f64(), 0u32)}")
            r.selected(win.selected.contains(id))
            r.on_tap(.Pick(id))
        }
    }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Pick(id) => win.selected.set_single(id),
    }
}
```

On macOS, multiple windows (`Cmd+N`) share `Data` while each window keeps its own `Win`. On iOS and iPadOS, apps run in
a single scene. BloodKit generates the platform entry points automatically.

## Quick start

### Requirements
- An Apple Silicon Mac running macOS 15 or later
- Full Xcode with the iOS 27.1 and macOS 27 SDKs or later; Command Line Tools alone are not enough
- Blood (the version pinned in `workspace.blood`)

### Clone & install Blood

```sh
git clone https://github.com/copey02/bloodkit.git
cd bloodkit
BLOOD_VER=$(sed -n 's/.*toolchain:[[:space:]]*"\([^"]*\)".*/\1/p' workspace.blood)
(
  installer=$(mktemp) || exit 1
  trap 'rm -f "$installer"' EXIT
  curl -fsSL "https://raw.githubusercontent.com/anomalyco/blood/v${BLOOD_VER}/tools/install/install.sh" -o "$installer" &&
    sh "$installer" --version "$BLOOD_VER"
)
export PATH="$HOME/.blood/bin:$PATH"
```

**Already have a newer Blood?** Keep it. BloodKit needs the exact version pinned in `workspace.blood`, and Blood installs
each version in its own folder. To keep your newer version as the default, add `--no-default` after
`--version "$BLOOD_VER"` above. Run `./bin/bk doctor` to confirm this repository uses the pinned version.

### Create and run an app

Generated apps vendor their own copy of BloodKit and `bin/bk`, so they stand alone outside this repository:

```sh
./bin/bk doctor                                 # Check Blood, Xcode, SDKs, and simulators
./bin/bk new MyApp com.example.myapp ../my-app
cd ../my-app
./bin/bk test                                   # Type-check and run unit tests
./bin/bk dev mac                                # Rebuild and relaunch macOS app on every save
./bin/bk dev ios                                # Rebuild and relaunch on a booted iPhone simulator on every save
./bin/bk run mac                                # Build and launch a release macOS app
./bin/bk archive ios --version 1.0 --build 1 --icon AppIcon.png  # Make build/MyApp.xcarchive with your 1024x1024 icon
```

`bk.json` in the new app has its name and bundle ID, and takes its icon, accent color, frameworks and more. See
[the app's settings](docs/API.md#the-apps-settings-bkjson).

**`bk archive ios` is experimental (#7).** Making an offline `.xcarchive` with the command above works;
export and upload are experimental until end-to-end App Store Connect processing is verified. Add
`--export --team TEAM_ID` to produce `build/MyApp.ipa` or `--upload --team TEAM_ID` to upload directly. Both contact
Apple through Xcode. Only
`--allow-provisioning-updates` permits Xcode to create or update certificates and profiles.

Check the default `ITSAppUsesNonExemptEncryption=false` for your app. Pass `--uses-non-exempt-encryption`
to set it to true. Use `--privacy-manifest PrivacyInfo.xcprivacy` to combine your app's declarations
with BloodKit's required API reasons. See `./bin/bk archive --help` for signing and API key options.

#### Smaller release builds

Add `--small` to `bk build`, `bk run` or `bk archive ios` to optimize Blood code for size (`--opt z --lto full`).
Measured on Blood 0.0.25: the `rows100k` binary shrinks by about 22% on macOS and 11% on iOS devices. In a new
starter app archived with `bk archive ios`, the stripped executable shrinks by about 21%.

**Measure your app before shipping with `--small`.** `--opt z` disables loop unrolling, so hot numeric loops that index
small stack arrays, such as 4-element SIMD accumulators, can become much slower. Write those accumulators as scalar
variables instead. Native Objective-C code stays at `-O2`.

### Work on BloodKit itself

From the repository root:

```sh
./bin/bk check          # Type-check, unit tests, native hosts (all 3 SDKs), shaders, and text-wrapping parity
./bin/bk check --all    # Also run AppKit and UIKit integration tests
./bin/bk run mac        # Build and launch examples/rows100k on macOS
./bin/bk run ios        # Build and launch examples/rows100k on the iOS Simulator
```

Run `./bin/bk --help` for the full command list (`build`, `archive`, `dev`, `run`, `test`, `check`, `doctor`, `shaders`, `version`).
Only run one build at a time per workspace.

## Footprint & benchmarks

Release `arm64` builds of `examples/rows100k` (including BloodKit and its precompiled Metal shaders) are around
**2.1 MB** on macOS and **2.8 MB** on iOS.

See [Benchmarks/](Benchmarks/README.md) and [Benchmarks/RESULTS.md](Benchmarks/RESULTS.md) for reproducible UIKit vs.
BloodKit scroll benchmarks and macOS input/render/present measurements.

## Status & limits

- **Automated checks:** `./bin/bk check` runs the Blood framework and example test suites, compiles the native host with
  `-Wall -Wextra -Werror` (zero warnings) for macOS, iOS Simulator, and iOS device, and verifies the Metal shaders.
  In this repository, it also runs the text-wrapping parity test (#30).
  `./bin/bk check --all` adds live AppKit and UIKit suites covering text input, focus, sheets, undo, scrolling, memory,
  storage, media, downloads, and VoiceOver.
- **Target platforms:** arm64 builds targeting macOS 15+ and iOS 17.4+. Intel Macs are not supported.
- **Test coverage:** Automated suites run on macOS and simulators. BloodKit is tested primarily on macOS and iOS simulators,
  including iPhone Duo and iPad, with early verification of an app build on a real iPhone Duo. It has not had broad testing
  on physical iPhones and iPads yet: real-device feel (120 Hz touch scrolling, haptics, hardware keyboard, memory pressure)
  and older OS versions still need hands-on testing.

## Repository layout

| Path | Description |
|---|---|
| `bloodkit/` | Framework Blood sources, AppKit & UIKit hosts, and Metal shaders |
| `examples/rows100k/` | Minimal 100,000-row virtual list example |
| `examples/log/` | Roast Log — keyed storage, safe autosave, retry, and undo |
| `examples/player/` | Blood Tunes — declarative media commands, local `AudioPlayer` playback, player bar scrubbing, and Now Playing |
| `examples/plants/` | Houseplants — sortable table, inspector with a chart, and swipe actions |
| `examples/records/` | Records — artwork grid, album pages and the player bar |
| [`Benchmarks/`](Benchmarks/README.md) | Reproducible macOS and iOS Simulator benchmarks and recorded results |
| `bin/bk` & `scripts/` | CLI, build/dev scripts, and native test harnesses |

## Documentation

- [AGENTS.md](AGENTS.md) — setup, CLI workflow, and Blood/BloodKit rules (also symlinked as `CLAUDE.md`)
- [docs/API.md](docs/API.md) — full declarative API reference
- [docs/LOW_LEVEL_API.md](docs/LOW_LEVEL_API.md) — `RenderContext`, custom Metal passes, and raw events
- [docs/TESTING.md](docs/TESTING.md) — repository AppKit and UIKit test harnesses
- [skills/bloodkit/SKILL.md](skills/bloodkit/SKILL.md) — compact coding-agent skill
- [skills/bloodkit-design/SKILL.md](skills/bloodkit-design/SKILL.md) — coding-agent skill for designing screens, with an iPhone Duo guide
- [CHANGELOG.md](CHANGELOG.md) — version history and upgrade notes
- [CONTRIBUTING.md](CONTRIBUTING.md) — local checks and pull request guidelines
- [SECURITY.md](SECURITY.md) — how to report a vulnerability privately

## License

[MIT](LICENSE). Parts of the Liquid Glass shaders are derived from ZeroKit (also MIT); see
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
