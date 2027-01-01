import Foundation
import XCTest
@testable import OrbitCore

final class PrivateFileIOTests: XCTestCase {
    func testWriteFileAtomicallySetsPrivatePermissionsAndReplaces() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-privateio-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(PrivateFileIO.ensurePrivateDirectory(at: dir))

        let file = dir.appendingPathComponent("sample.json")
        XCTAssertTrue(PrivateFileIO.writeFileAtomically(Data("first".utf8), to: file))
        XCTAssertEqual(try Data(contentsOf: file), Data("first".utf8))
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        XCTAssertTrue(PrivateFileIO.writeFileAtomically(Data("second".utf8), to: file))
        XCTAssertEqual(try Data(contentsOf: file), Data("second".utf8))
    }

    func testBackupCorruptFileDeduplicatesIdenticalAndKeepsDistinct() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(PrivateFileIO.ensurePrivateDirectory(at: dir))

        let target = dir.appendingPathComponent("config.json")
        let badA = Data("{bad-a".utf8)
        let badB = Data("{bad-b".utf8)
        try badA.write(to: target)

        let first = PrivateFileIO.backupCorruptFile(at: target, data: badA)
        let duplicate = PrivateFileIO.backupCorruptFile(at: target, data: badA)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.lastPathComponent, duplicate?.lastPathComponent)

        let second = PrivateFileIO.backupCorruptFile(at: target, data: badB)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first?.lastPathComponent, second?.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: first!), badA)
        XCTAssertEqual(try Data(contentsOf: second!), badB)
    }

    func testSyncManifestLoadRejectsSymlinkAndDirectoryAndHandlesFailingWriter() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-manifest-io-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(PrivateFileIO.ensurePrivateDirectory(at: dir))

        let subDir = dir.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        if case .corrupt(_, let backupURL) = SyncManifest.load(from: subDir, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp") {
            XCTAssertNil(backupURL)
        } else {
            XCTFail("Expected .corrupt for directory manifest path")
        }

        let target = dir.appendingPathComponent("real.json")
        try Data("{}".utf8).write(to: target)
        let link = dir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        if case .corrupt(_, let backupURL) = SyncManifest.load(from: link, expectedRootFolderID: "root", expectedLocalRootPath: "/tmp") {
            XCTAssertNil(backupURL)
        } else {
            XCTFail("Expected .corrupt for symlink manifest path")
        }

        let manifest = SyncManifest(rootFolderID: "root", localRootPath: "/tmp")
        XCTAssertThrowsError(try manifest.save(to: dir.appendingPathComponent("m.json"), writer: { _, _ in false }))
    }

    func testResolveSafeChildURLRejectsFileAsIntermediateSegment() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-safe-child-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let blockingFile = root.appendingPathComponent("docs")
        try Data("x".utf8).write(to: blockingFile)
        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: root, relativePath: "docs/note.txt"))
    }
}
