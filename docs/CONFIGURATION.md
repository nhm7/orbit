# Configuration Guide

Orbit stores settings in a single local JSON file:

```text
~/Library/Application Support/Orbit/config.json
```

Google Drive OAuth credentials and tokens are stored in **macOS Keychain** under service `dev.nhm7.orbit.gdrive` — never in `config.json`.

Logs are written to a rolling file (1 MB threshold per file; rotates atomically to `orbit.log.1` on the next write after exceeding 1 MB):

```text
~/Library/Logs/Orbit/orbit.log
```

## General Settings (top-level `config.json`)

Orbit recovers valid sections independently if a field in `config.json` is invalid: invalid top-level `version` (non-integer or `< 1`), `notificationsEnabled`, or `showDockIconWhenWindowOpen` reset those fields to defaults; invalid `toolPreferences` entries (non-object values or non-boolean `enabled`/`showInMenuBar` keys) reset only the invalid entry/field; and invalid fields inside `cloudSync`, `power`, `upgrade`, or `cleaner` reset the enclosing section to defaults (unknown `power.preset` strings silently map to `.macOnly`). Any skipped/invalid field triggers a deduplicated atomic backup at `config.json.bak` (or a timestamped `config.json.<timestamp>-<id>.bak` if `config.json.bak` already exists with different content). Read-only mode activates when `version` is newer than Orbit supports or when a read/parse/partial-recovery failure also fails to write a backup.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `version` | `1` | Schema version; newer versions open read-only to avoid overwriting settings |
| `notificationsEnabled` | `true` | Send macOS notifications for waiting or downloaded macOS and Apple software updates |
| `showDockIconWhenWindowOpen` | `true` | Show Orbit in the Dock and Command-Tab while the main window is open |
| `toolPreferences` | Menu bar: `cloudSync`, `power` (`true`); `upgrade`, `cleaner` (`false`) | Per-tool `enabled` and `showInMenuBar` flags (all tools start disabled) |

## Cloud Sync (Google Drive API v3 ↔ iCloud Drive)

Orbit connects **directly to Google Drive's REST API v3** — no Google Drive Desktop app is required.

### Setting up Google Drive sign-in

This setup requires a Google Cloud project. If you haven't used Google Cloud before, allow some time for it; Orbit does not provide a shared client ID.

