import Foundation

public struct ParsedPmset: Equatable, Sendable {
    public var sleepMinutes: String = "—"
    public var displaySleepMinutes: String = "—"
    public var wakeOnNetwork: String = "—"
    public var autoRestartOnPowerLoss: String = "—"

    public init(
        sleepMinutes: String = "—",
        displaySleepMinutes: String = "—",
        wakeOnNetwork: String = "—",
        autoRestartOnPowerLoss: String = "—"
    ) {
        self.sleepMinutes = sleepMinutes
        self.displaySleepMinutes = displaySleepMinutes
        self.wakeOnNetwork = wakeOnNetwork
        self.autoRestartOnPowerLoss = autoRestartOnPowerLoss
    }

    /// Parses either `pmset -g` or `pmset -g custom` (prefers AC Power section when present).
    public static func parse(_ rawOutput: String) -> ParsedPmset {
        let lines = rawOutput.split(separator: "\n").map(String.init)
        var relevantLines: [String] = []

        let loweredLines = lines.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        if let acIndex = loweredLines.firstIndex(where: { $0.hasPrefix("ac power:") }) {
            for line in lines[(acIndex + 1)...] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasSuffix(":") { break }
                relevantLines.append(trimmed)
            }
        } else if loweredLines.contains(where: { $0.hasPrefix("battery power:") || $0.hasPrefix("ups power:") }) {
            // Do not mislabel Battery/UPS values as AC Power settings.
            return ParsedPmset()
        } else {
            relevantLines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        }

        var result = ParsedPmset()
        for trimmed in relevantLines {
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2 else { continue }
            let key = String(parts[0])
            let value = String(parts[1])
            switch key {
            case "sleep":
                if let mins = Int(value), mins >= 0 {
                    result.sleepMinutes = mins == 0 ? "Never" : "\(mins) min"
                }
            case "displaysleep":
                if let mins = Int(value), mins >= 0 {
                    result.displaySleepMinutes = mins == 0 ? "Never" : "\(mins) min"
                }
            case "womp":
                if value == "1" || value == "0" {
                    result.wakeOnNetwork = value == "1" ? "On" : "Off"
                }
            case "autorestart":
                if value == "1" || value == "0" {
                    result.autoRestartOnPowerLoss = value == "1" ? "On" : "Off"
                }
            default:
                break
            }
        }
        return result
    }
}
