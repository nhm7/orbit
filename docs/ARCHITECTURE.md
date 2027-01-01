# Architecture

Orbit is structured around minimal runtime overhead, strict separation of pure logic from macOS UI/frameworks, and Apple Human Interface Guidelines compliance.

## Module Layout

```text
Package.swift
├── Sources/
│   ├── OrbitCore/                  # Pure Foundation library (zero UI dependencies)
│   │   ├── CleanerPolicy.swift     # Retention cutoff, filename & containment rules
│   │   ├── DriveHelpers.swift      # Canonical paths, query escaping, safe paths, OAuth encoding, MIME & RFC3339 helpers
│   │   ├── PmsetParser.swift       # macOS `pmset -g custom` parser & bounded AC snapshot validator
│   │   ├── SyncFileSnapshot.swift  # Regular-file metadata snapshot for transfer TOCTOU checks
│   │   ├── SyncManifest.swift      # Persistent 3-way baseline manifest for conflict detection & MD5 skips
│   │   ├── SyncRules.swift         # Exclusion globs & dotfile/extensionless-safe conflict-copy naming
│   │   └── UpgradePolicy.swift     # Security cooldown, prerelease filtering, Claude Code install classifier & CLI parsers
│   └── Orbit/                      # Native macOS SwiftUI + AppKit app (guarded in Package.swift via #if os(macOS))
│       ├── OrbitApp.swift          # Window (suppressed on launch) + MenuBarExtra entry point
│       ├── Core/                   # OrbitStore, ConfigStore, EnergyScheduler (+ PowerSourceMonitor), KeychainStore, LaunchAtLogin, NotificationService, OrbitLogger, OrbitMenuBarIcon, OrbitTheme, OrbitTool, ProcessRunner (posix_spawn process groups)
│       ├── Tools/                  # CloudSync (Drive API v3 + OAuth PKCE), Power, Upgrade, Cleaner services
│       ├── UI/                     # Reusable HIG components & SwiftUI views
│       └── Resources/              # Assets.xcassets (AppIcon)
├── Resources/
│   └── Info.plist                  # App bundle manifest template
└── Tests/
    └── OrbitCoreTests/             # XCTest unit tests for OrbitCore
```

## Runtime Flow

```mermaid
flowchart LR
    UI["SwiftUI Window & MenuBarExtra"] --> Store["OrbitStore (@MainActor)"]
    Store --> Config["ConfigStore (config.json)"]
    Store --> Sync["CloudSyncService (FSEvents + Drive API v3)"]
    Sync --> Auth["GoogleDriveAuth (OAuth PKCE)"]
    Auth --> Keychain["KeychainStore"]
    Store --> Power["PowerManager (IOKit)"]
    Store --> Upgrade["UpgradeService"]
    Store --> Cleaner["CleanerService"]
    Sync --> Core["OrbitCore (pure Foundation)"]
    Power --> Core
    Upgrade --> Core
    Cleaner --> Core
    Sync --> Sched["EnergyScheduler (NSBackgroundActivityScheduler)"]
    Upgrade --> Sched
    Cleaner --> Sched
```

## Energy Efficiency Strategy

- **No Electron or WebViews** — native SwiftUI/AppKit keeps memory footprint minimal.
- **No busy polling** — Cloud Sync listens locally via macOS `FSEvents` with debounce coalescing, skips MD5 hashing of unchanged files using a local baseline manifest (`~/Library/Application Support/Orbit/manifests/`), and checks Google Drive via the lightweight Changes API (`startPageToken` + `/drive/v3/changes`).
- **Coalesced wakeups** — `NSBackgroundActivityScheduler` sets a 25% tolerance window (minimum 15 seconds) and `.background` QoS so macOS schedules work alongside other system maintenance.
- **Native IOKit assertions & live power source monitoring** — Keep Awake uses `IOPMAssertionCreateWithName` directly (no child `caffeinate` processes) and persists timer deadlines across relaunches, while `PowerSourceMonitor` tracks AC/battery state live via `IOPSNotificationCreateRunLoopSource`.
- **Clean subprocess teardown** — CLI commands run inside their own `posix_spawn` process groups (`POSIX_SPAWN_SETPGROUP`) so timeouts, cancellations, and app quit reap child trees without pipe-drain deadlocks.
- **AC Power Awareness** — Heavy scheduled tasks (upgrades and cache cleanup) can automatically skip when a MacBook is on battery power while running continuously on desktop Macs (Mac mini, Studio, iMac).

## Apple HIG Design Tokens

Color restraint keeps the interface calm and legible in Light, Dark, and High Contrast appearances (`Sources/Orbit/Core/OrbitTheme.swift`; package targets Swift tools 6.2 in `.v5` language mode while strict-concurrency cleanup progresses):

| Token | Role |
| :--- | :--- |
| `syncBlue` / `syncButtonTint` | Cloud Sync badges & accessible prominent button fill |
| `powerOrange` / `powerButtonTint` | Keep Awake badges & accessible prominent button fill |
| `upgradeIndigo` / `upgradeButtonTint` / `upgradeIndigoText` | Upgrades badges, button fill, & adaptive badge text |
| `cleanerTeal` / `cleanerButtonTint` | Cleaner badges & accessible prominent button fill |
| `destructiveButtonTint` | Accessible prominent button fill for permanent deletion |
| `statusGreen` (adaptive green) | Active / healthy state |
| `statusAmber` (adaptive ochre / warm amber) | Warnings, test mode, and cooldown badges |
| `alertCoral` (adaptive coral / red) | Errors and failed states |
