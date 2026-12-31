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
        XCTAssertEqual(parsed.displaySleepMinutes, "10m")
        XCTAssertEqual(parsed.wakeOnNetwork, "On")
        XCTAssertEqual(parsed.autoRestartOnPowerLoss, "On")
    }

    func testHandlesDefaultsForEmptyOutput() {
        let parsed = ParsedPmset.parse("")
        XCTAssertEqual(parsed, ParsedPmset())
    }
}
