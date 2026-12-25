# Development

Requires macOS 14+ and Xcode 16+ (Swift 6). Packaging also needs Python 3.10+
for the installer layout. There are no third-party Swift package dependencies.

If `swift build` picks the Command Line Tools instead of Xcode and fails on
SwiftUI or Swift Testing, point it at Xcode:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

## Build, run, test

```bash
swift build
swift test
SHIPWATCH_CLIENT_ID=Iv23li... SHIPWATCH_APP_SLUG=shipwatch swift run Shipwatch
```

Without the variables, sign in with the GitHub CLI fallback or set the app in
Settings > Account. Launch at login only works from a packaged `.app`.

`swift test` runs both Swift Testing targets: `ShipwatchCoreTests` (GitHub API,
CI status, repo list, device flow, workspace scan, clone fast-forward and line
counts) and
`ShipwatchUpdateTests` (feed, signature, download, install and rollback, all
against temporary directories and fake command runners). The clone tests create
temporary git repositories with your global git config ignored, and are
skipped when git isn't installed. Use `swift test --filter <SuiteName>` for one
suite.

`swift run Shipwatch` is a development build, so the self-updater stays off and
Settings > General shows "Development build". In-app updates only work from a
packaged `Shipwatch.app` with a release version, see [Updates](updates.md). It
uses your real preferences, so with clone sync on it updates your real clones.

## Screenshots

```bash
swift run ShipwatchSnapshots            # writes docs/screenshots/*.png
swift run ShipwatchSnapshots /tmp/shots # or anywhere else
```

The renderer uses mocked repos (octocat, acme-org), an offline transport and a
git stub, so it never touches the network, your Keychain or your clones.
Windows are drawn offscreen and the app is never activated, so native controls
(switches, checkboxes, default buttons) render in their inactive tint.

## Resource budget

Shipwatch lives in the menu bar all day, so it has to stay cheap. CI fails when
it does not:

```bash
swift run ShipwatchSnapshots --benchmark
swift run ShipwatchSnapshots --benchmark /tmp/samples  # also keeps call stacks of phases over their CPU budget
```

This drives the real `StatusItemController` and `SettingsWindowController` with
the same mocked data as the screenshots, so for about two minutes a second
sailboat sits in your menu bar and the popover and Settings open and close on
their own. It prints a table and exits with 1 when a phase is over budget, or 2
when it could not run.

| Phase | Budget |
| --- | --- |
| Nothing on screen (before, between and after opening) | 1.5% of one core |
| Popover or Settings open with a workflow running | 6% of one core |
| SwiftUI hosting views still alive after their popover or window closed | 0 |
| Memory growth over 15 open and close rounds, after 5 warm-up rounds | 50 MB |
| Peak memory footprint | 150 MB |

CPU is the median of three 3 s windows. The budgets are in `ResourceBudget` in
`Sources/ShipwatchSnapshots/Benchmark.swift`. They are several times what a Mac
and the CI runner measure, so a busy runner does not fail the run: both measure
about 0.1% hidden, 1% with the popover open and 65 to 90 MB.
Raise one only with a reason in the pull request. Memory growth is a loose
backstop, because framework caches drift by about 1 MB a round in some runs;
the count of views kept alive is the exact leak check.

When CI fails on a CPU budget, download the `benchmark-samples` artifact: it
holds a `sample` call-stack file per failing phase. A hidden phase over budget
usually means a SwiftUI animation or `TimelineView` that outlives its window. An
open phase over budget usually means something that ticks is invalidating the
layout of the whole window, see [architecture](architecture.md#menu-bar).

## Package

```bash
bash scripts/package-macos.sh                     # per-arch builds joined with lipo
bash scripts/package-macos.sh --universal-build   # one swiftbuild pass, as in CI
bash scripts/check-macos-package.sh               # verifies dist/Shipwatch.dmg
```

| Variable | Effect |
| --- | --- |
| `SHIPWATCH_VERSION` | `dev` (default) or `v1.2.3`, sets the bundle version |
| `SHIPWATCH_CLIENT_ID` | GitHub App Client ID baked into `Info.plist` |
| `SHIPWATCH_APP_SLUG` | GitHub App slug baked into `Info.plist` |
| `SHIPWATCH_PYTHON` | Python 3.10+ used for dmgbuild (default `python3`) |
| `SHIPWATCH_UPDATE_SIGNING_KEY` | Release signing key; only set by the [release workflow](releases.md) |

The output is `dist/Shipwatch.dmg` (+ `.sha256`): a universal, ad-hoc signed
app with the update helper in `Contents/Helpers`. It is not notarized;
`Install.txt` in the DMG explains how to open it. With a signing key and a
release version the script also writes `Shipwatch.dmg.sig`; it refuses to sign a
`dev` build. Local builds normally have no key, see
[Try a release locally](releases.md#try-a-release-locally).

The installer window is laid out by [dmgbuild](https://github.com/dmgbuild/dmgbuild)
from `scripts/dmg-layout.py`. On first use the scripts install the hash-locked
version from `packaging/macos/requirements-dmg.txt` into a private venv under
`.build/`, never into your Python. The check script mounts the DMG read-only and
reads its `.DS_Store` to verify the layout, so Finder is never opened.

`ShipwatchSnapshots` also renders the app icon (`--iconset`) from the same
sailboat path as the menu bar icon, and the installer background
(`--dmg-background`). `docs/logo.png` in the README is that iconset's
`icon_256x256.png`; copy it again if the icon changes.

## Update tooling

- `ShipwatchUpdate`: feed, download, signature and install logic shared by the
  app and the helper.
- `ShipwatchUpdateHelper`: bundled helper that swaps the app after Shipwatch
  quits, waits for the new version to start, and rolls back if it does not.
- `ShipwatchReleaseTool`: `keygen`, `sign` and `verify` for update signatures;
  not shipped in the app. See [Releases](releases.md#update-signing-key).

Never run the helper against a real install while developing. Its behavior is
covered by `ShipwatchUpdateTests` with temporary app bundles.

## CI

- `.github/workflows/ci.yml` runs on pushes to `main` and pull requests: build,
  test, package, verify the DMG, and upload it as the `Shipwatch-macOS` artifact.
  Changes that touch only Markdown trigger none of these workflows.
- `.github/workflows/codeql.yml` scans the Swift code and the workflows on
  pushes and pull requests to `main`, and weekly.
- `.github/workflows/release.yml` publishes a release on every push to `main`,
  see [Releases](releases.md).
- Dependabot updates the pinned GitHub Actions and the locked dmgbuild weekly.

Actions are pinned to full commit SHAs with the version in a comment. Keep that
format when adding or updating one.
