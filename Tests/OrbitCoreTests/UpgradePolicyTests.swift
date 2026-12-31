import XCTest
@testable import OrbitCore

final class UpgradePolicyTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testUnknownPublishDateIsEligibleByDefaultAndWaitingWhenFailClosed() {
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: nil, cooldownHours: 24, now: baseDate),
            .eligible
        )
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: nil, cooldownHours: 24, now: baseDate, failClosedWhenUnknown: true),
            .coolingDown(hoursRemaining: 24)
        )
    }

    func testReleaseOlderThanCooldownIsEligible() {
        let published = baseDate.addingTimeInterval(-25 * 3600)
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: published, cooldownHours: 24, now: baseDate),
            .eligible
        )
    }

    func testReleaseExactlyAtCooldownIsEligible() {
        let published = baseDate.addingTimeInterval(-24 * 3600)
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: published, cooldownHours: 24, now: baseDate),
            .eligible
        )
    }

    func testRecentReleaseStaysInCooldownWithRoundedHours() {
        let published = baseDate.addingTimeInterval(-10.5 * 3600)
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: published, cooldownHours: 24, now: baseDate),
            .coolingDown(hoursRemaining: 14)
        )
    }

    func testSelectSafeVersionSkipsNewAndPrereleaseVersions() {
        let versions: [(version: String, publishedAt: Date)] = [
            ("2.0.0-beta.1", baseDate.addingTimeInterval(-72 * 3600)),
            ("1.3.0a1", baseDate.addingTimeInterval(-72 * 3600)),
            ("1.3.0.dev1", baseDate.addingTimeInterval(-72 * 3600)),
            ("1.3.0", baseDate.addingTimeInterval(-4 * 3600)),
            ("1.2.0", baseDate.addingTimeInterval(-36 * 3600)),
            ("1.1.0", baseDate.addingTimeInterval(-120 * 3600))
        ]
        let chosen = UpgradePolicy.selectSafeVersion(
            datedVersions: versions,
            currentVersion: "1.0.0",
            cooldownHours: 24,
            now: baseDate
        )
        XCTAssertEqual(chosen, "1.2.0")
    }

    func testSelectSafeVersionNeverDowngradesOnBackportPatch() {
        let versions: [(version: String, publishedAt: Date)] = [
            ("1.9.10", baseDate.addingTimeInterval(-36 * 3600)),
            ("2.0.1", baseDate.addingTimeInterval(-2 * 3600)),
            ("2.0.0", baseDate.addingTimeInterval(-120 * 3600))
        ]
        let chosen = UpgradePolicy.selectSafeVersion(
            datedVersions: versions,
            currentVersion: "2.0.0",
            cooldownHours: 24,
            now: baseDate
        )
        XCTAssertNil(chosen)
    }

    func testSelectSafeVersionUsesSemanticComparison() {
        let versions: [(version: String, publishedAt: Date)] = [
            ("1.9.0", baseDate.addingTimeInterval(-30 * 3600)),
            ("1.10.0", baseDate.addingTimeInterval(-48 * 3600))
        ]
        let chosen = UpgradePolicy.selectSafeVersion(
            datedVersions: versions,
            currentVersion: "1.2.0",
            cooldownHours: 24,
            now: baseDate
        )
        XCTAssertEqual(chosen, "1.10.0")
    }
}
