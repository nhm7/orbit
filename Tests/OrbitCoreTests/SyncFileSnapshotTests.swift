import Foundation
import XCTest
@testable import OrbitCore

final class SyncFileSnapshotTests: XCTestCase {
    func testDetectsEditsAndReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("document")
        XCTAssertNil(try SyncFileSnapshot.capture(file))
        try Data("first".utf8).write(to: file)
        let initial = try XCTUnwrap(SyncFileSnapshot.capture(file))
        XCTAssertEqual(initial, try SyncFileSnapshot.capture(file))
        try Data("changed contents".utf8).write(to: file)
        XCTAssertNotEqual(initial, try SyncFileSnapshot.capture(file))
        let changed = try XCTUnwrap(SyncFileSnapshot.capture(file))
        let replacement = root.appendingPathComponent("replacement")
        try Data("changed contents".utf8).write(to: replacement)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: replacement, to: file)
        XCTAssertNotEqual(changed, try SyncFileSnapshot.capture(file))
    }

    func testDirectoriesAreNotFiles() throws {
        XCTAssertThrowsError(try SyncFileSnapshot.capture(FileManager.default.temporaryDirectory)) { error in
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    func testSymlinksAreRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("real")
        let link = root.appendingPathComponent("link")
        try Data("hello".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try SyncFileSnapshot.capture(link))
    }
}
