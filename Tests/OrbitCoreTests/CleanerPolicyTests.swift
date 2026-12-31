import XCTest
@testable import OrbitCore

final class CleanerPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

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
    }
}
