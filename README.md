<p align="center">
  <img src="docs/assets/orbit-banner.png" alt="Orbit Banner" width="100%" />
</p>

<h1 align="center">
  <img src="docs/assets/orbit-icon.png" alt="Orbit Icon" width="44" align="absmiddle" />&nbsp; Orbit
</h1>

<p align="center">
  Minimal, native macOS utilities engineered for low CPU, memory, and energy consumption.
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B%20(Tahoe)-0f172a?style=flat-square" />
  <img alt="Apple Silicon" src="https://img.shields.io/badge/arch-arm64-64748b?style=flat-square" />
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-3b82f6?style=flat-square" />
  <img alt="Zero Dependencies" src="https://img.shields.io/badge/dependencies-0-10b981?style=flat-square" />
</p>

---

Orbit brings together four Mac utilities in one window. The menu bar provides quick access to the tools you choose. Orbit must be running for scheduled work and temporary Keep Awake settings to work.

## What Orbit can do

| Tool | Description | Default Placement |
| :--- | :--- | :---: |
| **Cloud Sync** | Syncs **directly via the Google Drive API v3** (OAuth 2.0 + PKCE in macOS Keychain — no Google Drive Desktop app required) with a local iCloud Drive folder using `FSEvents` and Google's lightweight Changes API. | Menu Bar + Window |
| **Keep Awake** | Stops your Mac or screen from sleeping while Orbit is running (`Mac Only`, `Mac & Screen`, `Custom`, optional timer), plus optional 24×7 plugged-in system power settings. | Menu Bar + Window |
| **Upgrades** | Checks only installed tools (Homebrew, Claude Code CLI, global npm, `uv`) plus macOS updates, waiting before installing new releases to skip early buggy versions. | Window only (pinnable) |
| **Cleaner** | Frees space from old, unused temporary caches (only shows tools found on this Mac). Moves files to Trash by default and skips running apps. | Window only (pinnable) |

### Simple by Design
- **One clean page per tool** — everyday options are front and center, and rare tweaks sit quietly in a collapsed **More options** row.
- **Customizable Orbit Menu Bar** — pin only the tools you want quick access to; hiding a tool keeps it working.
- **Only shows installed tools** — never clutters Upgrades or Cleaner with tools you don't use.

## Installation

### Homebrew (Recommended)

```bash
brew tap nhm7/orbit https://github.com/nhm7/orbit
brew install --cask nhm7/orbit/orbit
```

Upgrade later with:

```bash
brew update && brew upgrade --cask nhm7/orbit/orbit
```

> Always include `nhm7/orbit/orbit` — running `brew install --cask orbit` without the tap prefix may install an unrelated app from `homebrew/cask`.

### Direct Download (DMG Installer)

Download `Orbit-<version>-arm64.dmg` from the [latest GitHub Release](https://github.com/nhm7/orbit/releases/latest), open it, and drag **Orbit.app** into **Applications**.

### First launch

Release builds may be ad-hoc signed rather than signed with an Apple Developer ID, and are not notarized by the build process. macOS may block them because Apple cannot verify the developer or check the app for malicious software. Only continue if you trust the download and its source.

1. Try to open Orbit from Applications and dismiss the warning.
2. Open **System Settings → Privacy & Security**, scroll down, and select **Open Anyway** if it is offered.
3. Confirm the prompt and authenticate if asked. See [Apple's instructions](https://support.apple.com/en-us/102445) for details.

This creates an exception for the app; do not disable macOS security checks globally.

### Build from Source

Requires **macOS 26+ (Tahoe)** on **Apple Silicon (`arm64`)** and Xcode Command Line Tools:

```bash
./Scripts/build_app.sh
```

Outputs `dist/Orbit-<version>-arm64-macos.zip` and `dist/Orbit-<version>-arm64.dmg`.

## Testing & Verification

```bash
./Scripts/test_local.sh
```

GitHub Actions (`.github/workflows/ci.yml`) runs a sequential pipeline (`validate` → `macos` test, build, release, and Homebrew Cask update). Outdated PR runs cancel automatically, while `main` release runs run to completion.

## Documentation

- [Architecture](docs/ARCHITECTURE.md) — Module layout, energy efficiency design, and HIG tokens
- [Configuration](docs/CONFIGURATION.md) — Settings reference, Google Drive API setup, and safety rules
- [Development & Releases](docs/DEVELOPMENT.md) — Local tests, builds, CI/CD, and Homebrew Cask updates

## Privacy & data

Orbit has no telemetry or Orbit cloud backend. It does contact Google when you connect Drive, and contacts the relevant update services when checking for updates. Google sign-in requests access to your entire Drive, even if you select one folder to sync. You can disconnect from Orbit and revoke its access in your Google account.

Settings are stored at `~/Library/Application Support/Orbit/config.json`; Google credentials and tokens are stored in macOS Keychain. Activity logs are stored at `~/Library/Logs/Orbit/` and may include error details and file paths. Clearing the activity list in the app does not delete the saved log files.

## License

MIT — see [LICENSE](LICENSE).
