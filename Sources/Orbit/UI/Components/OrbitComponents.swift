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
    }
}

struct StatusPill: View {
    let health: ToolHealth

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(health.color)
                .frame(width: 6, height: 6)
            Text(health.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}

struct ToolHeaderView: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 42)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(tool.title)
                        .font(.title2.weight(.semibold))
                    StatusPill(health: store.health(for: tool))
                }
                Text(tool.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("Mode", selection: Binding(
                get: { store.configMode(for: tool) },
                set: { store.setConfigMode($0, for: tool) }
            )) {
                ForEach(ConfigMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Toggle("Enabled", isOn: Binding(
                get: { store.isEnabled(tool) },
                set: { store.setEnabled($0, for: tool) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .help("Enable or disable \(tool.title)")
        }
        .padding(.bottom, 6)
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
            Label("Show in Menu Bar", systemImage: "menubar.rectangle")
                .font(.subheadline.weight(.medium))
            Spacer()
            Toggle("Show in Menu Bar", isOn: Binding(
                get: { store.isShownInMenuBar(tool) },
                set: { store.setShowInMenuBar($0, for: tool) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
    }
}
