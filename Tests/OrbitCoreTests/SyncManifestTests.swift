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
            localSize: 42,
            localMD5: "abc"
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
            localSize: 10,
            localMD5: "deadbeef"
        )
        let manifest = SyncManifest(
            rootFolderID: "root",
            localRootPath: "/tmp/sync",
            accountEmail: "user@example.com",
            updatedAt: t0,
            entries: [DriveHelpers.canonicalPath("a.txt"): entry]
        )
        try manifest.save(to: url)

        guard case .loaded(let loaded) = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected loaded manifest")
        }
        XCTAssertEqual(loaded.entries[DriveHelpers.canonicalPath("a.txt")]?.remoteID, "r1")
        XCTAssertEqual(loaded.updatedAt.timeIntervalSince1970, t0.timeIntervalSince1970, accuracy: 0.001)

        if case .missing = SyncManifest.load(from: url, expectedRootFolderID: "other", expectedLocalRootPath: "/tmp/sync") {
            // expected folder mismatch fallback
        } else {
            XCTFail("Expected missing on mismatched rootFolderID")
        }

        try Data("{corrupt".utf8).write(to: url)
        guard case .corrupt(_, let backupURL) = SyncManifest.load(from: url, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp/sync") else {
            return XCTFail("Expected corrupt result")
        }
        XCTAssertNotNil(backupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL!.path))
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
    }
}
