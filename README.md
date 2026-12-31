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
| **Cloud Sync** | Event-driven Google Drive ↔ iCloud Drive sync with debounced `FSEvents`, ignore patterns, conflict-safe copies, dry-run preview, and Trash-safe deletion. | Menu Bar + Window |
| **Keep Awake** | Native IOKit power assertions (`Normal`, `Display Awake`, `24×7 Server` for Mac mini, `Custom`), timed mode, Google Drive watchdog, and an advanced `pmset` helper. | Menu Bar + Window |
| **Upgrades** | Updates Homebrew formulae/casks, Claude Code CLI, global npm packages, and `uv` tools **only to releases older than 24 hours** (configurable cooldown). Also monitors forgotten macOS updates. | Window only (pinnable) |
| **Cleaner** | Background cleanup for unused caches (`uv`, `npm`, Homebrew, Claude Code debug/snapshots, optional `pip`/`pnpm`/`cargo`/Xcode). Skips active tools automatically and supports dry-run scans. | Window only (pinnable) |

### Designed Around Configurability
- **Menu Bar Footprint Control** — pin only the tools you need for quick access; everything else runs quietly in the main Orbit window.
- **Basic vs. Advanced Modes** — progressive disclosure keeps simple setups effortless while giving power users full control over retention, cooldowns, exclusions, and `pmset` profiles.
- **AC Power Awareness** — defers heavy scheduled tasks on battery power while running seamlessly 24×7 on a Mac mini.

## Installation

### Homebrew (Recommended)

After a release tag (e.g., `v0.1.0`) is published by GitHub Actions:

```bash
brew tap nhm7/orbit https://github.com/nhm7/orbit
brew install --cask nhm7/orbit/orbit
```

> Always include `nhm7/orbit/orbit` — running `brew install --cask orbit` without the tap prefix may install an unrelated app from `homebrew/cask`.

### Direct Download (DMG Installer)

Download `Orbit-<version>-arm64.dmg` from the [latest GitHub Release](https://github.com/nhm7/orbit/releases/latest), open it, and drag **Orbit.app** into **Applications**.

### Build from Source

Requires **macOS 26+ (Tahoe)** on **Apple Silicon (`arm64`)** and Xcode Command Line Tools:

```bash
./Scripts/build_app.sh
```

Outputs `dist/Orbit-<version>-arm64-macos.zip`.

## Testing & Verification

Run the local validation and test script:

```bash
./Scripts/test_local.sh
```

GitHub Actions (`.github/workflows/ci.yml`) automatically runs:
1. Manifest, script, asset, Cask, YAML, and static hygiene checks on `ubuntu-latest`
2. Full `swift test` (`OrbitCoreTests`) and `swift build -c release` on `macos-15`

## Documentation

- [Architecture](docs/ARCHITECTURE.md) — Module layout, energy efficiency design, and HIG tokens
- [Configuration](docs/CONFIGURATION.md) — Every setting, default value, `pmset` Mac mini profile, and safety rules
- [Development & Releases](docs/DEVELOPMENT.md) — Local tests, universal builds, CI/CD, and Homebrew Cask updates

## Privacy & Data

- Config: `~/Library/Application Support/Orbit/config.json`
- Logs (1 MB rolling cap): `~/Library/Logs/Orbit/orbit.log`
- No telemetry, no cloud accounts, no persistent root daemon.

## License

MIT — see [LICENSE](LICENSE).
