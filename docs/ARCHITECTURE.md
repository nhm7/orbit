# Architecture

Orbit is structured around minimal runtime overhead, strict separation of pure logic from macOS UI/frameworks, and Apple Human Interface Guidelines compliance.

## Module Layout

```text
Package.swift
├── Sources/
│   ├── OrbitCore/                  # Pure Foundation library (zero UI dependencies)
│   │   ├── CleanerPolicy.swift     # Retention cutoff rules
│   │   ├── PmsetParser.swift       # macOS `pmset -g` parser
│   │   ├── SyncRules.swift         # Exclusion globs & conflict-copy naming
│   │   └── UpgradePolicy.swift     # Security cooldown & safe-version selection
│   └── Orbit/                      # Native macOS SwiftUI + AppKit app
│       ├── OrbitApp.swift          # Window + MenuBarExtra entry point
│       ├── Core/                   # Store, logger, config persistence, scheduler, ProcessRunner
│       ├── Tools/                  # CloudSync, Power, Upgrade, Cleaner services
│       ├── UI/                     # Reusable HIG components & SwiftUI views
│       └── Resources/              # Assets.xcassets (AppIcon)
└── Tests/
    └── OrbitCoreTests/             # XCTest unit tests for OrbitCore
```

## Runtime Flow

```mermaid
flowchart LR
    UI["SwiftUI Window & MenuBarExtra"] --> Store["OrbitStore (@MainActor)"]
    Store --> Config["ConfigStore (config.json)"]
    Store --> Sync["CloudSyncService (FSEvents)"]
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
- **No busy polling** — Cloud Sync listens via macOS `FSEvents` with debounce coalescing, plus an optional low-frequency safety sweep.
- **Coalesced wakeups** — `NSBackgroundActivityScheduler` sets a 25% tolerance window and `.background` QoS so macOS schedules work alongside other system maintenance.
- **Native IOKit assertions** — Keep Awake uses `IOPMAssertionCreateWithName` directly instead of spawning child `caffeinate` processes, and releases assertions cleanly on quit.
- **AC Power Awareness** — Heavy scheduled tasks (upgrades and cache cleanup) can automatically skip when a MacBook is on battery power while running continuously on desktop Macs (Mac mini, Studio, iMac).

## Apple HIG Design Tokens

Color restraint keeps the interface calm in both Light and Dark Mode:

| Token | Role |
| :--- | :--- |
| `orbitAccent` (Blue) | Primary brand & info status |
| `syncBlue` | Cloud Sync accents & actions |
| `powerAmber` | Keep Awake mode & cooldown badges |
| `upgradeIndigo` | Package & macOS updates |
| `cleanerMint` | Active/healthy state & cleanup actions |
| `alertCoral` | Errors and destructive actions |
