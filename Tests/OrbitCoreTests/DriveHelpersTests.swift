import Foundation
import XCTest
@testable import OrbitCore

final class DriveHelpersTests: XCTestCase {
    func testEscapeQueryLiteralEscapesBackslashBeforeQuote() {
        XCTAssertEqual(DriveHelpers.escapeQueryLiteral("it's\\here"), "it\\'s\\\\here")
        XCTAssertEqual(DriveHelpers.escapeQueryLiteral("simple"), "simple")
    }

    func testIsSafeDriveEntryNameRejectsTraversalAndSlashes() {
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName(""))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("."))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName(".."))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("a/b"))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\0name"))
        XCTAssertTrue(DriveHelpers.isSafeDriveEntryName("Report 2026.pdf"))
        XCTAssertTrue(DriveHelpers.isSafeDriveEntryName(".gitignore"))
    }

    func testResolveSafeChildURLContainsWithinRoot() throws {
        let root = URL(fileURLWithPath: "/tmp/orbit-sync-root", isDirectory: true)
        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: root, relativePath: "../../etc/passwd"))
        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: root, relativePath: "docs/../secret.txt"))
        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: root, relativePath: ""))
        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: root, relativePath: "/abs.txt"))
        let ok = DriveHelpers.resolveSafeChildURL(root: root, relativePath: "docs/notes.md")
        XCTAssertEqual(ok?.lastPathComponent, "notes.md")

        // Verify final symlink component inside root is NOT resolved to its target
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let target = tempRoot.appendingPathComponent("real.txt")
        let link = tempRoot.appendingPathComponent("alias.txt")
        try Data("x".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let resolved = DriveHelpers.resolveSafeChildURL(root: tempRoot, relativePath: "alias.txt")
        XCTAssertEqual(resolved?.lastPathComponent, "alias.txt")
    }

    func testEncodePathSegmentAndFormURLEncoded() {
        XCTAssertEqual(DriveHelpers.encodePathSegment("abc/def;g+h=i"), "abc%2Fdef%3Bg%2Bh%3Di")
        let encoded = DriveHelpers.encodeFormURLEncoded([
            "secret": "a+b/c=d&e",
            "grant_type": "refresh_token"
        ])
        XCTAssertEqual(encoded, "grant_type=refresh_token&secret=a%2Bb%2Fc%3Dd%26e")
    }

    func testParseHTTPRequestLineSeparatesCallbackFromFavicon() {
        let favicon = DriveHelpers.parseHTTPRequestLine("GET /favicon.ico HTTP/1.1")
        XCTAssertEqual(favicon?.path, "/favicon.ico")

        let callback = DriveHelpers.parseHTTPRequestLine("GET /callback?code=a+b&state=xyz HTTP/1.1")
        XCTAssertEqual(callback?.path, "/callback")
        XCTAssertEqual(callback?.queryItems.first(where: { $0.name == "code" })?.value, "a b")
        XCTAssertEqual(callback?.queryItems.first(where: { $0.name == "state" })?.value, "xyz")

        XCTAssertNil(DriveHelpers.parseHTTPRequestLine("POST /callback?code=abc HTTP/1.1"))
        XCTAssertNil(DriveHelpers.parseHTTPRequestLine("GET /callback HTTP/2"))
        XCTAssertNil(DriveHelpers.parseHTTPRequestLine("GET relative/path HTTP/1.1"))
    }

    func testEscapeHTMLNeutralizesMarkup() {
        XCTAssertEqual(
            DriveHelpers.escapeHTML("<script>alert(\"x\")</script>&'"),
            "&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;&amp;&#39;"
        )
    }

    func testParseRFC3339HandlesFractionalAndRejectsInvalid() {
        XCTAssertNotNil(DriveHelpers.parseRFC3339("2026-12-31T12:00:00.123Z"))
        XCTAssertNotNil(DriveHelpers.parseRFC3339("2026-12-31T12:00:00Z"))
        XCTAssertNil(DriveHelpers.parseRFC3339(""))
        XCTAssertNil(DriveHelpers.parseRFC3339("not-a-date"))
    }

    func testMimeTypeMapping() {
        XCTAssertEqual(DriveHelpers.mimeType(forFilename: "doc.PDF"), "application/pdf")
        XCTAssertEqual(DriveHelpers.mimeType(forFilename: "notes.md"), "text/markdown")
        XCTAssertEqual(DriveHelpers.mimeType(forFilename: "archive.bin"), "application/octet-stream")
    }

    func testFriendlyICloudDisplayNamePreservesNestedSubfolders() {
        XCTAssertEqual(DriveHelpers.friendlyICloudDisplayName(for: ""), "Not chosen yet")
        XCTAssertEqual(
            DriveHelpers.friendlyICloudDisplayName(for: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs"),
            "iCloud Drive"
        )
        XCTAssertEqual(
            DriveHelpers.friendlyICloudDisplayName(for: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Work/2026"),
            "iCloud Drive / Work/2026"
        )
        XCTAssertEqual(
            DriveHelpers.friendlyICloudDisplayName(for: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs-backup/Work"),
            "Work"
        )
    }

    func testRejectsControlCharsLongNamesAndInternalParentSymlinks() throws {
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\nname"))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\rname"))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName(String(repeating: "a", count: 256)))

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-parent-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let realDir = tempRoot.appendingPathComponent("realDir", isDirectory: true)
        let aliasDir = tempRoot.appendingPathComponent("aliasDir", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: aliasDir, withDestinationURL: realDir)

        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: tempRoot, relativePath: "aliasDir/secret.txt"))
        XCTAssertNotNil(DriveHelpers.resolveSafeChildURL(root: tempRoot, relativePath: "realDir/file.txt"))
    }

    func testStrictASCIIEncodingAndHTTPVersionAndCanonicalPath() {
        XCTAssertEqual(DriveHelpers.encodePathSegment("café"), "caf%C3%A9")
        XCTAssertEqual(DriveHelpers.encodePathSegment("A-z_0.~"), "A-z_0.~")
        XCTAssertNotNil(DriveHelpers.parseHTTPRequestLine("GET /callback HTTP/1.0"))
        XCTAssertNil(DriveHelpers.parseHTTPRequestLine("GET /callback HTTP/1.999"))
        XCTAssertEqual(
            DriveHelpers.canonicalPath("Cafe\u{0301}/README.MD"),
            DriveHelpers.canonicalPath("café/readme.md")
        )
    }

    func testNFDByteLimitRFC3339RoundTripAndEntireICloudCheck() {
        let nfcUnderLimit = String(repeating: "é", count: 100) // 200 bytes NFC, 300 bytes NFD
        XCTAssertLessThanOrEqual(nfcUnderLimit.utf8.count, 255)
        XCTAssertGreaterThan(nfcUnderLimit.decomposedStringWithCanonicalMapping.utf8.count, 255)
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName(nfcUnderLimit))

        let sample = Date(timeIntervalSince1970: 1_700_000_000.25)
        let formatted = DriveHelpers.formatRFC3339(sample)
        let parsed = DriveHelpers.parseRFC3339(formatted)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed!.timeIntervalSince1970, sample.timeIntervalSince1970, accuracy: 0.001)

        XCTAssertTrue(DriveHelpers.isEntireICloudDrive(path: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs"))
        XCTAssertTrue(DriveHelpers.isEntireICloudDrive(path: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/"))
        XCTAssertFalse(DriveHelpers.isEntireICloudDrive(path: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Work"))
        XCTAssertTrue(DriveHelpers.isEntireICloudDrive(path: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Work/.."))
        XCTAssertFalse(DriveHelpers.isEntireICloudDrive(path: "/Users/me/Desktop/iCloud Drive"))
        XCTAssertFalse(DriveHelpers.isEntireICloudDrive(path: ""))

        XCTAssertEqual(
            DriveHelpers.friendlyICloudDisplayName(for: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Work/.."),
            "iCloud Drive"
        )
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\u{0085}name"))
        XCTAssertNil(DriveHelpers.parseRFC3339("2026-12-31T12:00:00.\u{0661}Z"))
        XCTAssertTrue(DriveHelpers.isNotFoundError(NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.ENOENT.rawValue))))
        XCTAssertTrue(DriveHelpers.isNotFoundError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)))
        let wrappedENOENT = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.ENOENT.rawValue))]
        )
        XCTAssertTrue(DriveHelpers.isNotFoundError(wrappedENOENT))
        XCTAssertFalse(DriveHelpers.isNotFoundError(NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.EACCES.rawValue))))
    }

    func testParseUploadedRangeEndAndRFC3339Offsets() {
        XCTAssertEqual(DriveHelpers.parseUploadedRangeEnd("bytes=0-0"), 0)
        XCTAssertEqual(DriveHelpers.parseUploadedRangeEnd("bytes=0-1048575"), 1_048_575)
        XCTAssertEqual(DriveHelpers.parseUploadedRangeEnd("  Bytes=0-42 \r\n"), 42)
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd(nil))
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd(""))
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd("bytes=5-10"))
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd("bytes=0-abc"))
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd("bytes=0-\u{0661}"))

        XCTAssertEqual(
            DriveHelpers.parseRFC3339("2026-12-31T12:00:00+02:00")?.timeIntervalSince1970,
            DriveHelpers.parseRFC3339("2026-12-31T10:00:00Z")?.timeIntervalSince1970
        )
        let parsedOffset = DriveHelpers.parseRFC3339("2026-12-31T12:00:00.5-05:30")
        let parsedUTC = DriveHelpers.parseRFC3339("2026-12-31T17:30:00.5Z")
        XCTAssertNotNil(parsedOffset)
        XCTAssertNotNil(parsedUTC)
        if let parsedOffset, let parsedUTC {
            XCTAssertEqual(parsedOffset.timeIntervalSince1970, parsedUTC.timeIntervalSince1970, accuracy: 0.001)
        }
        XCTAssertNil(DriveHelpers.parseRFC3339("2026-12-31T12:00:00.Z"))

        let tempBase = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-icloud-sym-\(UUID().uuidString)", isDirectory: true)
        let fakeCloud = tempBase.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        let symlink = tempBase.appendingPathComponent("icloud-link", isDirectory: true)
        try? FileManager.default.createDirectory(at: fakeCloud, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }
        if (try? FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: fakeCloud)) != nil {
            XCTAssertTrue(DriveHelpers.isEntireICloudDrive(path: symlink.path))
        }
    }

    func testPre1970RangeOverflowAndBoundaryNames() {
        let pre1970 = Date(timeIntervalSince1970: -0.25)
        let pre1970Formatted = DriveHelpers.formatRFC3339(pre1970)
        XCTAssertEqual(pre1970Formatted, "1969-12-31T23:59:59.750Z")
        let reparsed = DriveHelpers.parseRFC3339(pre1970Formatted)
        XCTAssertNotNil(reparsed)
        if let reparsed {
            XCTAssertEqual(reparsed.timeIntervalSince1970, -0.25, accuracy: 0.001)
        }

        XCTAssertEqual(DriveHelpers.formatRFC3339(Date(timeIntervalSince1970: 0.9999)), "1970-01-01T00:00:01.000Z")
        XCTAssertTrue(DriveHelpers.isSafeDriveEntryName(String(repeating: "a", count: 255)))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName(String(repeating: "a", count: 256)))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\u{0001}name"))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\u{007F}name"))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\u{0080}name"))
        XCTAssertFalse(DriveHelpers.isSafeDriveEntryName("bad\u{009F}name"))

        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: URL(fileURLWithPath: "/tmp/orbit-root"), relativePath: "docs//file.txt"))
        XCTAssertNil(DriveHelpers.resolveSafeChildURL(root: URL(fileURLWithPath: "/tmp/orbit-root"), relativePath: "docs/bad\nname.txt"))

        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd("bytes=0-99999999999999999999999999"))
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd("bytes=0--1"))
        XCTAssertNil(DriveHelpers.parseUploadedRangeEnd("bytes=0-10, 12-15"))
    }
}
