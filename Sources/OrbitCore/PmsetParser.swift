import Foundation

public struct ParsedPmset: Equatable, Sendable {
    public var sleepMinutes: String = "—"
    public var diskSleepMinutes: String = "—"
    public var displaySleepMinutes: String = "—"
    public var wakeOnNetwork: String = "—"
    public var autoRestartOnPowerLoss: String = "—"

    public init(
        sleepMinutes: String = "—",
        diskSleepMinutes: String = "—",
        displaySleepMinutes: String = "—",
        wakeOnNetwork: String = "—",
        autoRestartOnPowerLoss: String = "—"
    ) {
        self.sleepMinutes = sleepMinutes
        self.diskSleepMinutes = diskSleepMinutes
        self.displaySleepMinutes = displaySleepMinutes
        self.wakeOnNetwork = wakeOnNetwork
        self.autoRestartOnPowerLoss = autoRestartOnPowerLoss
    }

    static let maxReasonableMinutes = 525_600 // 1 year

    fileprivate static func parseNonNegativeMinutes(_ value: String) -> Int? {
        guard !value.isEmpty,
              value.allSatisfy({ $0.isASCII && $0.isNumber }),
              let mins = Int(value),
              mins >= 0,
              mins <= maxReasonableMinutes else {
            return nil
        }
        return mins
    }

    fileprivate static func extractACSectionLines(from lines: [String]) -> [String]? {
        let loweredLines = lines.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let acIndex = loweredLines.firstIndex(where: { $0 == "ac power:" }) else {
            return nil
        }
        var section: [String] = []
        for line in lines[(acIndex + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isIndented = line.first?.isWhitespace == true
            if !isIndented && trimmed.hasSuffix(":") { break }
            section.append(trimmed)
        }
        return section
    }

    /// Parses either `pmset -g` or `pmset -g custom` (prefers AC Power section when present).
    /// Pass `requireACSection: true` for `pmset -g custom` so headerless output never displays non-AC values.
    public static func parse(_ rawOutput: String, requireACSection: Bool = false) -> ParsedPmset {
        let lines = rawOutput.split(whereSeparator: { $0.isNewline }).map(String.init)
        let relevantLines: [String]

        if let acLines = extractACSectionLines(from: lines) {
            relevantLines = acLines
        } else if requireACSection || lines.contains(where: {
            let lower = $0.trimmingCharacters(in: .whitespaces).lowercased()
            return lower == "battery power:" || lower == "ups power:"
        }) {
            // Do not mislabel Battery/UPS or headerless values as AC Power settings.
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
                if let mins = parseNonNegativeMinutes(value) {
                    result.sleepMinutes = mins == 0 ? "Never" : "\(mins) min"
                }
            case "disksleep":
                if let mins = parseNonNegativeMinutes(value) {
                    result.diskSleepMinutes = mins == 0 ? "Never" : "\(mins) min"
                }
            case "displaysleep":
                if let mins = parseNonNegativeMinutes(value) {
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

/// Persisted snapshot of AC Power `pmset -g custom` integer settings saved before 24×7 Mode runs.
public struct PmsetACSnapshot: Codable, Equatable, Sendable {
    public var sleep: Int?
    public var disksleep: Int?
    public var womp: Int?
    public var autorestart: Int?
    public var displaysleep: Int?
    public var capturedAt: Date

    public init(
        sleep: Int? = nil,
        disksleep: Int? = nil,
        womp: Int? = nil,
        autorestart: Int? = nil,
        displaysleep: Int? = nil,
        capturedAt: Date = Date()
    ) {
        self.sleep = sleep
        self.disksleep = disksleep
        self.womp = womp
        self.autorestart = autorestart
        self.displaysleep = displaysleep
        self.capturedAt = capturedAt
    }

    /// Strictly parses only the `AC Power:` section of `pmset -g custom`.
    /// Never falls back to `pmset -g` so Battery Power values are never backed up as AC settings.
    public static func parseCustomOutput(_ rawOutput: String, capturedAt: Date = Date()) -> PmsetACSnapshot? {
        let lines = rawOutput.split(whereSeparator: { $0.isNewline }).map(String.init)
        guard let acLines = ParsedPmset.extractACSectionLines(from: lines) else {
            return nil
        }

        var snapshot = PmsetACSnapshot(capturedAt: capturedAt)
        var foundAny = false
        for trimmed in acLines {
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2 else { continue }
            let key = String(parts[0])
            let value = String(parts[1])
            switch key {
            case "sleep":
                if let mins = ParsedPmset.parseNonNegativeMinutes(value) { snapshot.sleep = mins; foundAny = true }
            case "disksleep":
                if let mins = ParsedPmset.parseNonNegativeMinutes(value) { snapshot.disksleep = mins; foundAny = true }
            case "displaysleep":
                if let mins = ParsedPmset.parseNonNegativeMinutes(value) { snapshot.displaysleep = mins; foundAny = true }
            case "womp":
                if value == "0" || value == "1" { snapshot.womp = Int(value); foundAny = true }
            case "autorestart":
                if value == "0" || value == "1" { snapshot.autorestart = Int(value); foundAny = true }
            default:
                break
            }
        }
        return foundAny ? snapshot : nil
    }

    /// Builds validated `/usr/bin/pmset` arguments strictly from bounded non-negative integer fields.
    public func restoreArguments() -> [String]? {
        var args = ["-c"]
        if let sleep {
            guard sleep >= 0 && sleep <= ParsedPmset.maxReasonableMinutes else { return nil }
            args.append(contentsOf: ["sleep", String(sleep)])
        }
        if let disksleep {
            guard disksleep >= 0 && disksleep <= ParsedPmset.maxReasonableMinutes else { return nil }
            args.append(contentsOf: ["disksleep", String(disksleep)])
        }
        if let womp {
            guard womp == 0 || womp == 1 else { return nil }
            args.append(contentsOf: ["womp", String(womp)])
        }
        if let autorestart {
            guard autorestart == 0 || autorestart == 1 else { return nil }
            args.append(contentsOf: ["autorestart", String(autorestart)])
        }
        if let displaysleep {
            guard displaysleep >= 0 && displaysleep <= ParsedPmset.maxReasonableMinutes else { return nil }
            args.append(contentsOf: ["displaysleep", String(displaysleep)])
        }
        return args.count > 1 ? args : nil
    }

    /// Builds `pmset -c` arguments for 24×7 Mode scoped strictly to keys present in this snapshot
    /// so restoring later leaves no omitted power key permanently modified.
    public func alwaysOnArguments() -> [String] {
        var args = ["-c"]
        if sleep != nil { args.append(contentsOf: ["sleep", "0"]) }
        if disksleep != nil { args.append(contentsOf: ["disksleep", "0"]) }
        if womp != nil { args.append(contentsOf: ["womp", "1"]) }
        if autorestart != nil { args.append(contentsOf: ["autorestart", "1"]) }
        if displaysleep != nil { args.append(contentsOf: ["displaysleep", "10"]) }
        return args
    }
}
