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

- **Cloud Sync** copies files between Google Drive and a folder in iCloud Drive. Setup requires a Google Cloud project and OAuth client; see the [setup guide](docs/CONFIGURATION.md#setting-up-google-drive-sign-in). Sync can overwrite files and is not a backup. Deletions are not synced; in both-way mode a deleted file can return from the other drive.
- **Keep Awake** temporarily prevents your Mac or screen from sleeping. You can also change the Mac's plugged-in power settings; those changes remain after Orbit quits.
- **Upgrades** checks supported installed command-line tools, Homebrew apps (casks), and macOS for updates. Automatic installation is optional and limited to global `npm` and `uv` tools (Homebrew and Claude Code remain manual; native Claude Code is checked read-only). Waiting before an update does not guarantee it is free of problems.
- **Cleaner** scans Claude Code temporary files and Cargo download archives for old files. Turning Cleaner on also schedules automatic cleanup. Review its settings before enabling it.

On a new installation, all tools start off. Open a tool in the sidebar to review its settings before turning it on. Closing the window leaves Orbit running in the menu bar; choose **Quit Orbit** there to stop it.

## Installation

### Download

Download `Orbit-<version>-arm64.dmg` from the [latest GitHub Release](https://github.com/nhm7/orbit/releases/latest), open it, and drag **Orbit.app** into **Applications**.

### Homebrew

If you use Homebrew, install with:

```bash
brew tap nhm7/orbit https://github.com/nhm7/orbit
brew install --cask nhm7/orbit/orbit
```

Upgrade later with `brew update && brew upgrade --cask nhm7/orbit/orbit`. Use the full tap name: `brew install --cask orbit` may install an unrelated app.

### First launch

Release builds may be ad-hoc signed rather than signed with an Apple Developer ID, and are not notarized by the build process. macOS may block them because Apple cannot verify the developer or check the app for malicious software. Only continue if you trust the download and its source. Upgrading an ad-hoc signed build may prompt again for macOS Keychain access.

1. Try to open Orbit from Applications and dismiss the warning.
2. Open **System Settings → Privacy & Security**, scroll down, and select **Open Anyway** if it is offered.
3. Confirm the prompt and authenticate if asked. See [Apple's instructions](https://support.apple.com/en-us/102445) for details.

This creates an exception for the app; do not disable macOS security checks globally.

### Build from Source

Requires **macOS 26+ (Tahoe)** on **Apple Silicon (`arm64`)** and Xcode Command Line Tools (Swift 6.2 toolchain in `.v5` language mode):

```bash
./Scripts/build_app.sh
```

Outputs `dist/Orbit.app`, `dist/Orbit-<version>-arm64-macos.zip`, `dist/Orbit-<version>-arm64.dmg`, and `.sha256` checksum sidecars.

## Testing & Verification

```bash
./Scripts/test_local.sh
```

GitHub Actions (`.github/workflows/ci.yml`) runs a sequential pipeline (`validate` → read-only `macos` tests/build → `main`-only `release` packaging, GitHub Release, and Homebrew Cask update), with `.github/workflows/release.yml` providing manual versioned releases. Outdated PR runs cancel automatically, while `main` release runs run to completion.

## Documentation

- [Product concept](docs/PRODUCT-CONCEPT.md) — Design principles, sync safety and release verification
- [Architecture](docs/ARCHITECTURE.md) — Module layout, energy efficiency design, and HIG tokens
- [Configuration](docs/CONFIGURATION.md) — Settings reference, Google Drive API setup, and safety rules
- [Development & Releases](docs/DEVELOPMENT.md) — Local tests, builds, CI/CD, and Homebrew Cask updates

## Privacy & data

Orbit has no telemetry or Orbit cloud backend. It does contact Google when you connect Drive, and contacts the relevant update services when checking for updates. Google sign-in requests access to your entire Drive, even if you select one folder to sync. You can disconnect from Orbit and revoke its access in your Google account.

Settings are stored at `~/Library/Application Support/Orbit/config.json` (with unreadable configs preserved as `config.json.bak` backups), sync baselines at `~/Library/Application Support/Orbit/manifests/` (storing account email/ID, local root path, Drive folder/file IDs, synced relative paths, file sizes, modification timestamps, and remote MD5 checksums), and Google credentials/tokens in macOS Keychain. Activity logs are stored at `~/Library/Logs/Orbit/` and may include error details, file paths, and your signed-in Google account email. Clearing the activity list in the app does not delete the saved log files.

Keyboard shortcuts: `⌘1`–`⌘7` switch views (`⌘,` also opens Settings), and `⌘R` runs a read-only test/refresh for the current view.

## License

MIT — see [LICENSE](LICENSE).
