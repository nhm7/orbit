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

Orbit is a collection of small, focused macOS utilities that quietly **orbit** around your Mac — staying out of the way until you need them. Built with **pure SwiftUI + AppKit** (no Electron, no WebViews, zero external dependencies), background work is event-driven (`FSEvents`) and coalesced through `NSBackgroundActivityScheduler` so idle energy draw stays near zero.

## Features

| Tool | Description | Default Placement |
| :--- | :--- | :---: |
| **Cloud Sync** | Syncs **directly via the Google Drive API v3** (OAuth 2.0 + PKCE in macOS Keychain — no Google Drive Desktop app required) with a local iCloud Drive folder using `FSEvents` and Google's lightweight Changes API. | Menu Bar + Window |
| **Keep Awake** | Stops your Mac or screen from sleeping while Orbit is open (`Mac Only`, `Mac & Screen`, `Custom`, optional timer), plus optional 24×7 plugged-in system power settings. | Menu Bar + Window |
| **Upgrades** | Checks only installed tools (Homebrew, Claude Code CLI, global npm, `uv`) plus macOS updates, waiting before installing new releases to skip early buggy versions. | Window only (pinnable) |
| **Cleaner** | Frees space from old, unused temporary caches (only shows tools found on this Mac). Moves files to Trash by default and skips running apps. | Window only (pinnable) |

### Simple by Design
- **One clean page per tool** — no confusing Basic/Advanced mode switch; everyday options are front and center, and rare tweaks sit quietly in a collapsed **More options** row.
- **Customizable Menu Bar popover** — pin only the tools you want quick access to; hiding a tool keeps it working.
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

GitHub Actions (`.github/workflows/ci.yml`) runs a single sequential pipeline (`validate` → `macos` test, build, release, and Homebrew Cask update) with `cancel-in-progress: true` so older runs cancel automatically.

## Documentation

- [Architecture](docs/ARCHITECTURE.md) — Module layout, energy efficiency design, and HIG tokens
- [Configuration](docs/CONFIGURATION.md) — Settings reference, Google Drive API setup, and safety rules
- [Development & Releases](docs/DEVELOPMENT.md) — Local tests, builds, CI/CD, and Homebrew Cask updates

## Privacy & Data

- Settings: `~/Library/Application Support/Orbit/config.json`
- Google Drive OAuth credentials & tokens: **macOS Keychain** (`dev.nhm7.orbit.gdrive`) — never written in plaintext
- Logs (1 MB rolling cap + `.1` backup): `~/Library/Logs/Orbit/orbit.log`
- No telemetry, no Orbit cloud backend, no persistent root daemon.

## License

MIT — see [LICENSE](LICENSE).
