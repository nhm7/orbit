import XCTest
@testable import OrbitCore

final class SyncRulesTests: XCTestCase {
    func testExactPatternMatch() {
        XCTAssertTrue(SyncRules.shouldExclude(name: ".DS_Store", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "node_modules", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: ".abc.orbit-tmp", patterns: []))
        XCTAssertFalse(SyncRules.shouldExclude(name: "notes.md", patterns: [".DS_Store", "node_modules"]))
    }

    func testWildcardExtensionMatchIsCaseInsensitiveAndIgnoresBareDot() {
        XCTAssertTrue(SyncRules.shouldExclude(name: "Budget.GDOC", patterns: ["*.gdoc", "*.tmp"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "draft.tmp", patterns: [" *.tmp "]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "file.", patterns: ["*. "]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "report.pdf", patterns: ["*.gdoc", "*.tmp"]))
    }

    func testIsConflictCopyMatchesOnlyTimestampedOrbitCopies() {
        XCTAssertTrue(SyncRules.isConflictCopy(name: "Report (conflict 2023-11-14 22.13.20).pdf"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: "Report (conflict 2023-11-14 22.13.20-2).pdf"))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "Notes (conflict resolution).md"))
    }

    func testConflictCopyURLHandlesCollisionsAndDotfiles() {
        let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let tz = TimeZone(secondsFromGMT: 0)!
        let original = URL(fileURLWithPath: "/tmp/Documents/Report.pdf")
        let first = SyncRules.conflictCopyURL(for: original, at: date, timeZone: tz)
        XCTAssertEqual(first.lastPathComponent, "Report (conflict 2023-11-14 22.13.20).pdf")

        let second = SyncRules.conflictCopyURL(
            for: original,
            existingNames: [first.lastPathComponent],
            at: date,
            timeZone: tz
        )
        XCTAssertEqual(second.lastPathComponent, "Report (conflict 2023-11-14 22.13.20-2).pdf")

        let dotfile = URL(fileURLWithPath: "/tmp/.gitignore")
        let dotConflict = SyncRules.conflictCopyURL(for: dotfile, at: date, timeZone: tz)
        XCTAssertEqual(dotConflict.lastPathComponent, ".gitignore (conflict 2023-11-14 22.13.20)")
    }
}
