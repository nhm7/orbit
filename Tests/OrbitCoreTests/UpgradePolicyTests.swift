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
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3.a1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3.b2"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3.rc1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3c1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3pre1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3preview1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0a1.post1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0-alpha.post1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("2.0.0-rc.1"))
        XCTAssertFalse(UpgradePolicy.isPrerelease("1.2.3+build.42"))
        XCTAssertFalse(UpgradePolicy.isPrerelease("1.2.3.post1"))
        XCTAssertFalse(UpgradePolicy.isPrerelease("1.2.3-post1"))
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a1", "1.2.3a2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2", "1.2.3b1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3b1", "1.2.3rc1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3rc1", "1.2.3"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3", "1.2.3.post1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3.post1", "1.2.3.post2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-rc.1", "1.2.3-rc.2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1!1.0.0", "2.0.0"), 1)
        XCTAssertEqual(UpgradePolicy.compareVersions("v1.10.0", "1.9.0"), 1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3+build.42", "1.2.3"), 0)
    }

    func testFormatWaitDuration() {
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 0), "No wait")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: -4), "No wait")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 1), "1 hour")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 24), "24 hours")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 25), "25 hours")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 48), "2 days")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 72), "3 days")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 168), "1 week")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 336), "2 weeks")
    }

    func testSafePackageSpecAndVersion() {
        XCTAssertTrue(UpgradePolicy.isSafePackageSpec("@anthropic-ai/claude-code"))
        XCTAssertTrue(UpgradePolicy.isSafePackageSpec("httpie[socks,dev]"))
        XCTAssertTrue(UpgradePolicy.isSafePackageSpec("python@3.13"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("--help"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg;rm -rf /"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec(""))

        XCTAssertTrue(UpgradePolicy.isSafeVersion("1!2.3.4.post1+build"))
        XCTAssertFalse(UpgradePolicy.isSafeVersion("--version"))
        XCTAssertFalse(UpgradePolicy.isSafeVersion("1.0.0 && echo hi"))
    }

    func testParseUvToolLineAndEntryPreserveExtras() {
        XCTAssertNil(UpgradePolicy.parseUvToolLine("No tools installed"))
        XCTAssertNil(UpgradePolicy.parseUvToolLine("warning: something"))
        XCTAssertNil(UpgradePolicy.parseUvToolLine("- ruff"))
        let parsed = UpgradePolicy.parseUvToolLine("httpie[socks] v3.2.4")
        XCTAssertEqual(parsed?.name, "httpie")
        XCTAssertEqual(parsed?.version, "3.2.4")
        let entry = UpgradePolicy.parseUvToolEntry("httpie[socks] v3.2.4")
        XCTAssertEqual(entry?.name, "httpie")
        XCTAssertEqual(entry?.spec, "httpie[socks]")
        XCTAssertEqual(entry?.version, "3.2.4")
    }

    func testParseMacOSUpdateLabelPrefersOSUpdateAndPreservesContent() {
        let output = """
        Software Update Tool
        Finding available software
        * Label: Command Line Tools for Xcode-26.2
        \tTitle: Command Line Tools for Xcode
        * Label: macOS Tahoe 26.2-25C56
        \tTitle: macOS Tahoe 26.2
        """
        XCTAssertEqual(
            UpgradePolicy.parseMacOSUpdateLabels(from: output),
            ["Command Line Tools for Xcode-26.2", "macOS Tahoe 26.2-25C56"]
        )
        XCTAssertEqual(UpgradePolicy.parseMacOSUpdateLabel(from: output), "macOS Tahoe 26.2-25C56")
        XCTAssertNil(UpgradePolicy.parseMacOSUpdateLabel(from: "No new software available."))
    }

    func testEdgeCasesForCooldownPrereleasesRevisionsSafetyAndUv() {
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: nil, cooldownHours: 0, now: baseDate, failClosedWhenUnknown: true),
            .eligible
        )
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0.rc.1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0.alpha.2"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0.beta.1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0rc.1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.0.0-nightly.1"))
        XCTAssertFalse(UpgradePolicy.isPrerelease("1.2.3post1"))
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3", "1.2.3post1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3_1", "1.2.3_2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3,100", "1.2.3,200"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-nightly.1", "1.2.3-nightly.2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-nightly.1", "1.2.3-rc.1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2.dev1", "1.2.3a1.dev2"), 1)

        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg\n"))
        XCTAssertFalse(UpgradePolicy.isSafeVersion("1.2.3\n"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("../evil"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("@a/../b"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("."))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("@"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("a//b"))

        XCTAssertNil(UpgradePolicy.parseUvToolEntry("error: 500 Internal Server Error"))
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("note: 2 skipped"))
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("foo v1.0.0 (from file:///tmp/foo)"))
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("foo v1.0.0 (editable)"))
        XCTAssertEqual(UpgradePolicy.parseUvToolEntry("warning-tool v1.0.0")?.name, "warning-tool")
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("pkg vv1.2.3"))
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("Installed 2"))
        XCTAssertEqual(UpgradePolicy.parseMacOSUpdateLabels(from: "* Label: macOS Tahoe 26.3\r\n"), ["macOS Tahoe 26.3"])

        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2.dev1", "1.2.3a2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2", "1.2.3a2.dev1"), 1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2.dev1", "1.2.3a2.dev2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2", "1.2.2"), 1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a2.dev1", "1.2.2"), 1)

        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg[]"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg[../a]"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg[[a]"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg]"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg[a]extra"))

        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"),
            .npm
        )
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/opt/homebrew/Caskroom/claude-code/2.1.0/claude"),
            .homebrewCask
        )
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/Users/alice/.local/share/claude/versions/2.1.0"),
            .native
        )
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/usr/local/bin/claude"),
            .unknown
        )
        XCTAssertEqual(UpgradePolicy.parseClaudeVersion(from: "2.1.12 (Claude Code)"), "2.1.12")
        XCTAssertEqual(UpgradePolicy.parseClaudeVersion(from: "v2.1.12-beta.1"), "2.1.12-beta.1")
        XCTAssertNil(UpgradePolicy.parseClaudeVersion(from: "Claude Code"))
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/Users/alice/.local/bin/claude"),
            .native
        )

        // Non-dotted PEP 440 dev prereleases must be classified as prereleases and sort before final releases.
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3dev1"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3dev"))
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3dev1.post1"))
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3dev1", "1.2.3"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3dev1", "1.2.3dev2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3dev1", "1.2.3a1"), -1)
        let safeWithDev = UpgradePolicy.selectSafeVersion(
            datedVersions: [
                ("1.2.3dev1", baseDate.addingTimeInterval(-72 * 3600)),
                ("1.2.0", baseDate.addingTimeInterval(-72 * 3600))
            ],
            currentVersion: "1.0.0",
            cooldownHours: 24,
            now: baseDate
        )
        XCTAssertEqual(safeWithDev, "1.2.0")

        // Future publish timestamps stay in cooldown conservatively.
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: baseDate.addingTimeInterval(3600), cooldownHours: 24, now: baseDate),
            .coolingDown(hoursRemaining: 25)
        )
        // Very large numeric segments do not crash.
        XCTAssertEqual(UpgradePolicy.compareVersions("1.99999999999999999999999.0", "1.0.0"), 0)

        // PEP 440 .postN.devM sorts after final and before .postN while staying a prerelease.
        XCTAssertTrue(UpgradePolicy.isPrerelease("1.2.3.post1.dev1"))
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3.post1.dev1", "1.2.3"), 1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3.post1.dev1", "1.2.3.post1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3.post1.dev1", "1.2.3.post1.dev2"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3.post1.dev1", "1.2.3.post2"), -1)

        // Anchored prerelease tag regex avoids matching single letters inside words like backport/arm64/core.
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-backport.1", "1.2.3-alpha.1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-arm64", "1.2.3-beta.1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-core.1", "1.2.3-rc.1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a1-dev1", "1.2.3a1"), -1)

        // Prefer line mentioning Claude Code when warning lines precede the version.
        XCTAssertEqual(
            UpgradePolicy.parseClaudeVersion(from: "Warning: Node 20.11.0 is deprecated\n2.1.12 (Claude Code)"),
            "2.1.12"
        )

        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("foo@1.0@2.0"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("foo@"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("@@foo"))
        XCTAssertTrue(UpgradePolicy.isSafePackageSpec("@scope/pkg"))
        XCTAssertTrue(UpgradePolicy.isSafePackageSpec("@scope/pkg@1.0"))
        XCTAssertFalse(UpgradePolicy.canInstallAutomatically(sourceID: "npmGlobal", targetVersion: "-bad"))
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/opt/homebrew/Caskroom/claude-code@latest/2.1.0/claude"),
            .homebrewCask
        )
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/Users/alice/.local/bin/claude-wrapper"),
            .unknown
        )
        if case .coolingDown(let hours) = UpgradePolicy.evaluateCooldown(publishedAt: Date.distantFuture, cooldownHours: 24, now: baseDate) {
            XCTAssertGreaterThan(hours, 1_000_000)
        } else {
            XCTFail("Expected coolingDown for Date.distantFuture")
        }

        XCTAssertEqual(
            UpgradePolicy.parseClaudeVersion(from: "Warning: Node 20.11.0 is deprecated for Claude Code\n2.1.12 (Claude Code)"),
            "2.1.12"
        )
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3-1-alpha", "1.2.3-2-alpha"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3_10", "1.2.3_2"), 1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3.post0", "1.2.3.post"), 0)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.0.0RC1", "1.0.0"), -1)
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: baseDate.addingTimeInterval(-24 * 3600), cooldownHours: 24, now: baseDate),
            .eligible
        )
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: baseDate, cooldownHours: -5, now: baseDate),
            .eligible
        )
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg[a,]"))
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg[@]"))
    }

    func testVersionValidationUvWithDepsAndClaudeDiagnostics() {
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion("linked"))
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion(""))
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion("v"))
        XCTAssertTrue(UpgradePolicy.isValidInstalledVersion("1.2.3"))
        XCTAssertTrue(UpgradePolicy.isValidInstalledVersion("v1.0.0"))
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion("vv1.0.0"))
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion("v1.0.0", allowLeadingV: false))
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion("1.0.0-beta!"))

        XCTAssertNil(UpgradePolicy.parseUvToolEntry("ruff v0.9.0 [with: pydantic]"))
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("ruff v0.9.0 with: pydantic"))
        XCTAssertNil(UpgradePolicy.parseUvToolEntry("with: pydantic"))

        XCTAssertNil(UpgradePolicy.parseClaudeVersion(from: "warning: Node 20.11.0 is deprecated\nerror: check failed"))
        XCTAssertNil(UpgradePolicy.parseClaudeVersion(from: "WARNING: something 1.2.3"))

        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 167), "167 hours")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 335), "335 hours")
        XCTAssertEqual(UpgradePolicy.formatWaitDuration(hours: 47), "47 hours")
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/Users/alice/.bun/install/global/node_modules/@anthropic-ai/claude-code/cli.js"),
            .unknown
        )
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/Users/alice/Library/pnpm/global/5/node_modules/@anthropic-ai/claude-code/cli.js"),
            .unknown
        )
        XCTAssertEqual(
            UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: "/Users/alice/.yarn/global/node_modules/@anthropic-ai/claude-code/cli.js"),
            .unknown
        )
        XCTAssertFalse(UpgradePolicy.isSafePackageSpec("pkg,other"))
        XCTAssertFalse(UpgradePolicy.isSafeVersion("+1.2.3"))
        XCTAssertEqual(UpgradePolicy.compareVersions("+1.2.3", "1.2.3"), -1)
    }

    func testParseUvToolListSkipsHeadersWithoutDroppingPreviousTool() {
        let output = """
        No tools installed
        warning: something deprecated
        foo v1.0.0
        - foo
        bar v2.0.0 (editable)
        - bar
        with: pydantic
        ruff[extra] v0.9.1
        - ruff
        baz v3.0.0 [with: click]
        - baz
        qux v1.2.0
        - qux
        [with: requests]
        httpie v3.2.4
        - httpie
        """
        let parsed = UpgradePolicy.parseUvToolList(from: output)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].name, "foo")
        XCTAssertEqual(parsed[0].spec, "foo")
        XCTAssertEqual(parsed[0].version, "1.0.0")
        XCTAssertEqual(parsed[1].name, "ruff")
        XCTAssertEqual(parsed[1].spec, "ruff[extra]")
        XCTAssertEqual(parsed[1].version, "0.9.1")
        XCTAssertEqual(parsed[2].name, "httpie")
        XCTAssertEqual(parsed[2].spec, "httpie")
        XCTAssertEqual(parsed[2].version, "3.2.4")

        XCTAssertEqual(UpgradePolicy.compareVersions("0!1.0.0", "1.0.0"), 0)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3a1", "1.2.3a1.post1"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3,1.2", "1.2.3,1.10"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.2.3_1", "1.2.3"), 1)
        XCTAssertEqual(
            UpgradePolicy.evaluateCooldown(publishedAt: baseDate.addingTimeInterval(3600), cooldownHours: 0, now: baseDate),
            .eligible
        )
        XCTAssertEqual(UpgradePolicy.parseMacOSUpdateLabels(from: "* Label:   \n* Label: macOS Tahoe 26.2\n* Label: Command Line Tools"), ["macOS Tahoe 26.2", "Command Line Tools"])
        XCTAssertEqual(UpgradePolicy.compareVersions("١.0.0", "0.9.0"), -1)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.0.0_١", "1.0.0"), 0)
        XCTAssertEqual(UpgradePolicy.compareVersions("1.0.0,١", "1.0.0"), 0)
        XCTAssertFalse(UpgradePolicy.isValidInstalledVersion("١.2.3"))
        XCTAssertTrue(UpgradePolicy.isMacOSUpdateLabel("macOS Tahoe 26.2"))
        XCTAssertFalse(UpgradePolicy.isMacOSUpdateLabel("Command Line Tools"))
        XCTAssertTrue(UpgradePolicy.isSafeMacOSUpdateLabel("macOS Tahoe 26.2-25C50"))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel(nil))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel(""))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel("--all"))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel("macOS\n26.2"))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel("macOS\u{007F}26.2"))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel("macOS\u{0085}26.2"))
        XCTAssertFalse(UpgradePolicy.isSafeMacOSUpdateLabel("macOS\u{009B}26.2"))
    }
}
