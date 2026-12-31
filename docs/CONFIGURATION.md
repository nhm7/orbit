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

This setup requires a Google Cloud project. If you haven't used Google Cloud before, allow some time for it; Orbit does not provide a shared client ID.

1. In [Google Cloud Console](https://console.cloud.google.com/), create or select a project and enable the **Google Drive API**.
2. Configure the OAuth consent screen and audience. If the app is in testing mode, add your Google account as a test user.
3. Under **APIs & Services → Credentials**, create an OAuth client ID for a **Desktop app**.
4. Copy the client ID into **Orbit → Cloud Sync**. Add the client secret if your Google project supplies one, then choose **Sign in with Google**.
5. Choose the folders and direction, and try test mode with a small folder before enabling automatic sync.

Google asks you to grant Orbit access to your entire Drive; choosing a folder in Orbit does not limit that Google permission. Sync can replace files and is not a backup. Google-native documents are not copied as regular files.

Orbit uses an ephemeral `127.0.0.1` loopback callback with OAuth 2.0 + PKCE, shuts the listener down immediately after sign-in, and polls Google's lightweight Changes API (`startPageToken` + `/drive/v3/changes`) on your chosen interval.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `googleDriveFolderID` | `root` | Remote Drive folder ID (`My Drive` by default) |
| `googleDriveFolderName` | `My Drive` | Display name for the chosen Google Drive folder |
| `iCloudDrivePath` | Not selected | The local folder to sync; choose it before starting |
| `direction` | `bidirectional` | `Both ways`, `Google Drive → iCloud Drive`, or `iCloud Drive → Google Drive` |
| `moveConflictsAside` | `true` | Keeps a copy when versions differ in size and modification times are within 2 minutes; this is not a backup |
| `propagateDeletions` | `false` | Retained for compatibility with older settings; ignored. Deletions are not synced. |
| `sweepIntervalMinutes` | `30` | How often to check Google Drive's Changes API |
| `debounceSeconds` | `8` | Wait time after saving a local file before uploading |
| `dryRun` | `false` | Test mode — reports actions without modifying files |
| `excludePatterns` | `.DS_Store`, `*.tmp`, `*.gdoc`, ... | Case-insensitive exact names or simple `*` prefix/suffix globs (`*.orbit-tmp` is always excluded) |

> Tip: Google OAuth apps left in **Testing** mode expire refresh tokens after 7 days. Publish the OAuth consent screen in Google Cloud Console for long-running background sync.

## Keep Awake

| Mode | What stays awake | Best For |
| :--- | :--- | :--- |
| `Mac Only` | Mac stays awake; screen sleeps normally | Mac mini / background jobs |
| `Mac & Screen` | Both Mac and screen stay awake | Presentations, dashboards |
| `Custom` | Choose individually | Fine-grained control |

Under **Keep Mac awake even when Orbit is closed**, Orbit can inspect and apply plugged-in `pmset -c` power settings (`sleep 0`, `disksleep 0`, `displaysleep 10`, wake over network, restart after power cut). The suggested defaults set fixed values; they do not restore the settings previously in use.

## Upgrades

Only tools detected on this Mac are shown. A manual Homebrew or native Claude update can install a newer version than the one Orbit checked.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `cooldownHours` | `24` | Waits this long before installing new releases (`0` = no wait). For Homebrew, the timer starts when Orbit first sees each update (`firstSeenHomebrewVersions`). |
| `checkIntervalHours` | `12` | Background check frequency |
| `autoUpgradeEnabled` | `false` | Automatically install eligible npm and uv updates at the selected version. Homebrew and Claude Code remain manual. |
| `onlyOnACPower` | `true` | Defer scheduled checks and installs on battery |
| `macOSReminderDays` | `5` | Days before notifying about a waiting macOS update |
| `autoInitiateMacOSUpdate` | `false` | Auto-download waiting macOS updates once after reminder threshold |

## Cleaner

Cleaner supports Claude temporary files and Cargo `.crate` archives. Other cache targets and Xcode DerivedData from older versions are no longer cleaned, even if they remain selected in an older settings file. Their own tools may offer separate cleanup commands.

Turning Cleaner on schedules automatic cleanup. Orbit filters supported files by modification date and skips detected running tools. Scan results are estimates: files can change between scanning and cleanup. Trash is the default; permanent deletion is optional.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `moveToTrash` | `true` | Moves removed files to Trash so they can be recovered |
| `minUnusedDays` | `14` | Only cleans supported files last modified before this threshold |
| `intervalHours` | `168` (weekly) | Automatic cleanup schedule |
| `onlyOnACPower` | `true` | Defer scheduled cleanup on battery |
