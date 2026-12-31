import XCTest
@testable import OrbitCore

final class SyncRulesTests: XCTestCase {
    func testExactPatternMatch() {
        XCTAssertTrue(SyncRules.shouldExclude(name: ".DS_Store", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "node_modules", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: ".abc.orbit-tmp", patterns: []))
        XCTAssertFalse(SyncRules.shouldExclude(name: "notes.md", patterns: [".DS_Store", "node_modules"]))
    }

    func testWildcardExtensionMatchIsCaseInsensitive() {
        XCTAssertTrue(SyncRules.shouldExclude(name: "Budget.GDOC", patterns: ["*.gdoc", "*.tmp"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "draft.tmp", patterns: [" *.tmp "]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "report.pdf", patterns: ["*.gdoc", "*.tmp"]))
    }

    func testDriveNamesCannotEscapeTheirFolder() {
        for name in ["", ".", "..", "../outside", "a/b", "a\0b"] {
            XCTAssertFalse(SyncRules.isSafePathComponent(name))
        }
        XCTAssertTrue(SyncRules.isSafePathComponent("Quarterly report.pdf"))
    }

    func testConflictCopyURLPreservesExtensionAndTimestamp() {
        let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let original = URL(fileURLWithPath: "/tmp/Documents/Report.pdf")
        let conflict = SyncRules.conflictCopyURL(for: original, at: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(conflict.lastPathComponent, "Report (conflict 2023-11-14 22.13.20).pdf")
        XCTAssertEqual(conflict.deletingLastPathComponent().path, "/tmp/Documents")
        XCTAssertTrue(SyncRules.isConflictCopy(name: conflict.lastPathComponent))
    }

    func testConflictCopyURLWithoutExtension() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let original = URL(fileURLWithPath: "/tmp/README")
        let conflict = SyncRules.conflictCopyURL(for: original, at: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(conflict.lastPathComponent, "README (conflict 2023-11-14 22.13.20)")
    }

    func testAreFoldersSafeToSyncRejectsIdenticalAndNestedPaths() {
        XCTAssertFalse(SyncRules.areFoldersSafeToSync(first: "/tmp/Sync", second: "/tmp/Sync"))
        XCTAssertFalse(SyncRules.areFoldersSafeToSync(first: "/tmp/Sync", second: "/tmp/Sync/Sub"))
        XCTAssertFalse(SyncRules.areFoldersSafeToSync(first: "/tmp/Sync/Sub", second: "/tmp/Sync"))
        XCTAssertTrue(SyncRules.areFoldersSafeToSync(first: "/tmp/GoogleDrive", second: "/tmp/iCloudDrive"))
    }
}
