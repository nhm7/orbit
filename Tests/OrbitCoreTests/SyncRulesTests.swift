import XCTest
@testable import OrbitCore

final class SyncRulesTests: XCTestCase {
    func testExactPatternMatch() {
        XCTAssertTrue(SyncRules.shouldExclude(name: ".DS_Store", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "node_modules", patterns: [".DS_Store", "node_modules"]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "notes.md", patterns: [".DS_Store", "node_modules"]))
    }

    func testWildcardExtensionMatchIsCaseInsensitive() {
        XCTAssertTrue(SyncRules.shouldExclude(name: "Budget.GDOC", patterns: ["*.gdoc", "*.tmp"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "draft.tmp", patterns: [" *.tmp "]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "report.pdf", patterns: ["*.gdoc", "*.tmp"]))
    }

    func testConflictCopyURLPreservesExtensionAndTimestamp() {
        let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13 UTC
        let original = URL(fileURLWithPath: "/tmp/Documents/Report.pdf")
        let conflict = SyncRules.conflictCopyURL(for: original, at: date)
        XCTAssertEqual(conflict.lastPathComponent, "Report (conflict 2023-11-14 22.13).pdf")
        XCTAssertEqual(conflict.deletingLastPathComponent().path, "/tmp/Documents")
    }

    func testConflictCopyURLWithoutExtension() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let original = URL(fileURLWithPath: "/tmp/README")
        let conflict = SyncRules.conflictCopyURL(for: original, at: date)
        XCTAssertEqual(conflict.lastPathComponent, "README (conflict 2023-11-14 22.13)")
    }
}
