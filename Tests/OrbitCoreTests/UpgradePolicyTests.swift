import XCTest
@testable import OrbitCore

final class UpgradePolicyTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testUnknownPublishDateIsEligible() {
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: nil, cooldownHours: 24, now: baseDate),
            .eligible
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

    func testSelectSafeVersionReturnsNilWhenOnlyCurrentVersionIsOldEnough() {
        let versions: [(version: String, publishedAt: Date)] = [
            ("1.1.0", baseDate.addingTimeInterval(-6 * 3600)),
            ("1.0.0", baseDate.addingTimeInterval(-72 * 3600))
        ]
        let chosen = UpgradePolicy.selectSafeVersion(
            datedVersions: versions,
            currentVersion: "1.0.0",
            cooldownHours: 24,
            now: baseDate
        )
        XCTAssertNil(chosen)
    }
}
