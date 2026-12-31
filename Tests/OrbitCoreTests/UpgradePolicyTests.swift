import XCTest
@testable import OrbitCore

final class UpgradePolicyTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testAutomaticInstallsRequireAPinnableSourceAndTarget() {
        XCTAssertTrue(UpgradePolicy.canInstallAutomatically(sourceID: "npmGlobal", targetVersion: "1.2.3"))
        XCTAssertTrue(UpgradePolicy.canInstallAutomatically(sourceID: "uvTools", targetVersion: "1.2.3"))
        for source in ["homebrew", "homebrewCask", "claudeCode", "macOS", "unknown"] {
            XCTAssertFalse(UpgradePolicy.canInstallAutomatically(sourceID: source, targetVersion: "1.2.3"), source)
        }
        XCTAssertFalse(UpgradePolicy.canInstallAutomatically(sourceID: "npmGlobal", targetVersion: nil))
        XCTAssertFalse(UpgradePolicy.canInstallAutomatically(sourceID: "uvTools", targetVersion: ""))
    }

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

    func testSafeVersionDoesNotExceedRegistryLatest() {
        let releases = ["1.5.0", "2.0.0"].map { (version: $0, publishedAt: baseDate.addingTimeInterval(-172_800)) }
        XCTAssertEqual(UpgradePolicy.selectSafeVersion(datedVersions: releases, currentVersion: "1.0.0", cooldownHours: 24, latestVersion: "1.5.0", now: baseDate), "1.5.0")
    }

    func testInstallRespectsCurrentSourceSelection() {
        XCTAssertFalse(UpgradePolicy.shouldInstall(sourceID: "npmGlobal", enabledSourceIDs: [], automatic: false, targetVersion: "1.2.3"))
        XCTAssertTrue(UpgradePolicy.shouldInstall(sourceID: "npmGlobal", enabledSourceIDs: ["npmGlobal"], automatic: true, targetVersion: "1.2.3"))
        XCTAssertFalse(UpgradePolicy.shouldInstall(sourceID: "homebrew", enabledSourceIDs: ["homebrew"], automatic: true, targetVersion: "1.2.3"))
    }

    func testPrereleaseVsFinalAndBuildMetadata() {
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3a1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("2.0.0-rc.1"))
        XCTAssertFalse(UpgradePolicy.isPrerelease("1.2.3+build.42"))
        XCTAssertFalse(UpgradePolicy.isPrerelease("1.2.3.post1"))
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a1", "1.2.3"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("v1.10.0", "1.9.0"), 1)
    }

    func testFormatWaitDuration() {
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 0), "No wait")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 24), "24 hours")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 48), "2 days")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 72), "3 days")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 168), "1 week")
    }

    func testParseUvToolLine() {
        XCTAssertNil(UpgradePolicy.parseUvToolLine("No tools installed"))
        XCTAssertNil(UpgradePolicy.parseUvToolLine("warning: something"))
        XCTAssertNil(UpgradePolicy.parseUvToolLine("- ruff"))
        let parsed = UpgradePolicy.parseUvToolLine("httpie[socks] v3.2.4")
        XCTAssertEqual(parsed?.name, "httpie")
        XCTAssertEqual(parsed?.version, "3.2.4")
    }

    func testParseMacOSUpdateLabel() {
        let output = """
        Software Update Tool
        Finding available software
        * Label: macOS Tahoe 26.2-25C56
        \tTitle: macOS Tahoe 26.2
        """
        XCTAssertEqual(UpgradePolicy.parseMacOSUpdateLabel(from: output), "macOS Tahoe 26.2-25C56")
        XCTAssertNil(UpgradePolicy.parseMacOSUpdateLabel(from: "No new software available."))
    }
}
