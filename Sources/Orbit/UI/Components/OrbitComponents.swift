import SwiftUI

struct ToolIconBadge: View {
    let symbolName: String
    let color: Color
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: OrbitTheme.badgeRadius, style: .continuous)
                .fill(color.opacity(0.14))
            Image(systemName: symbolName)
                .font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StatusPill: View {
    let health: ToolHealth

    private var textColor: Color {
        switch health {
        case .warning, .error: return health.color
        default: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            if health.isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(health.color)
                    .frame(width: 6, height: 6)
            }
            Text(health.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .help(health.label)
        .accessibilityElement(children: .combine)
    }
}

struct ToolHeaderView: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID
    var explanation: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    headerIdentity
                    Spacer(minLength: 12)
                    activationToggle.fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    headerIdentity
                    activationToggle
                }
            }

            if let explanation {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 4)
    }

    private var headerIdentity: some View {
        HStack(alignment: .center, spacing: 14) {
            ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 42)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(tool.title)
                        .font(.title2.weight(.semibold))
                        .layoutPriority(1)
                    StatusPill(health: store.health(for: tool))
                }
                Text(tool.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var activationToggle: some View {
        Toggle(tool.activationLabel, isOn: Binding(
            get: { store.isEnabled(tool) },
            set: { store.setEnabled($0, for: tool) }
        ))
        .toggleStyle(.switch)
        .help(store.isEnabled(tool) ? "Turn off \(tool.activationLabel.lowercased())" : "Turn on \(tool.activationLabel.lowercased())")
    }
}

struct OrbitCard<Content: View>: View {
    var fillHeight: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: fillHeight ? .topLeading : .leading)
            .background(
                RoundedRectangle(cornerRadius: OrbitTheme.cardRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OrbitTheme.cardRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

struct MenuBarPinToggle: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID

    private let hintText = "Adds a shortcut to the menu bar. Hiding it does not turn the tool off."

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Label("Show in Orbit menu", systemImage: "menubar.rectangle")
                    .font(.subheadline.weight(.medium))
                Text(hintText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Toggle("Show in Orbit menu", isOn: Binding(
                get: { store.isShownInMenuBar(tool) },
                set: { store.setShowInMenuBar($0, for: tool) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityLabel("Show \(tool.title) in Orbit menu")
            .accessibilityHint(hintText)
        }
    }
}

extension ToolID {
    /// A switch controls the background schedule for these tools, not their manual actions.
    var activationLabel: String {
        switch self {
        case .cloudSync: return "Automatic sync"
        case .power: return "Keep awake"
        case .upgrade: return "Automatic checks"
        case .cleaner: return "Automatic cleanup"
        }
    }
}

@MainActor
enum ToolSummaryFormatter {
    static func cleanerSummary(
        store: OrbitStore,
        fallbackWhenOff: String,
        fallbackWhenEmpty: String = "Nothing old to remove"
    ) -> String {
        let cleaner = store.cleaner
        let rawHealth = store.serviceHealth(for: .cleaner)
        if rawHealth.isBusy { return rawHealth.label }
        let selected = Set(cleaner.availableTargets.filter { store.config.cleaner.isTargetEnabled($0) })
        let clampedMinDays = max(1, store.config.cleaner.minUnusedDays)
        let matchesLastRun = cleaner.lastScannedMinDays == clampedMinDays && cleaner.lastScannedTargets == selected
        let selectedReports = cleaner.reports.filter { store.config.cleaner.isTargetEnabled($0.id) }
        let errorCount = selectedReports.reduce(0) { $0 + $1.errorCount }
        let skippedBusy = selectedReports.contains { $0.skippedBecauseBusy }

        guard matchesLastRun else {
            if cleaner.lastScannedMinDays != nil {
                return "Selection or age filter changed — scan again."
            }
            if cleaner.lastRunWasCancelled {
                return cleaner.lastActionWasClean
                    ? "Cleanup cancelled; some files may have been removed."
                    : "Scan cancelled."
            }
            return store.isEnabled(.cleaner) ? "Scan to check for old files." : fallbackWhenOff
        }

        if cleaner.lastRunWasCancelled {
            return cleaner.lastActionWasClean
                ? "Cleanup cancelled; some files may have been removed."
                : "Scan cancelled."
        }

        if cleaner.lastActionWasClean {
            if cleaner.lastCleanedBytes > 0 {
                let sizeStr = ByteCountFormatter.string(fromByteCount: cleaner.lastCleanedBytes, countStyle: .file)
                let base: String
                switch cleaner.lastCleanedMovedToTrash {
                case true: base = "Moved \(sizeStr) to Trash"
                case false: base = "Cleaned \(sizeStr)"
                case nil: base = "Removed \(sizeStr)"
                }
                if errorCount > 0 {
                    return "\(base) · \(errorCount) error\(errorCount == 1 ? "" : "s")"
                }
                return base
            }
            if errorCount > 0 {
                return "Some files couldn't be removed."
            }
            if skippedBusy {
                return "Skipped — app appears to be running."
            }
            return fallbackWhenEmpty
        }

        let bytes = selectedReports.reduce(Int64(0)) { $0 + $1.remainingBytes }
        if bytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return "\(formatted) ready to clean"
        }
        if errorCount > 0 {
            return "Some items couldn't be scanned."
        }
        if skippedBusy {
            return "Skipped — app appears to be running."
        }
        return cleaner.lastRunAt != nil ? fallbackWhenEmpty : (store.isEnabled(.cleaner) ? rawHealth.label : fallbackWhenOff)
    }
}
