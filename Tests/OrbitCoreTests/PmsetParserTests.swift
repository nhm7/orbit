import XCTest
@testable import OrbitCore

final class PmsetParserTests: XCTestCase {
    func testParsesTypicalMacMiniOutput() {
        let sample = """
        System-wide power settings:
        Currently in use:
         sleep                0 (sleep prevented by Orbit)
         displaysleep         10
         womp                 1
         autorestart          1
        """
        let parsed = ParsedPmset.parse(sample)
        XCTAssertEqual(parsed.sleepMinutes, "Never")
        XCTAssertEqual(parsed.displaySleepMinutes, "10 min")
        XCTAssertEqual(parsed.wakeOnNetwork, "On")
        XCTAssertEqual(parsed.autoRestartOnPowerLoss, "On")
    }

    func testPrefersACPowerSectionInCustomOutput() {
        let sample = """
        Battery Power:
         sleep                1
         displaysleep         2
         womp                 0
         autorestart          0
        AC Power:
         sleep                0
         displaysleep         10
         womp                 1
         autorestart          1
        """
        let parsed = ParsedPmset.parse(sample)
        XCTAssertEqual(parsed.sleepMinutes, "Never")
        XCTAssertEqual(parsed.displaySleepMinutes, "10 min")
        XCTAssertEqual(parsed.wakeOnNetwork, "On")
        XCTAssertEqual(parsed.autoRestartOnPowerLoss, "On")
    }

    func testHandlesDefaultsForEmptyOutput() {
        let parsed = ParsedPmset.parse("")
        XCTAssertEqual(parsed, ParsedPmset())
    }

    func testDoesNotMislabelBatteryOnlyOutputAsACPower() {
        let sample = """
        Battery Power:
         sleep                2
         displaysleep         5
         womp                 0
         autorestart          0
        """
        XCTAssertEqual(ParsedPmset.parse(sample), ParsedPmset())
    }

    func testStopsACSectionAtFollowingHeaderAndRejectsNegativeValues() {
        let sample = """
        AC Power:
         sleep                -1
         displaysleep         0
         womp                 0
         autorestart          0
        UPS Power:
         sleep                5
         womp                 1
        """
        let parsed = ParsedPmset.parse(sample)
        XCTAssertEqual(parsed.sleepMinutes, "—")
        XCTAssertEqual(parsed.displaySleepMinutes, "Never")
        XCTAssertEqual(parsed.wakeOnNetwork, "Off")
        XCTAssertEqual(parsed.autoRestartOnPowerLoss, "Off")
    }

    func testDiskSleepCRLFAndACSnapshotRestoreArguments() {
        let sample = "Battery Power:\r\n sleep 1\r\nAC Power:\r\n sleep 10\r\n disksleep 15\r\n displaysleep 5\r\n womp 0\r\n autorestart 1\r\n"
        let parsed = ParsedPmset.parse(sample)
        XCTAssertEqual(parsed.diskSleepMinutes, "15 min")
        XCTAssertEqual(parsed.sleepMinutes, "10 min")

        let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = PmsetACSnapshot.parseCustomOutput(sample, capturedAt: capturedAt)
        XCTAssertEqual(
            snapshot?.restoreArguments(),
            ["-c", "sleep", "10", "disksleep", "15", "womp", "0", "autorestart", "1", "displaysleep", "5"]
        )
        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("Currently in use:\n sleep 1\n"))
        XCTAssertNil(PmsetACSnapshot(womp: 2).restoreArguments())
        XCTAssertNil(PmsetACSnapshot(sleep: -5).restoreArguments())
        XCTAssertNil(PmsetACSnapshot(sleep: 999_999).restoreArguments())
        XCTAssertNil(PmsetACSnapshot().restoreArguments())

