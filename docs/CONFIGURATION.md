# Configuration Guide

Orbit stores all preferences in a single atomic JSON file:

```text
~/Library/Application Support/Orbit/config.json
```

Logs are written to a rolling file (1 MB cap):

```text
~/Library/Logs/Orbit/orbit.log
```

## Per-Tool UI Controls

Every tool independently supports:
- **Enabled / Disabled** switch
- **Show in Menu Bar** pin toggle (`Cloud Sync` and `Keep Awake` are pinned by default; `Upgrades` and `Cleaner` stay quiet inside the main window)
- **Basic / Advanced** mode switch to keep everyday screens clean while exposing full controls for power users

## Cloud Sync

| Setting | Default | Description |
| :--- | :--- | :--- |
| `googleDrivePath` | Auto-detected | Usually `~/Library/CloudStorage/GoogleDrive-*/My Drive` |
| `iCloudDrivePath` | Auto-detected | `~/Library/Mobile Documents/com~apple~CloudDocs` |
| `direction` | `bidirectional` | `bidirectional`, `googleToICloud`, or `iCloudToGoogle` |
| `sweepIntervalMinutes` | `30` | Periodic background safety sweep |
| `debounceSeconds` | `8` | Coalesces rapid `FSEvents` bursts |
| `dryRun` | `false` | Logs planned sync actions without writing files |
| `moveConflictsAside` | `true` | Keeps conflict copies when both sides changed recently |
| `propagateDeletions` | `false` | Moves deleted items to Trash in one-way sync modes only |
| `excludePatterns` | `.DS_Store`, `*.tmp`, `*.gdoc`, ... | Exact names or case-insensitive `*.ext` suffix patterns |

## Keep Awake & Mac mini 24×7 Mode

| Preset | System Sleep | Display Sleep | Best For |
| :--- | :--- | :--- | :--- |
| `Normal` | Default | Default | Regular desktop/laptop behavior |
| `Display Awake` | Prevented | Prevented | Presentations, monitoring, downloads |
| `24×7 Server` | Prevented | Allowed | Mac mini running Google Drive / background services 24×7 |
| `Custom` | Configurable | Configurable | Fine-grained control |

In **Advanced** mode, Orbit inspects `pmset -g` and provides the recommended Mac mini server command:

```bash
sudo pmset -c sleep 0 disksleep 0 womp 1 autorestart 1 displaysleep 10
```

## Upgrades (Security Cooldown)

| Setting | Default | Description |
| :--- | :--- | :--- |
| `cooldownHours` | `24` | Only installs releases published older than this many hours |
| `checkIntervalHours` | `12` | Background check interval |
| `autoUpgradeEnabled` | `false` | Automatically apply eligible upgrades in background |
| `onlyOnACPower` | `true` | Defer scheduled checks/upgrades on battery |
| `macOSReminderDays` | `5` | Days before notifying about a forgotten macOS update |
| `autoInitiateMacOSUpdate` | `false` | Automatically run `softwareupdate --download --recommended` after reminder threshold |

Supported sources: Homebrew formulae, Homebrew casks, Claude Code CLI (`@anthropic-ai/claude-code`), global npm packages, `uv` tools, and macOS Software Updates.

## Cleaner (Unused Caches Only)

| Setting | Default | Description |
| :--- | :--- | :--- |
| `minUnusedDays` | `14` | Only files untouched longer than this threshold are eligible |
| `intervalHours` | `168` (weekly) | Background sweep cadence |
| `onlyOnACPower` | `true` | Skip scheduled cleanup on battery |
| `moveToTrash` | `false` | Send removed cache files to Trash instead of deleting directly |

Default enabled targets: `uv`, `npm`, `Homebrew Downloads`, and `Claude Code Temp & Debug` (`~/.claude/debug` and `~/.claude/shell-snapshots` — never credentials or settings). Optional targets: `pip`, `pnpm`, `cargo`, and `Xcode DerivedData`. Any target whose owning process is currently running is skipped automatically.
