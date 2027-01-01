import XCTest
@testable import OrbitCore

final class CleanerPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testUnsupportedLegacyTargetsCannotBeCleaned() {
        for id in ["uv", "npm", "homebrew", "pip", "pnpm", "xcodeDerivedData", "unknown"] {
            XCTAssertFalse(CleanerPolicy.supportsDirectCleanup(targetID: id), id)
            XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: id, name: "old.crate", isSymbolicLink: false), id)
        }
        XCTAssertTrue(CleanerPolicy.supportsDirectCleanup(targetID: "cargo"))
        XCTAssertTrue(CleanerPolicy.supportsDirectCleanup(targetID: "claudeCode"))
    }

    func testOnlyCrateArchivesAreEligibleForCargoAndLinksAreNeverEligible() {
        XCTAssertTrue(CleanerPolicy.isAllowedFile(targetID: "cargo", name: "crate-1.0.crate", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "cargo", name: "README", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "cargo", name: "crate-1.0.crate", isSymbolicLink: true))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "debug.log", isSymbolicLink: true))
        XCTAssertTrue(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "debug.log", isSymbolicLink: false))
    }

    func testFileOlderThanRetentionIsEligible() {
        let old = now.addingTimeInterval(-15 * 86_400)
        XCTAssertTrue(CleanerPolicy.isEligibleForCleanup(lastUsed: old, minUnusedDays: 14, now: now))
    }

    func testRecentFileIsPreserved() {
        let recent = now.addingTimeInterval(-2 * 86_400)
        XCTAssertFalse(CleanerPolicy.isEligibleForCleanup(lastUsed: recent, minUnusedDays: 14, now: now))
    }

    func testBoundaryRetentionRespectsMinimumOneDay() {
        let twelveHoursAgo = now.addingTimeInterval(-12 * 3600)
        XCTAssertFalse(CleanerPolicy.isEligibleForCleanup(lastUsed: twelveHoursAgo, minUnusedDays: 0, now: now))
        XCTAssertFalse(CleanerPolicy.isEligibleForCleanup(lastUsed: twelveHoursAgo, minUnusedDays: -5, now: now))
    }

    func testExactCutoffAndFutureDateArePreserved() {
        let exactCutoff = now.addingTimeInterval(-14 * 86_400)
        XCTAssertFalse(CleanerPolicy.isEligibleForCleanup(lastUsed: exactCutoff, minUnusedDays: 14, now: now))
        let future = now.addingTimeInterval(3600)
        XCTAssertFalse(CleanerPolicy.isEligibleForCleanup(lastUsed: future, minUnusedDays: 1, now: now))
    }

    func testCargoCrateArchiveFilter() {
        XCTAssertTrue(CleanerPolicy.isCargoCrateArchive(name: "serde-1.0.200.crate"))
        XCTAssertTrue(CleanerPolicy.isCargoCrateArchive(name: "TOKIO.CRATE"))
        XCTAssertFalse(CleanerPolicy.isCargoCrateArchive(name: "index.db"))
        XCTAssertFalse(CleanerPolicy.isCargoCrateArchive(name: ".cache"))
    }

    func testIsContainedPathRejectsSiblingPrefixAndTraversal() {
        let root = URL(fileURLWithPath: "/tmp/orbit-cache-root", isDirectory: true)
        XCTAssertTrue(CleanerPolicy.isContainedPath(root: root, candidate: root.appendingPathComponent("sub/item")))
        XCTAssertFalse(CleanerPolicy.isContainedPath(root: root, candidate: URL(fileURLWithPath: "/tmp/orbit-cache-root-evil/item")))
        XCTAssertFalse(CleanerPolicy.isContainedPath(root: root, candidate: root))
        XCTAssertTrue(CleanerPolicy.isAllowedFile(targetID: "cargo", name: "crate-1.0.CRATE", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "cargo", name: ".crate", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: ".", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "..", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "a/b", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "bad\nname", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "bad\u{7F}name", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isAllowedFile(targetID: "claudeCode", name: "bad\u{85}name", isSymbolicLink: false))
        XCTAssertFalse(CleanerPolicy.isContainedPath(root: URL(fileURLWithPath: "/", isDirectory: true), candidate: URL(fileURLWithPath: "/", isDirectory: true)))
    }

    func testIsContainedPathWithRealSymlinksAndCrateBoundary() throws {
        XCTAssertTrue(CleanerPolicy.isCargoCrateArchive(name: "a.crate"))
        XCTAssertFalse(CleanerPolicy.isCargoCrateArchive(name: ""))
        XCTAssertFalse(CleanerPolicy.isCargoCrateArchive(name: ".crate"))

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-cleaner-test-\(UUID().uuidString)", isDirectory: true)
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-cleaner-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempRoot)
            try? FileManager.default.removeItem(at: outsideDir)
        }
        let secret = outsideDir.appendingPathComponent("secret.txt")
        try Data("x".utf8).write(to: secret)
        let escapingLink = tempRoot.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(at: escapingLink, withDestinationURL: secret)
        XCTAssertFalse(CleanerPolicy.isContainedPath(root: tempRoot, candidate: escapingLink))
    }
}