        let unwrapped = try? XCTUnwrap(snapshot)
        let encoded = unwrapped.flatMap { try? JSONEncoder().encode($0) }
        let decoded = encoded.flatMap { try? JSONDecoder().decode(PmsetACSnapshot.self, from: $0) }
        XCTAssertEqual(decoded, unwrapped)
    }

    func testIgnoresIndentedColonLinesAndHandlesPartialSnapshotsAndBounds() {
        let sample = """
        AC Power:
         sleep                0
         note: ignored
         displaysleep         10
         womp                 1
         autorestart          1
        UPS Power:
         sleep                5
        """
        let parsed = ParsedPmset.parse(sample)
        XCTAssertEqual(parsed.sleepMinutes, "Never")
        XCTAssertEqual(parsed.displaySleepMinutes, "10 min")
        XCTAssertEqual(parsed.wakeOnNetwork, "On")
        XCTAssertEqual(parsed.autoRestartOnPowerLoss, "On")

        let partial = PmsetACSnapshot.parseCustomOutput("AC Power:\n sleep 0\n displaysleep 15\n")
        XCTAssertEqual(partial?.restoreArguments(), ["-c", "sleep", "0", "displaysleep", "15"])
        XCTAssertEqual(ParsedPmset.parse("sleep 525601\ndisplaysleep 525600").sleepMinutes, "—")
        XCTAssertEqual(ParsedPmset.parse("sleep 525601\ndisplaysleep 525600").displaySleepMinutes, "525600 min")
    }

    func testStrictDigitsUPSAndSnapshotValidation() {
        XCTAssertEqual(ParsedPmset.parse("UPS Power:\n sleep 5\n womp 1\n"), ParsedPmset())
        XCTAssertEqual(ParsedPmset.parse("AC Power:\n sleep +10\n disksleep -0\n displaysleep 0\n").sleepMinutes, "—")
        XCTAssertEqual(ParsedPmset.parse("AC Power:\n sleep +10\n disksleep -0\n displaysleep 0\n").diskSleepMinutes, "—")
        XCTAssertEqual(ParsedPmset.parse("AC Power:\n sleep 0\n disksleep 0\n displaysleep 0\n").diskSleepMinutes, "Never")
        XCTAssertEqual(ParsedPmset.parse("AC Power:\n sleep 0\n disksleep 0\n displaysleep 0\n").displaySleepMinutes, "Never")

        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("AC Power:\n sleep +10\n"))
        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("AC Power:\n womp 2\n autorestart yes\n"))
        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("AC Power:\n sleep 525601\n"))
        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("AC Power:\n"))
        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("UPS Power:\n sleep 5\n"))
        XCTAssertNil(PmsetACSnapshot(disksleep: -1).restoreArguments())
        XCTAssertNil(PmsetACSnapshot(displaysleep: 525_601).restoreArguments())
        XCTAssertNil(PmsetACSnapshot(autorestart: 2).restoreArguments())
    }

    func testAlwaysOnArgumentsBatteryBoundaryAndNonASCIIDigits() {
        let full = PmsetACSnapshot(sleep: 10, disksleep: 10, womp: 0, autorestart: 0, displaysleep: 5)
        XCTAssertEqual(
            full.alwaysOnArguments(),
            ["-c", "sleep", "0", "disksleep", "0", "womp", "1", "autorestart", "1", "displaysleep", "10"]
        )

        let partial = PmsetACSnapshot(sleep: 15, displaysleep: 30)
        XCTAssertEqual(
            partial.alwaysOnArguments(),
            ["-c", "sleep", "0", "displaysleep", "10"]
        )

        XCTAssertEqual(PmsetACSnapshot().alwaysOnArguments(), ["-c"])

        let acThenBattery = """
        AC Power:
         sleep                0
         displaysleep         10
        Battery Power:
         sleep                1
         womp                 0
         autorestart          0
        """
        let parsed = ParsedPmset.parse(acThenBattery)
        XCTAssertEqual(parsed.sleepMinutes, "Never")
        XCTAssertEqual(parsed.displaySleepMinutes, "10 min")
        XCTAssertEqual(parsed.wakeOnNetwork, "—")
        XCTAssertEqual(parsed.autoRestartOnPowerLoss, "—")

        XCTAssertEqual(ParsedPmset.parse("AC Power:\n sleep ١٠\n displaysleep ١٥\n"), ParsedPmset())
        XCTAssertNil(PmsetACSnapshot.parseCustomOutput("AC Power:\n sleep ١٠\n"))
        XCTAssertEqual(ParsedPmset.parse("sleep 5\n", requireACSection: false).sleepMinutes, "5 min")
        XCTAssertEqual(ParsedPmset.parse("sleep 5\n", requireACSection: true), ParsedPmset())
        XCTAssertEqual(ParsedPmset.parse(acThenBattery, requireACSection: true).sleepMinutes, "Never")
    }
}
