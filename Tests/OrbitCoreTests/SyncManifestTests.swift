import Foundation
import XCTest
@testable import OrbitCore

final class SyncManifestTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000.25)

    func testClassifyUnchangedBaselineSkipsTransfer() {
        let action = SyncManifest.classify(
            localChangedFromBaseline: false,
            remoteChangedFromBaseline: false,
            sameSize: true,
            timeDelta: 0,
            md5Matches: nil,
            direction: .bidirectional,
            moveConflictsAside: true
        )
        XCTAssertEqual(action, .noChange)
    }

    func testClassifyDualEditBeyondTwoMinutesCreatesConflict() {
        let action = SyncManifest.classify(
            localChangedFromBaseline: true,
            remoteChangedFromBaseline: true,
            sameSize: false,
            timeDelta: 3600, // 1 hour apart
            md5Matches: false,
            direction: .bidirectional,
            moveConflictsAside: true
        )
        XCTAssertEqual(action, .conflict(remoteWins: true))

        let localNewer = SyncManifest.classify(
            localChangedFromBaseline: true,
            remoteChangedFromBaseline: true,
            sameSize: false,
            timeDelta: -3600,
            md5Matches: false,
            direction: .bidirectional,
            moveConflictsAside: true
        )
        XCTAssertEqual(localNewer, .conflict(remoteWins: false))
    }

    func testClassifySingleSidedChangeDoesNotConflict() {
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: true,
                remoteChangedFromBaseline: false,
                sameSize: false,
                timeDelta: -10,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .upload
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: false,
                remoteChangedFromBaseline: true,
                sameSize: false,
                timeDelta: 10,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .download
        )
    }

    func testClassifyWithoutBaselineAndMissingMD5ProtectsConflictWithinTwoMinutes() {
        let action = SyncManifest.classify(
            localChangedFromBaseline: nil,
            remoteChangedFromBaseline: nil,
            sameSize: true,
            timeDelta: 30,
            md5Matches: nil,
            direction: .bidirectional,
            moveConflictsAside: true
        )
        XCTAssertEqual(action, .conflict(remoteWins: true))
    }

    func testBaselineMatchingDetectsMtimeSizeAndRemoteMD5Changes() {
        let entry = SyncManifestEntry(
            relativePath: "docs/note.md",
            remoteID: "id1",
            remoteModified: t0,
            remoteSize: 42,
            remoteMD5: "abc",
            localModified: t0,
            localSize: 42
        )
        XCTAssertTrue(SyncManifest.localMatchesBaseline(size: 42, modified: t0.addingTimeInterval(0.5), baseline: entry))
        XCTAssertFalse(SyncManifest.localMatchesBaseline(size: 43, modified: t0, baseline: entry))
        XCTAssertFalse(SyncManifest.localMatchesBaseline(size: 42, modified: t0.addingTimeInterval(5), baseline: entry))

        XCTAssertTrue(SyncManifest.remoteMatchesBaseline(id: "id1", size: 42, modified: t0, md5: "ABC", baseline: entry))
        XCTAssertFalse(SyncManifest.remoteMatchesBaseline(id: "id1", size: 42, modified: t0, md5: "def", baseline: entry))
        XCTAssertFalse(SyncManifest.remoteMatchesBaseline(id: "id2", size: 42, modified: t0, md5: "abc", baseline: entry))
    }

    func testSaveLoadRoundTripPreservesFractionalSecondsAndBacksUpCorruptFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-manifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("m.json")
        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") {
            // expected
        } else {
            XCTFail("Expected missing manifest")
        }

        let entry = SyncManifestEntry(
            relativePath: "a.txt",
            remoteID: "r1",
            remoteModified: t0,
            remoteSize: 10,
            remoteMD5: "deadbeef",
            localModified: t0,
            localSize: 10
        )
        let manifest = SyncManifest(
            rootFolderID: "root",
            localRootPath: "/tmp/sync",
            accountEmail: "user@example.com",
            updatedAt: t0,
            entries: [DriveHelpers.canonicalPath("a.txt"): entry]
        )
        try manifest.save(to: url)

        guard case .loaded(let loaded) = SyncManifest.load(
            from: url,
            expectedRootFolderID: "root",
            expectedLocalRootPath: "/tmp/sync",
            expectedAccountEmail: "user@example.com"
        ) else {
            return XCTFail("Expected loaded manifest")
        }
        XCTAssertEqual(loaded.entries[DriveHelpers.canonicalPath("a.txt")]?.remoteID, "r1")
        XCTAssertEqual(loaded.updatedAt.timeIntervalSince1970, t0.timeIntervalSince1970, accuracy: 0.001)

        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") {
            // expected fail-closed when manifest is account-owned and caller identity is unknown
        } else {
            XCTFail("Expected missing when expected account identity is absent for account-owned manifest")
        }

        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "other", expectedLocalRootPath: "/tmp/sync", expectedAccountEmail: "user@example.com") {
            // expected folder mismatch fallback
        } else {
            XCTFail("Expected missing on mismatched rootFolderID")
        }

        let unsupported = SyncManifest(version: 2, rootFolderID: "root", localRootPath: "/tmp/sync", updatedAt: t0)
        try unsupported.save(to: url)
        guard case .unsupportedVersion(2) = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected unsupportedVersion(2) for newer manifest version")
        }

        let older = SyncManifest(version: 0, rootFolderID: "root", localRootPath: "/tmp/sync", updatedAt: t0)
        try older.save(to: url)
        guard case .corrupt(_, let olderBackup) = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected corrupt result for obsolete manifest version")
        }
        XCTAssertNotNil(olderBackup)

        try Data("{corrupt".utf8).write(to: url)
        guard case .corrupt(_, let backupURL) = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected corrupt result")
        }
        XCTAssertNotNil(backupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL!.path))

        guard case .corrupt(_, let secondBackupURL) = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected corrupt result on repeated load")
        }
        XCTAssertEqual(secondBackupURL, backupURL)
    }

    func testClassifySingleSidedBaselineChangeWithoutMD5DoesNotSuppressEdit() {
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: true,
                remoteChangedFromBaseline: false,
                sameSize: true,
                timeDelta: -0.5,
                md5Matches: nil,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .upload
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: false,
                remoteChangedFromBaseline: true,
                sameSize: true,
                timeDelta: 0.5,
                md5Matches: nil,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .download
        )
    }

    func testClassifyOneWayNoConflictMD5OverrideAndBoundaryTiming() {
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: true,
                remoteChangedFromBaseline: true,
                sameSize: false,
                timeDelta: -3600,
                md5Matches: false,
                direction: .googleToICloud,
                moveConflictsAside: true
            ),
            .download
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: true,
                remoteChangedFromBaseline: true,
                sameSize: false,
                timeDelta: 3600,
                md5Matches: false,
                direction: .iCloudToGoogle,
                moveConflictsAside: true
            ),
            .upload
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: true,
                remoteChangedFromBaseline: true,
                sameSize: true,
                timeDelta: 3600,
                md5Matches: true,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .noChange
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: true,
                remoteChangedFromBaseline: true,
                sameSize: false,
                timeDelta: -10,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: false
            ),
            .upload
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: nil,
                remoteChangedFromBaseline: nil,
                sameSize: false,
                timeDelta: 0,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .conflict(remoteWins: true)
        )

        let entry = SyncManifestEntry(
            relativePath: "file.bin",
            remoteID: "r1",
            remoteModified: t0,
            remoteSize: 100,
            remoteMD5: "abc123",
            localModified: t0,
            localSize: 100
        )
        XCTAssertTrue(SyncManifest.remoteMatchesBaseline(id: "r1", size: 100, modified: t0.addingTimeInterval(1.9), md5: "abc123", baseline: entry))
        XCTAssertFalse(SyncManifest.remoteMatchesBaseline(id: "r1", size: 100, modified: t0.addingTimeInterval(2.0), md5: "abc123", baseline: entry))
        XCTAssertTrue(SyncManifest.localMatchesBaseline(size: 100, modified: t0.addingTimeInterval(1.9), baseline: entry))
        XCTAssertFalse(SyncManifest.localMatchesBaseline(size: 100, modified: t0.addingTimeInterval(2.0), baseline: entry))
    }

    func testAccountMismatchTreatsManifestAsMissing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-manifest-acct-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("m.json")
        let manifest = SyncManifest(
            rootFolderID: "root",
            localRootPath: "/tmp/sync",
            accountEmail: "alice@example.com",
            accountID: "perm-alice",
            updatedAt: t0
        )
        try manifest.save(to: url)

        if case .loaded = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync", expectedAccountID: "perm-alice", expectedAccountEmail: "ALICE@example.com") {
            // expected
        } else {
            XCTFail("Expected loaded manifest for matching account")
        }

        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync", expectedAccountID: "perm-bob", expectedAccountEmail: "bob@example.com") {
            // expected
        } else {
            XCTFail("Expected missing on mismatched accountID")
        }

        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync", expectedAccountEmail: "bob@example.com") {
            // expected
        } else {
            XCTFail("Expected missing on mismatched accountEmail")
        }

        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") {
            // expected fail-closed
        } else {
            XCTFail("Expected missing when caller omits account identity for account-owned manifest")
        }
    }

    func testPartialAccountIdentityFailClosedPermissionsLegacyDecodeAndBoundaries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-manifest-edge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let idOnlyURL = dir.appendingPathComponent("id-only.json")
        let idOnly = SyncManifest(rootFolderID: "root", localRootPath: "/tmp/sync", accountID: "perm-alice", updatedAt: t0)
        try idOnly.save(to: idOnlyURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: idOnlyURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode.map { $0 & 0o777 }, 0o600)

        if case .missing = SyncManifest.load(from: idOnlyURL, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync", expectedAccountEmail: "alice@example.com") {
            // expected fail-closed when manifest only has accountID and caller only supplies email
        } else {
            XCTFail("Expected missing for accountID-only manifest verified only with email")
        }

        let emailOnlyURL = dir.appendingPathComponent("email-only.json")
        let emailOnly = SyncManifest(rootFolderID: "root", localRootPath: "/tmp/sync", accountEmail: "alice@example.com", updatedAt: t0)
        try emailOnly.save(to: emailOnlyURL)

        if case .missing = SyncManifest.load(from: emailOnlyURL, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync", expectedAccountID: "perm-alice") {
            // expected fail-closed when manifest only has accountEmail and caller only supplies ID
        } else {
            XCTFail("Expected missing for accountEmail-only manifest verified only with accountID")
        }

        if case .missing = SyncManifest.load(from: emailOnlyURL, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/other", expectedAccountEmail: "alice@example.com") {
            // expected localRootPath mismatch
        } else {
            XCTFail("Expected missing on mismatched localRootPath")
        }

        let legacyJSON = """
        {
          "version": 1,
          "rootFolderID": "root",
          "localRootPath": "/tmp/sync",
          "updatedAt": "\(DriveHelpers.formatRFC3339(t0))",
          "entries": {
            "a.txt": {
              "relativePath": "a.txt",
              "remoteID": "r1",
              "remoteModified": "\(DriveHelpers.formatRFC3339(t0))",
              "remoteSize": 5,
              "remoteMD5": "abc",
              "localModified": "\(DriveHelpers.formatRFC3339(t0))",
              "localSize": 5,
              "localMD5": "abc"
            }
          }
        }
        """
        let legacyURL = dir.appendingPathComponent("legacy.json")
        try Data(legacyJSON.utf8).write(to: legacyURL)
        guard case .loaded(let legacyLoaded) = SyncManifest.load(from: legacyURL, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected legacy manifest with localMD5 field to decode cleanly")
        }
        XCTAssertEqual(legacyLoaded.entries["a.txt"]?.remoteID, "r1")

        let entry = SyncManifestEntry(
            relativePath: "file.bin",
            remoteID: "r1",
            remoteModified: t0,
            remoteSize: 100,
            remoteMD5: "abc123",
            localModified: t0,
            localSize: 100
        )
        XCTAssertTrue(SyncManifest.localMatchesBaseline(size: 100, modified: t0.addingTimeInterval(-1.9), baseline: entry))
        XCTAssertFalse(SyncManifest.localMatchesBaseline(size: 100, modified: t0.addingTimeInterval(-2.0), baseline: entry))
        XCTAssertTrue(SyncManifest.remoteMatchesBaseline(id: "r1", size: 100, modified: t0, md5: nil, baseline: entry))
        XCTAssertTrue(SyncManifest.remoteMatchesBaseline(id: "r1", size: 100, modified: t0, md5: "", baseline: entry))

        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: nil,
                remoteChangedFromBaseline: nil,
                sameSize: false,
                timeDelta: 119,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .conflict(remoteWins: true)
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: nil,
                remoteChangedFromBaseline: nil,
                sameSize: false,
                timeDelta: 120,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .download
        )
        XCTAssertEqual(
            SyncManifest.classify(
                localChangedFromBaseline: nil,
                remoteChangedFromBaseline: nil,
                sameSize: false,
                timeDelta: -120,
                md5Matches: false,
                direction: .bidirectional,
                moveConflictsAside: true
            ),
            .upload
        )
    }

    func testIncompatibleNewerVersionIsNotTreatedAsCorrupt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-manifest-future-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("manifest.json")
        let futureJSON = #"{"version":2,"entries":["incompatible-array-schema"]}"#
        try Data(futureJSON.utf8).write(to: url)

        let result = SyncManifest.load(
            from: url,
            expectedRootFolderID: "folder-1",
            expectedLocalRootPath: "/tmp/local"
        )
        guard case .unsupportedVersion(2) = result else {
            return XCTFail("Expected .unsupportedVersion(2), got \(result)")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files, ["manifest.json"])
    }
}
