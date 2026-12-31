# Development, Testing & Release Guide

## Prerequisites

- **macOS 14+ (Sonoma or newer)** with Xcode Command Line Tools (`xcode-select --install`) for building and running the app.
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
6. Swift static hygiene (delimiter balance & forbidden legacy identifiers)
7. `swift test` (`OrbitCoreTests`) whenever the Swift toolchain is installed

To run Swift unit tests directly on macOS or Linux (with Swift installed):

```bash
swift test
```

## Building the macOS App

Standard local build:

```bash
./Scripts/build_app.sh
```

Universal build (`arm64` + `x86_64`):

```bash
UNIVERSAL=true VERSION=0.1.0 ./Scripts/build_app.sh
```

Outputs:
- `dist/Orbit.app`
- `dist/Orbit-<version>-macos.zip`
- `dist/Orbit-<version>-macos.zip.sha256`

To sign with a Developer ID certificate instead of ad-hoc signing:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/build_app.sh
```

## CI/CD Pipelines

- **`.github/workflows/ci.yml`** runs on every push and pull request to `main`:
  - `validate` job (`ubuntu-latest`): executes `./Scripts/test_local.sh`
  - `build-and-test-macos` job (`macos-15`): executes `swift test` and `swift build -c release`
- **`.github/workflows/release.yml`** runs on `v*` tags (or manual `workflow_dispatch`):
  - Builds a universal `Orbit.app` zip & SHA256
  - Creates a GitHub Release with generated release notes
  - Updates `Casks/orbit.rb` with the new version and SHA256

## Cutting a Release

```bash
git tag v0.1.0
git push origin v0.1.0
```
