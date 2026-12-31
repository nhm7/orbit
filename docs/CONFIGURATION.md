# Configuration Guide

Orbit stores settings in a single local JSON file:

```text
~/Library/Application Support/Orbit/config.json
```

Google Drive OAuth credentials and tokens are stored in **macOS Keychain** under service `dev.nhm7.orbit.gdrive` — never in `config.json`.

Logs are written to a rolling file (1 MB cap, rotates to `orbit.log.1`):

```text
~/Library/Logs/Orbit/orbit.log
```

## Cloud Sync (Google Drive API v3 ↔ iCloud Drive)

Orbit connects **directly to Google Drive's REST API v3** — no Google Drive Desktop app is required.

### Setting up Google Drive sign-in
1. Open [Google Cloud Console](https://console.cloud.google.com/) and create (or select) a project.
2. Enable the **Google Drive API**.
3. Go to **APIs & Services → Credentials → Create Credentials → OAuth client ID** and choose **Desktop app**.
4. Copy the **Client ID** (and optional **Client Secret**) into Orbit → **Cloud Sync**, then click **Sign in with Google**.

Orbit uses an ephemeral `127.0.0.1` loopback callback with OAuth 2.0 + PKCE, shuts the listener down immediately after sign-in, and polls Google's lightweight Changes API (`startPageToken` + `/drive/v3/changes`) on your chosen interval.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `googleDriveFolderID` | `root` | Remote Drive folder ID (`My Drive` by default) |
| `googleDriveFolderName` | `My Drive` | Display name for the chosen Google Drive folder |
| `iCloudDrivePath` | Auto-detected | `~/Library/Mobile Documents/com~apple~CloudDocs` |
| `direction` | `bidirectional` | `Both ways`, `Google Drive → iCloud Drive`, or `iCloud Drive → Google Drive` |
| `moveConflictsAside` | `true` | Keeps a copy when versions differ in size and modification times are within 2 minutes; this is not a backup |
| `propagateDeletions` | `false` | Retained for compatibility with older settings; ignored. Deletions are not synced. |
| `sweepIntervalMinutes` | `30` | How often to check Google Drive's Changes API |
| `debounceSeconds` | `8` | Wait time after saving a local file before uploading |
| `dryRun` | `false` | Test mode — reports actions without modifying files |
| `excludePatterns` | `.DS_Store`, `*.tmp`, `*.gdoc`, ... | Exact names or case-insensitive `*.ext` endings |

> Tip: Google OAuth apps left in **Testing** mode expire refresh tokens after 7 days. Publish the OAuth consent screen in Google Cloud Console for long-running background sync.

## Keep Awake

| Mode | What stays awake | Best For |
| :--- | :--- | :--- |
| `Mac Only` | Mac stays awake; screen sleeps normally | Mac mini / background jobs |
| `Mac & Screen` | Both Mac and screen stay awake | Presentations, dashboards |
| `Custom` | Choose individually | Fine-grained control |

Under **Keep Mac awake even when Orbit is closed**, Orbit can inspect and apply plugged-in `pmset -c` power settings (never sleep, screen sleep 10 min, wake over network, restart after power cut). The suggested defaults set fixed values; they do not restore the settings previously in use.

## Upgrades

Only tools detected on this Mac are shown.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `cooldownHours` | `24` | Waits this long before installing new releases (`0` = no wait). For Homebrew, the timer starts when Orbit first sees each update (`firstSeenHomebrewVersions`). |
| `checkIntervalHours` | `12` | Background check frequency |
| `autoUpgradeEnabled` | `false` | Automatically install ready updates |
| `onlyOnACPower` | `true` | Defer scheduled checks and installs on battery |
| `macOSReminderDays` | `5` | Days before notifying about a waiting macOS update |
| `autoInitiateMacOSUpdate` | `false` | Auto-download waiting macOS updates after reminder threshold |

## Cleaner

Only tools detected on this Mac (or with existing cache folders) are shown. Structured caches (`uv`, Homebrew, `npm`, `pnpm`, `pip`) use each tool's native prune command so internal cache indexes stay valid. Xcode DerivedData cleans whole inactive project directories, and flat caches (such as Claude Code and Cargo downloads) delete files older than `minUnusedDays` based on modification time.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `moveToTrash` | `true` | Moves removed files to Trash so they can be recovered (for flat/directory cleanups) |
| `minUnusedDays` | `14` | Only cleans items older than this threshold |
| `intervalHours` | `168` (weekly) | Automatic cleanup schedule |
| `onlyOnACPower` | `true` | Defer scheduled cleanup on battery |
