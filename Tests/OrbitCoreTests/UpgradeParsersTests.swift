import Foundation
import XCTest
@testable import OrbitCore

final class UpgradeParsersTests: XCTestCase {
    func testParseHomebrewOutdatedFiltersPinnedLatestAndUnsafe() {
        let json = """
        {
          "formulae": [
            { "name": "jq", "installed_versions": ["1.6", "1.7"], "current_version": "1.7.1", "pinned": false },
            { "name": "node", "installed_versions": ["20.0"], "current_version": "22.0", "pinned": true },
            { "name": "--bad", "installed_versions": ["1.0"], "current_version": "2.0" },
            { "name": "equal", "installed_versions": ["1.2.3"], "current_version": "1.2.3" }
          ],
          "casks": [
            { "name": "orbstack", "installed_versions": ["1.5.0"], "current_version": "1.6.0" },
            { "name": "nightly", "installed_versions": ["1.0"], "current_version": "latest" }
          ]
        }
        """.data(using: .utf8)!

        let both = UpgradeParsers.parseHomebrewOutdated(data: json, includeFormulae: true, includeCasks: true)
        XCTAssertEqual(both, [
            ParsedOutdatedEntry(name: "jq", installedVersion: "1.7", latestVersion: "1.7.1", isCask: false),
            ParsedOutdatedEntry(name: "orbstack", installedVersion: "1.5.0", latestVersion: "1.6.0", isCask: true)
        ])

        let formulaeOnly = UpgradeParsers.parseHomebrewOutdated(data: json, includeFormulae: true, includeCasks: false)
        XCTAssertEqual(formulaeOnly?.count, 1)
        XCTAssertEqual(formulaeOnly?.first?.name, "jq")

        XCTAssertNil(UpgradeParsers.parseHomebrewOutdated(data: Data("not-json".utf8), includeFormulae: true, includeCasks: true))
    }

    func testParseNpmOutdatedHandlesErrorsLinkedAndSkipClaude() {
        let errorJSON = """
        { "error": { "code": "ENETUNREACH", "summary": "offline" } }
        """.data(using: .utf8)!
        XCTAssertEqual(
            UpgradeParsers.parseNpmOutdated(data: errorJSON, skipClaudeCode: false),
            .apiError("offline")
        )

        let packagesJSON = """
        {
          "@anthropic-ai/claude-code": { "current": "1.0.0" },
          "typescript": { "current": "5.4.0" },
          "linked-pkg": { "current": "linked" },
          "--evil": { "current": "1.0.0" }
        }
        """.data(using: .utf8)!
        XCTAssertEqual(
            UpgradeParsers.parseNpmOutdated(data: packagesJSON, skipClaudeCode: true),
            .packages([(name: "typescript", currentVersion: "5.4.0")])
        )
        XCTAssertEqual(
            UpgradeParsers.parseNpmOutdated(data: Data("[]".utf8), skipClaudeCode: false),
            .invalidJSON
        )
    }

    func testParseNpmInstalledVersion() {
        let data = """
        { "dependencies": { "typescript": { "version": "5.6.2" }, "bad": { "version": "linked" } } }
        """.data(using: .utf8)!
        XCTAssertEqual(UpgradeParsers.parseNpmInstalledVersion(data: data, packageName: "typescript"), "5.6.2")
        XCTAssertNil(UpgradeParsers.parseNpmInstalledVersion(data: data, packageName: "bad"))
        XCTAssertNil(UpgradeParsers.parseNpmInstalledVersion(data: data, packageName: "missing"))
    }

    func testParseNpmRegistryMetadataFiltersDeprecatedAndPrereleases() {
        let data = """
        {
          "dist-tags": { "latest": "2.0.0" },
          "time": {
            "created": "2020-01-01T00:00:00.000Z",
            "modified": "2026-01-01T00:00:00.000Z",
            "1.0.0": "2025-01-01T00:00:00Z",
            "1.1.0": "2025-02-01T00:00:00Z",
            "1.2.0": "2025-03-01T00:00:00Z",
            "2.0.0-beta.1": "2025-04-01T00:00:00Z",
            "2.0.0": "2025-05-01T00:00:00Z"
          },
          "versions": {
            "1.0.0": {},
            "1.1.0": { "deprecated": "use 2.0.0" },
            "1.2.0": { "deprecated": true },
            "2.0.0-beta.1": {},
            "2.0.0": { "deprecated": "" }
          }
        }
        """.data(using: .utf8)!

        let parsed = UpgradeParsers.parseNpmRegistryMetadata(data: data)
        XCTAssertEqual(parsed?.latestVersion, "2.0.0")
        XCTAssertEqual(parsed?.datedVersions.map(\.version).sorted(), ["1.0.0", "2.0.0"])
    }

    func testNormalizePyPINameAndParseMetadata() {
        XCTAssertEqual(UpgradeParsers.normalizePyPIName("My_Pkg..Name"), "my-pkg-name")
        XCTAssertEqual(UpgradeParsers.normalizePyPIName("ruff"), "ruff")

        let data = """
        {
          "info": { "version": "1.2.0" },
          "releases": {
            "1.0.0": [
              { "yanked": false, "upload_time_iso_8601": "2025-01-05T00:00:00Z" },
              { "yanked": false, "upload_time_iso_8601": "2025-01-02T00:00:00Z" }
            ],
            "1.1.0": [
              { "yanked": true, "upload_time_iso_8601": "2025-02-01T00:00:00Z" }
            ],
            "1.2.0a1": [
              { "yanked": false, "upload_time_iso_8601": "2025-02-10T00:00:00Z" }
            ],
            "1.2.0": [
              { "yanked": false, "upload_time_iso_8601": "2025-03-01T00:00:00Z" }
            ]
          }
        }
        """.data(using: .utf8)!

        let parsed = UpgradeParsers.parsePyPIRegistryMetadata(data: data)
        XCTAssertEqual(parsed?.latestVersion, "1.2.0")
        XCTAssertEqual(parsed?.datedVersions.map(\.version).sorted(), ["1.0.0", "1.2.0"])
        let v100Date = parsed?.datedVersions.first(where: { $0.version == "1.0.0" })?.publishedAt
        XCTAssertEqual(v100Date, DriveHelpers.parseRFC3339("2025-01-02T00:00:00Z"))
    }
}