1. In [Google Cloud Console](https://console.cloud.google.com/), create or select a project and enable the **Google Drive API**.
2. Configure the OAuth consent screen and audience. If the app is in testing mode, add your Google account as a test user.
3. Under **APIs & Services → Credentials**, create an OAuth client ID for a **Desktop app**.
4. Copy the client ID into **Orbit → Cloud Sync**. Add the optional client secret if your Google project supplies one, then choose **Sign in with Google**.
5. Choose the folders and direction, and run **Test mode** (enabled by default for new configurations) with a small folder before switching to live sync.

Google asks you to grant Orbit access to your entire Drive; choosing a folder in Orbit does not limit that Google permission. Sync can replace files and is not a backup. Only **My Drive** folders are supported (Shared Drives and "Shared with me" folders outside My Drive are not supported). Overwrite downloads preserve existing POSIX permission bits (`0o777`) when replacing a file, though extended attributes and original creation dates are not preserved, and once a baseline exists, in-place edits that keep the exact same byte size within 2 seconds are not re-hashed.

Orbit uses an ephemeral `127.0.0.1` loopback callback with OAuth 2.0 + PKCE, shuts the listener down immediately after sign-in, and polls Google's lightweight Changes API (`startPageToken` + `/drive/v3/changes`) on your chosen interval.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `googleDriveFolderID` | `root` | Remote Drive folder ID (`My Drive` by default) |
| `googleDriveFolderName` | `My Drive` | Display name for the chosen Google Drive folder |
| `iCloudDrivePath` | Not selected | The local folder to sync; choose it before starting |
| `direction` | `bidirectional` | `Both ways` (`bidirectional`), `Google Drive → iCloud Drive` (`googleToICloud`), or `iCloud Drive → Google Drive` (`iCloudToGoogle`) |
| `moveConflictsAside` | `true` | Keeps a timestamped copy (never synced back, including dotfiles and extensionless files) when both sides changed since the last synced baseline (`~/Library/Application Support/Orbit/manifests/`), or on first sync when content differs (or MD5 is unavailable and size differs or timestamps are at least 2 seconds apart) within 2 minutes; this is not a backup |
| `sweepIntervalMinutes` | `30` | How often to check Google Drive's Changes API (clamped `5`–`10080`; UI offers `5 min`–`2 hours`) |
| `debounceSeconds` | `8` | Wait time after saving a local file before running a sync (clamped `2`–`300`; UI offers `2 sec`–`30 sec`) |
| `dryRun` | `true` | Test mode — reports actions without modifying files |
| `excludePatterns` | `.DS_Store`, `*.tmp`, `*.partial`, `*.icloud`, `*.gdoc`, `*.gsheet`, `*.gslides`, `*.gform`, `.git`, `node_modules` | Case-insensitive exact names or simple `*` prefix/suffix globs (bare `*` / `*.` are ignored and middle wildcards match literally; `*.orbit-tmp`, conflict copies, evicted/conflicted/dataless (`SF_DATALESS`) iCloud items, macOS package bundles, and symlinks are always skipped; Google-native docs, Drive shortcuts, and sizeless Drive items are not copied, though a name collision with a regular file or folder stops sync safely) |
| `lastChangePageToken` | `null` | Persisted Google Drive Changes API cursor (captured before listing, saved after a clean live sync, updated on zero-change polls when Drive advances `newStartPageToken`, and cleared on account change, Google Drive folder change, sign-out, or token expiry) |

> Legacy `propagateDeletions` keys in older `config.json` files are ignored and dropped on save. Deletions are not synced.
>
> Tip: Google OAuth apps left in **Testing** mode expire refresh tokens after 7 days. Publish the OAuth consent screen in Google Cloud Console for long-running background sync.

## Keep Awake

| Setting | Default | Description |
| :--- | :--- | :--- |
| `preset` | `macOnly` | `Mac Only` (`macOnly`), `Mac & Screen` (`macAndDisplay`), or `Custom` (`custom`; legacy aliases `server24x7`, `off`, and `displayAwake` remain decodable) |
| `preventSystemSleep` | `true` | Prevent Mac sleep in `Custom` mode |
| `preventDisplaySleep` | `false` | Prevent screen sleep in `Custom` mode |
| `durationMinutes` | `0` | Timer duration in minutes (`0` = until turned off; clamped `0`–`525600`; UI offers `Until turned off`, `30 min`–`8 hours`) |
| `activeUntil` | `null` | Persisted timer deadline (RFC 3339) checked across relaunches and after wake |
| `previousACSnapshot` | `null` | Validated AC Power backup captured before 24×7 Mode runs |

Under **Keep Mac awake when Orbit is not running**, Orbit inspects plugged-in `pmset -g custom` AC settings (`sleep`, `disksleep`, `displaysleep`, `womp`, `autorestart`). When no valid backup is already saved, Orbit checks that `config.json` is not in read-only mode (newer schema version or failed backup recovery) and reads/validates a snapshot of your previous AC settings (`previousACSnapshot`); if backup capture fails or Orbit is in read-only mode, Orbit aborts without changing system settings. Only the keys reported by `pmset -g custom` for `AC Power:` on your Mac are modified, and the backup is only saved if authorization succeeds. **Restore Previous Settings…** displays the saved timestamp and values before restoring them (and keeps the saved backup if clearing it fails or the settings file is read-only). If no valid snapshot is saved (including if a stored backup cannot be validated), **Set Suggested Defaults…** reads `pmset -g custom` (aborting without changing power settings or clearing an invalid backup if it cannot be read) and applies defaults (`sleep 10`, `disksleep 10`, `displaysleep 10`, `womp 0`, `autorestart 0`) scoped to the supported keys before clearing any invalid backup.

## Upgrades

Only tools detected on this Mac are shown. A manual Homebrew update can install a newer version than the one Orbit checked (pinned formulae/casks and `"latest"` casks are skipped); npm, uv, and npm-installed Claude Code install the checked version (deprecated npm versions are skipped). Native and unrecognized Claude Code installs (including bun/pnpm/yarn global installs) are checked read-only (update with `claude update`), and Homebrew cask Claude Code installs are tracked under Homebrew Apps to avoid duplicates.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `cooldownHours` | `24` | Waits this long before installing new releases (`0` = no wait; UI offers `No wait`, `12 hours`–`1 week`). For Homebrew, the timer starts when Orbit first sees each update (`firstSeenHomebrewVersions`). |
| `checkIntervalHours` | `12` | Background check frequency (clamped `1`–`8760`; UI offers `1 h`–`1 week`) |
| `autoUpgradeEnabled` | `false` | Automatically install eligible npm and uv updates after completed checks. Homebrew and Claude Code remain manual. |
| `manageHomebrew` / `manageHomebrewCasks` | `true` | Check Homebrew formulae / desktop apps (casks) |
| `manageClaudeCode` / `manageNpmGlobal` / `manageUvTools` | `true` | Check Claude Code CLI (`npm`, native/unknown read-only, or via Homebrew Apps), global npm packages, and `uv` tools |
| `checkMacOSUpdates` | `true` | Check waiting macOS and Apple software updates |
| `onlyOnACPower` | `true` | Defer scheduled checks and installs on battery |
| `macOSReminderDays` | `5` | Days before warning/notifying about a waiting macOS update (clamped to minimum `1`; UI offers `1 day`–`2 weeks`; notification throttle only advances when macOS permits delivery) |
| `autoInitiateMacOSUpdate` | `false` | Auto-download waiting macOS/Apple software updates during scheduled checks after reminder threshold (throttles follow-up attempts for 24 hours after any download attempt starts; cancelled attempts revert `lastMacOSDownloadAttemptAt`; skips download if the parsed label is missing or unsafe) |

Note: `uv` tools require a `uv` version supporting `--show-extras` and `--show-with`, and tools installed with `--with` dependencies are skipped so Orbit never strips extras or injected packages.

Persisted macOS update tracking fields in `upgrade`: `firstSeenMacOSUpdate`, `firstSeenMacOSUpdateLabel`, `lastNotifiedMacOSUpdateLabel`, `lastNotifiedMacOSUpdateAt`, `lastDownloadedMacOSUpdateLabel`, and `lastMacOSDownloadAttemptAt`.

## Cleaner

Cleaner supports only Claude Code temporary files (`$CLAUDE_CONFIG_DIR/debug` and `shell-snapshots`, defaulting to `~/.claude/debug` and `~/.claude/shell-snapshots`) and Cargo `.crate` archives (`$CARGO_HOME/registry/cache`, defaulting to `~/.cargo/registry/cache`, case-insensitive). Environment overrides are trimmed of ASCII spaces, must be absolute paths starting with `/`, must not contain `..` path segments or control characters (including tabs and newlines), and neither the path nor its symlink target may match (case-insensitively) `/`, `/tmp`, `/var`, `/private`, `/private/tmp`, `/private/var`, `/Users`, `/opt`, `/Applications`, `/Library`, `/Volumes`, your home directory (or its symlink-resolved path), `~/Library`, or anything under `/System`, `/usr`, `/bin`, `/sbin`, `/etc`, `/private/etc`, `/dev`, `~/Desktop`, `~/Documents`, `~/Downloads`, or `~/.ssh`. Other cache targets and Xcode DerivedData from older versions are no longer cleaned, even if they remain selected in an older settings file. Their own tools may offer separate cleanup commands.

Turning **Automatic cleanup** on schedules recurring cleanup. Orbit filters supported files by modification date (up to 32 directory levels deep) and skips detected running tools for the current user — including script-based and versioned Claude Code installs (failing closed if process detection fails). Permanent deletion traverses and unlinks via `O_NOFOLLOW`/`openat`/`unlinkat` after re-checking file identity/size/mtime; Trash moves re-verify the pinned cache folder, every ancestor directory, and file metadata before calling macOS Trash. Trash is the default; switching to permanent deletion (or turning on Automatic cleanup while permanent deletion is active) prompts for confirmation.

| Setting | Default | Description |
| :--- | :--- | :--- |
| `enabledTargets` | `["claudeCode"]` | Only `claudeCode` and `cargo` are supported (`cargo` starts unchecked) |
| `moveToTrash` | `true` | Moves removed files to Trash so they can be recovered |
| `minUnusedDays` | `14` | Only cleans supported files last modified before this threshold (minimum `1`; UI offers `1`–`90 days`) |
| `intervalHours` | `168` (weekly) | Automatic cleanup schedule (clamped `6`–`8760`; UI offers `6 hours`–`1 month`) |
| `onlyOnACPower` | `true` | Defer scheduled cleanup on battery |
