# Architecture

Orbit is structured around minimal runtime overhead, strict separation of pure logic from macOS UI/frameworks, and Apple Human Interface Guidelines compliance.

## Module Layout

```text
Package.swift
├── Sources/
│   ├── OrbitCore/                  # Pure Foundation library (zero UI dependencies)
│   │   ├── CleanerPolicy.swift     # Retention cutoff, filename & containment rules
│   │   ├── DriveHelpers.swift      # Canonical paths, query escaping, safe paths, OAuth encoding, MIME & RFC3339 helpers
│   │   ├── PmsetParser.swift       # macOS `pmset -g custom` parser & AC snapshot validator
│   │   ├── SyncFileSnapshot.swift  # Regular-file metadata snapshot for transfer TOCTOU checks
│   │   ├── SyncRules.swift         # Exclusion globs & conflict-copy naming
│   │   └── UpgradePolicy.swift     # Security cooldown, prerelease filtering & CLI output parsers
│   └── Orbit/                      # Native macOS SwiftUI + AppKit app (#if os(macOS))
│       ├── OrbitApp.swift          # Window (suppressed on launch) + MenuBarExtra entry point
│       ├── Core/                   # OrbitStore, ConfigStore, EnergyScheduler, KeychainStore, LaunchAtLogin, NotificationService, OrbitLogger, OrbitMenuBarIcon, OrbitTheme, OrbitTool, ProcessRunner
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
- **No busy polling** — Cloud Sync listens locally via macOS `FSEvents` with debounce coalescing and checks Google Drive via the lightweight Changes API (`startPageToken` + `/drive/v3/changes`) to decide whether a folder scan is needed.
- **Coalesced wakeups** — `NSBackgroundActivityScheduler` sets a 25% tolerance window and `.background` QoS so macOS schedules work alongside other system maintenance.
- **Native IOKit assertions** — Keep Awake uses `IOPMAssertionCreateWithName` directly instead of spawning child `caffeinate` processes, persists timer deadlines across relaunches, and releases assertions cleanly on quit.
- **AC Power Awareness** — Heavy scheduled tasks (upgrades and cache cleanup) can automatically skip when a MacBook is on battery power while running continuously on desktop Macs (Mac mini, Studio, iMac).

## Apple HIG Design Tokens

Color restraint keeps the interface calm and WCAG AA legible in both Light and Dark Mode (`Sources/Orbit/Core/OrbitTheme.swift`):

| Token | Role |
| :--- | :--- |
| `orbitAccent` (`Color.accentColor`) | Primary system accent & info status |
| `syncBlue` | Cloud Sync accents & actions |
| `powerOrange` | Keep Awake accents & system power actions |
| `upgradeIndigo` | Package & macOS updates |
| `cleanerTeal` | Cleanup actions & selection highlights |
| `statusGreen` (adaptive green) | Active / healthy state |
| `statusAmber` (adaptive ochre / warm amber) | Warnings, test mode, and cooldown badges |
| `alertCoral` (adaptive coral / red) | Errors and destructive actions |
