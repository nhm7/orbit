# Development, Testing & Release Guide

## Prerequisites

- **macOS 26+ (Tahoe)** on **Apple Silicon (`arm64`)** with Xcode Command Line Tools (`xcode-select --install`) for building and running the app.
- **Linux or macOS** with Python 3 and Ruby for running static/manifest validations and Swift unit tests.

## Running Local Tests

Run the unified verification script:

```bash
./Scripts/test_local.sh
```

What it checks:
1. Shell script syntax (`bash -n Scripts/*.sh`)
2. `Resources/Info.plist` schema and required keys
3. Asset Catalog `Contents.json` validity and all referenced icon files
4. Homebrew Cask syntax (`ruby -c Casks/orbit.rb`)
5. GitHub Actions workflow YAML syntax
6. Swift static hygiene (delimiter balance)
7. `swift test` (`OrbitCoreTests`) whenever the Swift toolchain is installed

To run Swift unit tests directly on macOS or Linux (with Swift installed):

```bash
swift test
```

## Building the macOS App

```bash
./Scripts/build_app.sh
```

Outputs:
- `dist/Orbit.app`
- `dist/Orbit-<version>-arm64-macos.zip` (+ `.sha256`)
- `dist/Orbit-<version>-arm64.dmg` (+ `.sha256`)

To sign with a Developer ID certificate instead of ad-hoc signing:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/build_app.sh
```

CI builds are ad-hoc signed (not notarized); on first launch from a direct download, macOS Gatekeeper may ask you to allow Orbit in **System Settings → Privacy & Security**.

## CI/CD Pipelines

- **`.github/workflows/ci.yml`** (`CI & Release`) runs sequentially under a shared concurrency group (`orbit-<ref>`). Outdated pull request runs are cancelled automatically (`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`), while `main` release runs run to completion:
  1. `validate` (`ubuntu-latest`): runs `./Scripts/test_local.sh`
  2. `macos` (`macos-26`, needs `validate`): runs `swift test`, builds `arm64`, and on `main` pushes packages `Orbit.app` + `.dmg`, publishes the GitHub Release via `softprops/action-gh-release@v2`, and updates `Casks/orbit.rb` (`[skip ci]`)
- **`.github/workflows/release.yml`** (`Manual Release`) is a `workflow_dispatch` override that validates the semver version input, runs `swift test`, and shares the `orbit-refs/heads/main` concurrency group so it never collides with automatic releases.

## Manual Release Override

Trigger **Manual Release** via GitHub Actions → `workflow_dispatch` with a custom version string (e.g. `1.0.0`). Note that subsequent automatic pushes to `main` currently compute `0.1.<run_number>`, so bump `ci.yml` if you move permanently past `0.1.x`.
