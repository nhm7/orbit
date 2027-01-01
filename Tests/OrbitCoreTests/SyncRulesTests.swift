import XCTest
@testable import OrbitCore

final class SyncRulesTests: XCTestCase {
    func testExactPatternMatch() {
        XCTAssertTrue(SyncRules.shouldExclude(name: ".DS_Store", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: ".ds_store", patterns: [".DS_Store"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "node_modules", patterns: [".DS_Store", "node_modules"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: ".abc.orbit-tmp", patterns: []))
        XCTAssertFalse(SyncRules.shouldExclude(name: "notes.md", patterns: [".DS_Store", "node_modules"]))
    }

    func testWildcardExtensionAndPrefixMatchIsCaseInsensitiveAndIgnoresBareDot() {
        XCTAssertTrue(SyncRules.shouldExclude(name: "Budget.GDOC", patterns: ["*.gdoc", "*.tmp"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "draft.tmp", patterns: [" *.tmp "]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "~$Report.docx", patterns: ["~$*"]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "._metadata", patterns: ["._*"]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "file.", patterns: ["*. "]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "report.pdf", patterns: ["*.gdoc", "*.tmp"]))
    }

    func testIsConflictCopyMatchesOnlyTimestampedOrbitCopiesAtBaseEnd() {
        XCTAssertTrue(SyncRules.isConflictCopy(name: "Report (conflict 2023-11-14 22.13.20).pdf"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: "Report (conflict 2023-11-14 22.13.20-2).pdf"))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "Notes (conflict 2023-11-14 22.13.20) final.md"))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "Notes (conflict resolution).md"))
    }

    func testConflictCopyURLHandlesCollisionsDotfilesAndLongNames() {
        let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let tz = TimeZone(secondsFromGMT: 0)!
        let original = URL(fileURLWithPath: "/tmp/Documents/Report.pdf")
        let first = SyncRules.conflictCopyURL(for: original, at: date, timeZone: tz)
        XCTAssertEqual(first.lastPathComponent, "Report (conflict 2023-11-14 22.13.20).pdf")

        let second = SyncRules.conflictCopyURL(
            for: original,
            existingNames: [first.lastPathComponent],
            at: date,
            timeZone: tz
        )
        XCTAssertEqual(second.lastPathComponent, "Report (conflict 2023-11-14 22.13.20-2).pdf")

        let dotfile = URL(fileURLWithPath: "/tmp/.gitignore")
        let dotConflict = SyncRules.conflictCopyURL(for: dotfile, at: date, timeZone: tz)
        XCTAssertEqual(dotConflict.lastPathComponent, ".gitignore (conflict 2023-11-14 22.13.20)")

        let longBase = String(repeating: "é", count: 160)
        let longFile = URL(fileURLWithPath: "/tmp/\(longBase).pdf")
        let longConflict = SyncRules.conflictCopyURL(for: longFile, at: date, timeZone: tz)
        XCTAssertLessThanOrEqual(longConflict.lastPathComponent.utf8.count, 255)
        XCTAssertLessThanOrEqual(longConflict.lastPathComponent.decomposedStringWithCanonicalMapping.utf8.count, 255)
        XCTAssertTrue(longConflict.lastPathComponent.hasSuffix(".pdf"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: longConflict.lastPathComponent))

        let caseConflict = SyncRules.conflictCopyURL(
            for: original,
            existingNames: [first.lastPathComponent.lowercased()],
            at: date,
            timeZone: tz
        )
        XCTAssertEqual(caseConflict.lastPathComponent, "Report (conflict 2023-11-14 22.13.20-2).pdf")

        let hugeExt = URL(fileURLWithPath: "/tmp/a.\(String(repeating: "x", count: 240))")
        let hugeExtConflict = SyncRules.conflictCopyURL(for: hugeExt, at: date, timeZone: tz)
        XCTAssertLessThanOrEqual(hugeExtConflict.lastPathComponent.utf8.count, 255)
    }

    func testMiddleWildcardIsNotTreatedAsLiteralSuffix() {
        XCTAssertFalse(SyncRules.shouldExclude(name: "report.axb", patterns: ["*.a*b"]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "anything", patterns: ["*"]))
    }

    func testConflictCopyDetectionForDotfilesExtensionlessAndDottedNames() {
        let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let tz = TimeZone(secondsFromGMT: 0)!
        XCTAssertTrue(SyncRules.isConflictCopy(name: ".gitignore (conflict 2023-11-14 22.13.20)"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: "README (conflict 2023-11-14 22.13.20)"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: "README (conflict 2023-11-14 22.13.20-2)"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: "a.b (conflict 2023-11-14 22.13.20)"))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "notes (conflict 2023-11-14 22.13.20).txt.bak"))

        for path in ["/tmp/.gitignore", "/tmp/README", "/tmp/archive.tar.gz", "/tmp/report.pdf"] {
            let copyURL = SyncRules.conflictCopyURL(for: URL(fileURLWithPath: path), at: date, timeZone: tz)
            XCTAssertTrue(SyncRules.isConflictCopy(name: copyURL.lastPathComponent), copyURL.lastPathComponent)
        }
    }

    func testUnicodeNormalizedExcludePatterns() {
        let nfc = "Büro"
        let nfd = "Bu\u{0308}ro"
        XCTAssertTrue(SyncRules.shouldExclude(name: nfd, patterns: [nfc]))
        XCTAssertTrue(SyncRules.shouldExclude(name: nfc, patterns: [nfd]))
        XCTAssertTrue(SyncRules.shouldExclude(name: "Cafe\u{0301}.tmp", patterns: ["café.*"]))
    }

    func testTrailingNewlineNFCNFDCollisionsEmojiTruncationAndBlankPatterns() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let tz = TimeZone(secondsFromGMT: 0)!
        XCTAssertFalse(SyncRules.isConflictCopy(name: "Report (conflict 2023-11-14 22.13.20).pdf\n"))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "README (conflict 2023-11-14 22.13.20)\n"))

        let nfcName = "Büro (conflict 2023-11-14 22.13.20).pdf"
        let nfdName = "Bu\u{0308}ro (conflict 2023-11-14 22.13.20).pdf"
        let collision = SyncRules.conflictCopyURL(
            for: URL(fileURLWithPath: "/tmp/Büro.pdf"),
            existingNames: [nfdName],
            at: date,
            timeZone: tz
        )
        XCTAssertEqual(collision.lastPathComponent, "Büro (conflict 2023-11-14 22.13.20-2).pdf")
        XCTAssertNotEqual(collision.lastPathComponent, nfcName)

        let emojiBase = String(repeating: "😀", count: 80)
        let emojiConflict = SyncRules.conflictCopyURL(
            for: URL(fileURLWithPath: "/tmp/\(emojiBase).txt"),
            at: date,
            timeZone: tz
        )
        XCTAssertLessThanOrEqual(emojiConflict.lastPathComponent.utf8.count, 255)
        XCTAssertLessThanOrEqual(emojiConflict.lastPathComponent.decomposedStringWithCanonicalMapping.utf8.count, 255)
        XCTAssertTrue(emojiConflict.lastPathComponent.hasSuffix(".txt"))
        XCTAssertTrue(SyncRules.isConflictCopy(name: emojiConflict.lastPathComponent))

        XCTAssertFalse(SyncRules.shouldExclude(name: "notes.md", patterns: ["", "   ", "\t"]))
        XCTAssertFalse(SyncRules.shouldExclude(name: "", patterns: ["", "   "]))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "Report (conflict ٢٠٢٣-١١-١٤ ٢٢.١٣.٢٠).pdf"))
        XCTAssertFalse(SyncRules.isConflictCopy(name: "Report (conflict 2023-11-14 22.13.20-٢).pdf"))
    }
}
