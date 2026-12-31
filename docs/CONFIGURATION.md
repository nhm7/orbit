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
| `moveConflictsAside` | `true` | Keeps a timestamped copy (never synced back) when both sides differ in content (size or MD5) and modification times are within 2 minutes; this is not a backup |
| `propagateDeletions` | `false` | Retained for compatibility with older settings; ignored. Deletions are not synced. |
| `sweepIntervalMinutes` | `30` | How often to check Google Drive's Changes API (minimum `5`) |
| `debounceSeconds` | `8` | Wait time after saving a local file before running a sync (minimum `2`) |
| `dryRun` | `false` | Test mode — reports actions without modifying files |
| `excludePatterns` | `.DS_Store`, `*.tmp`, `*.partial`, `*.icloud`, `*.gdoc`, `*.gsheet`, `*.gslides`, `*.gform`, `.git`, `node_modules` | Case-insensitive exact names or simple `*` prefix/suffix globs (`*.orbit-tmp`, conflict copies, and Google-native docs are always skipped) |

> Tip: Google OAuth apps left in **Testing** mode expire refresh tokens after 7 days. Publish the OAuth consent screen in Google Cloud Console for long-running background sync.

## Keep Awake

| Mode | What stays awake | Best For |
| :--- | :--- | :--- |
| `Mac Only` | Mac stays awake; screen sleeps normally | Mac mini / background jobs |
| `Mac & Screen` | Both Mac and screen stay awake | Presentations, dashboards |
| `Custom` | Choose individually | Fine-grained control |

Under **Keep Mac awake when Orbit is not running**, Orbit inspects plugged-in `pmset -g custom` AC settings (`sleep`, `disksleep`, `displaysleep`, `womp`, `autorestart`). Before turning on 24×7 Mode, Orbit saves a validated snapshot of your previous AC settings (`previousACSnapshot`) so **Restore Previous Settings…** restores them directly. If no snapshot is saved, **Set Suggested Defaults…** applies fixed values (`sleep 10`, `disksleep 10`, `displaysleep 10`, `womp 0`, `autorestart 0`).

## Upgrades

Only tools detected on this Mac are shown. A manual Homebrew update can install a newer version than the one Orbit checked; npm, uv, and npm-installed Claude Code install the checked version.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `cooldownHours` | `24` | Waits this long before installing new releases (`0` = no wait). For Homebrew, the timer starts when Orbit first sees each update (`firstSeenHomebrewVersions`). |
| `checkIntervalHours` | `12` | Background check frequency |
| `autoUpgradeEnabled` | `false` | Automatically install eligible npm and uv updates at the selected version. Homebrew and Claude Code remain manual. |
| `manageHomebrew` / `manageHomebrewCasks` | `true` | Check Homebrew formulae / desktop apps (casks) |
| `manageClaudeCode` / `manageNpmGlobal` / `manageUvTools` | `true` | Check Claude Code CLI (via `npm`), global npm packages, and `uv` tools |
| `checkMacOSUpdates` | `true` | Check waiting macOS system updates |
| `onlyOnACPower` | `true` | Defer scheduled checks and installs on battery |
| `macOSReminderDays` | `5` | Days before notifying about a waiting macOS update |
| `autoInitiateMacOSUpdate` | `false` | Auto-download waiting macOS updates during scheduled checks after reminder threshold (retries after 24 hours if a previous attempt failed) |

## Cleaner

Cleaner supports only Claude Code temporary files (`~/.claude/debug`, `~/.claude/shell-snapshots`) and Cargo `.crate` archives (`~/.cargo/registry/cache`, case-insensitive). Other cache targets and Xcode DerivedData from older versions are no longer cleaned, even if they remain selected in an older settings file. Their own tools may offer separate cleanup commands.

Turning **Automatic cleanup** on schedules recurring cleanup. Orbit filters supported files by modification date and skips detected running tools (failing closed if process detection fails). Scan results are estimates: files can change between scanning and cleanup. Trash is the default; permanent deletion is optional.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `enabledTargets` | `["claudeCode"]` | Only `claudeCode` and `cargo` are supported (`cargo` starts unchecked) |
| `moveToTrash` | `true` | Moves removed files to Trash so they can be recovered |
| `minUnusedDays` | `14` | Only cleans supported files last modified before this threshold (minimum `1`) |
| `intervalHours` | `168` (weekly) | Automatic cleanup schedule (minimum `6`) |
| `onlyOnACPower` | `true` | Defer scheduled cleanup on battery |
