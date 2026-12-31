import Foundation

public struct ParsedPmset: Equatable {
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

    public static func parse(_ rawOutput: String) -> ParsedPmset {
        var result = ParsedPmset()
        for line in rawOutput.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2 else { continue }
            let key = String(parts[0])
            let value = String(parts[1])
            switch key {
            case "sleep":
                result.sleepMinutes = value == "0" ? "Never" : "\(value)m"
            case "displaysleep":
                result.displaySleepMinutes = value == "0" ? "Never" : "\(value)m"
            case "womp":
                result.wakeOnNetwork = value == "1" ? "On" : "Off"
            case "autorestart":
                result.autoRestartOnPowerLoss = value == "1" ? "On" : "Off"
            default:
                break
            }
        }
        return result
    }
}
