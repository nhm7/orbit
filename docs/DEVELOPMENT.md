# Development, Testing & Release Guide

## Prerequisites

- **macOS 26+ (Tahoe)** on **Apple Silicon (`arm64`)** with Xcode Command Line Tools (`xcode-select --install`) for building and running the app.
- **Linux or macOS** with Python 3 and Ruby for running static/manifest validations (`swift test` runs whenever Swift 6.2+ is installed; GitHub Actions executes `swift test` on `macos-26`).
- **Git with SHA-256 object format support** (`nhm7/orbit` uses SHA-256 object format, so CI workflows use direct `git fetch` checkout instead of `actions/checkout`).

## Running Local Tests

Run the unified verification script:

```bash
./Scripts/test_local.sh
```

What it checks:
1. Shell script syntax (`bash -n Scripts/*.sh`)
2. `Resources/Info.plist` schema and macOS 26 / `arm64` / `:tahoe` consistency across `Package.swift` and `Casks/orbit.rb`
3. Asset Catalog `Contents.json` validity and all referenced icon files
4. Homebrew Cask syntax (`ruby -c Casks/orbit.rb`)
5. GitHub Actions workflow YAML syntax
6. Swift static hygiene (ordered `{}`, `()`, `[]` lexer, `#if`/`#endif`, pure-Foundation `OrbitCore` and `OrbitCoreTests` import guards, conflict markers, including `Package.swift`)
7. `swift test` (`OrbitCoreTests`) whenever the Swift toolchain is installed, followed by `swift build` on macOS (`SKIP_SWIFT_TEST=1` skips both `swift test` and `swift build`; `SKIP_SWIFT_BUILD=1` skips `swift build` only)

To run Swift unit tests directly on macOS or Linux (with Swift installed):

```bash
swift test
```

## Building the macOS App

```bash
./Scripts/build_app.sh
```

Outputs:
- `dist/Orbit.app` (verified with `plutil -lint`, `lipo -archs` confirming `arm64`, and `codesign --verify --deep --strict`)
- `dist/Orbit-<version>-arm64-macos.zip` (+ `.sha256`, verified with `unzip -tq` and `shasum -a 256 -c`)
- `dist/Orbit-<version>-arm64.dmg` (+ `.sha256`, verified with `hdiutil verify` and `shasum -a 256 -c`)

Override version metadata with `VERSION` and `BUILD_NUMBER` (1–3 dot-separated numeric segments) env vars (validated before updating `dist/Orbit.app/Contents/Info.plist`), and sign with a Developer ID certificate instead of ad-hoc signing via `CODESIGN_IDENTITY`:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/build_app.sh
```

CI builds are ad-hoc signed (not notarized); on first launch from a direct download, macOS Gatekeeper may ask you to allow Orbit in **System Settings → Privacy & Security**, and upgrading ad-hoc builds may re-prompt for Keychain access.

## CI/CD Pipelines

- **`.github/workflows/ci.yml`** (`CI & Release`) runs under a shared concurrency group (`orbit-<ref>`). Outdated pull request runs are cancelled automatically (`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`), while `main` release runs run to completion (non-code pushes to `Casks/orbit.rb`, `README.md`, `docs/**`, `LICENSE`, and `.github/CODEOWNERS` are ignored via `paths-ignore`; docs/LICENSE/CODEOWNERS-only pull requests also skip via `paths-ignore`, so avoid making them required checks on docs-only PRs):
  1. `validate` (`ubuntu-latest`, `contents: read`): runs `./Scripts/test_local.sh`, and on `main` pushes computes `0.1.<run_number>` against `git ls-remote --tags --refs origin 'refs/tags/v*.*.*'` (skipping auto-release if an equal or higher `vX.Y.Z` tag already exists) and generates the `YYYYMMDD.HHMMSS` UTC build number
  2. `macos` (`macos-26`, `contents: read`, needs `validate`, pull requests or skipped-release `main` pushes only): runs `swift test` and `swift build -c release --arch arm64`
  3. `release` (`macos-26`, `contents: write`, releasing `main` pushes only, needs `validate`): runs `swift test`, packages `Orbit.app`, `.zip`, and `.dmg`, verifies `.zip.sha256`, and publishes the GitHub Release via SHA-pinned `softprops/action-gh-release` (`fail_on_unmatched_files: true`) on a single `macos-26` runner
  4. `update-cask` (`ubuntu-latest`, `contents: write`, needs `validate` and `release`): updates `version` / `sha256` in `Casks/orbit.rb` (`[skip ci]`) via a depth-1 fetch/version-check/push retry loop so transient cask-push retries never re-run macOS builds
- **`.github/workflows/release.yml`** (`Manual Release`) is a `workflow_dispatch` override using concurrency group `orbit-${{ github.ref }}` so non-`main` dispatches never displace `main` runs while `main` dispatches serialize with automatic releases (avoid pushing to `main` while a manual release is queued):
  1. `validate` (`ubuntu-latest`, `contents: read`): verifies `refs/heads/main`, validates strict `X.Y.Z` semver newer than remote tags via `git ls-remote --tags --refs`, and runs `./Scripts/test_local.sh` (with `SKIP_SWIFT_TEST=1`)
  2. `release` (`macos-26`, `contents: write`, needs `validate`): runs `swift test`, packages `Orbit.app`, `.zip`, and `.dmg` with a `YYYYMMDD.HHMMSS` UTC build number, and publishes the GitHub Release
  3. `update-cask` (`ubuntu-latest`, `contents: write`, needs `release`): updates `Casks/orbit.rb` (`[skip ci]`) idempotently with retries (safe to re-run alone if it fails after publishing the release)

## Manual Release Override

Trigger **Manual Release** from `main` via GitHub Actions → `workflow_dispatch` with a custom stable version string (e.g. `1.0.0`). Automatic pushes to `main` skip publishing `0.1.<run_number>` once an equal or higher semver tag exists, so use **Manual Release** or update the base version in `ci.yml` for subsequent releases.
