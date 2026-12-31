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

                Spacer(minLength: 12)

                Toggle(tool.activationLabel, isOn: Binding(
                    get: { store.isEnabled(tool) },
                    set: { store.setEnabled($0, for: tool) }
                ))
                .toggleStyle(.switch)
                .help(store.isEnabled(tool) ? "Turn off \(tool.activationLabel.lowercased())" : "Turn on \(tool.activationLabel.lowercased())")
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
}

struct OrbitCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Label("Show in Orbit menu", systemImage: "menubar.rectangle")
                    .font(.subheadline.weight(.medium))
                Text("Adds a shortcut to the menu bar. Hiding it does not turn the tool off.")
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
            .accessibilityLabel("Show \(tool.title) in Orbit Menu Bar")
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
