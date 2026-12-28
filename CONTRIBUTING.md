# Contributing to BloodKit

Bug reports, fixes, and documentation improvements are welcome. For a new feature or an API change, open an issue first
so we can agree on the approach before you write the code.

## Set up

Follow the [Quick start](README.md#quick-start) to install the pinned Blood version, then run `./bin/bk doctor`.
[AGENTS.md](AGENTS.md) covers the CLI and the Blood and BloodKit rules, and [docs/TESTING.md](docs/TESTING.md) lists the
focused test scripts.

## Check your change

Run this from the repository root before you open a pull request:

```sh
./bin/bk check
```

It type-checks the code, runs the unit tests, compiles the native hosts for all three SDKs with warnings as errors, and
verifies the shader files. It opens no windows. If you changed AppKit or UIKit behavior, also run `./bin/bk check --all`.

Then make sure a newly generated app still works:

```sh
APP_DIR="$(mktemp -d)/starter"
./bin/bk new Starter com.example.starter "$APP_DIR"
(cd "$APP_DIR" && ./bin/bk check)
```

Run only one build at a time in each workspace.

## Commits and pull requests

- Keep each pull request to one change, on a branch from the latest `main`.
- Write short, imperative commit subjects, and explain why in the body when it isn't obvious.
- Add a test for a bug fix, and check that it fails without the fix.
- Update the docs when behavior changes, and add a line under `[Unreleased]` in [CHANGELOG.md](CHANGELOG.md) if people
  who use BloodKit will notice.
- Leave out build output, unrelated formatting, and generated files. `git status` should be clean after the checks.
- Say in the description what you tested and on which platforms. Add screenshots for visual changes.

## Shader binaries (`.metallib`)

**Don't submit rebuilt `.metallib` files unless you meant to change
[`liquid_glass.metal`](bloodkit/shaders/liquid_glass.metal).** Different Xcode versions produce different bytes from the
same source, so a rebuild without a source change only adds noise. If you ran `./bin/bk shaders` by accident, restore the
three `.metallib` files and [`compiled.sha256`](bloodkit/shaders/compiled.sha256) before you commit. The command stops by
itself if your Metal compiler isn't the one in [`metal-version.txt`](bloodkit/shaders/metal-version.txt).

If you did change the shader source, run `./bin/bk shaders`, commit the source, the three `.metallib` files, and
`compiled.sha256` together, and mention your Xcode version in the pull request. Maintainers verify shader binaries and
rebuild them on the reference toolchain before merging.

## Security

Don't report vulnerabilities in a public issue. See [SECURITY.md](SECURITY.md).

By contributing, you agree that your work is released under the [MIT license](LICENSE).
