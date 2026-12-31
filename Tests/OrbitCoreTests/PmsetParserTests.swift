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
}
