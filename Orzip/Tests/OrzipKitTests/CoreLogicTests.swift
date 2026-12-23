import Foundation
import XCTest
@testable import OrzipKit

final class ConflictResolverTests: XCTestCase {
    func testCreateWhenNoConflict() {
        let resolver = ConflictResolver(policy: .rename)
        XCTAssertEqual(resolver.resolve(incomingName: "a.txt", isDirectory: false, existing: [:]), .create("a.txt"))
    }

    func testOverwritePolicy() {
        let resolver = ConflictResolver(policy: .overwrite)
        XCTAssertEqual(resolver.resolve(incomingName: "a.txt", isDirectory: false, existing: ["a.txt": false]),
                       .replace("a.txt"))
    }

    func testSkipPolicy() {
        let resolver = ConflictResolver(policy: .skip)
        XCTAssertEqual(resolver.resolve(incomingName: "a.txt", isDirectory: false, existing: ["a.txt": false]), .skip)
    }

    func testRenamePolicyNumbersConflicts() {
        let resolver = ConflictResolver(policy: .rename)
        XCTAssertEqual(resolver.resolve(incomingName: "a.txt", isDirectory: false, existing: ["a.txt": false]),
                       .rename("a (1).txt"))
        XCTAssertEqual(resolver.resolve(incomingName: "a.txt",
                                        isDirectory: false,
                                        existing: ["a.txt": false, "a (1).txt": false]),
                       .rename("a (2).txt"))
        XCTAssertEqual(resolver.resolve(incomingName: "archive.tar.gz",
                                        isDirectory: false,
                                        existing: ["archive.tar.gz": false]),
                       .rename("archive.tar (1).gz"))
        XCTAssertEqual(resolver.resolve(incomingName: "no-extension",
                                        isDirectory: false,
                                        existing: ["no-extension": false]),
                       .rename("no-extension (1)"))
        XCTAssertEqual(resolver.resolve(incomingName: ".DS_Store",
                                        isDirectory: false,
                                        existing: [".DS_Store": false]),
                       .rename(".DS_Store (1)"))
    }

    func testDirectoryMerge() {
        let resolver = ConflictResolver(policy: .skip)
        XCTAssertEqual(resolver.resolve(incomingName: "docs", isDirectory: true, existing: ["docs": true]), .merge)
    }

    func testTypeConflictsFollowPolicy() {
        // Existing file, incoming directory.
        XCTAssertEqual(ConflictResolver(policy: .overwrite)
            .resolve(incomingName: "docs", isDirectory: true, existing: ["docs": false]), .replace("docs"))
        XCTAssertEqual(ConflictResolver(policy: .skip)
            .resolve(incomingName: "docs", isDirectory: true, existing: ["docs": false]), .skip)
        XCTAssertEqual(ConflictResolver(policy: .rename)
            .resolve(incomingName: "docs", isDirectory: true, existing: ["docs": false]), .rename("docs (1)"))
        // Existing directory, incoming file.
        XCTAssertEqual(ConflictResolver(policy: .overwrite)
            .resolve(incomingName: "docs", isDirectory: false, existing: ["docs": true]), .replace("docs"))
        XCTAssertEqual(ConflictResolver(policy: .rename)
            .resolve(incomingName: "docs", isDirectory: false, existing: ["docs": true]), .rename("docs (1)"))
    }

    func testNFCNormalizedComparison() {
        let composed = "caf\u{00E9}.txt"
        let decomposed = "cafe\u{0301}.txt"
        XCTAssertEqual(ConflictResolver.normalizedKey(composed), ConflictResolver.normalizedKey(decomposed))
        let resolver = ConflictResolver(policy: .overwrite)
        let existing = [ConflictResolver.normalizedKey(composed): false]
        XCTAssertEqual(resolver.resolve(incomingName: decomposed, isDirectory: false, existing: existing),
                       .replace(decomposed))
    }

    func testRenamedHelper() {
        XCTAssertEqual(ConflictResolver.renamed("a.txt", index: 3, isDirectory: false), "a (3).txt")
        XCTAssertEqual(ConflictResolver.renamed("dir", index: 1, isDirectory: true), "dir (1)")
    }
}

final class AuxiliaryFilterTests: XCTestCase {
    func testStripsAuxiliaryPaths() {
        let stripped = [
            "__MACOSX/._a.txt",
            "__MACOSX/",
            "docs/__MACOSX/._b.txt",
            "._AppleDouble",
            "docs/._a.txt",
            ".DS_Store",
            "docs/.DS_Store",
            "docs/Thumbs.db",
            "docs/desktop.ini",
            ".Spotlight-V100/store.db",
            ".Trashes/501/file",
            ".fseventsd/fseventsd-uuid",
            ".TemporaryItems/foo",
            ".VolumeIcon.icns",
            ".apdisk",
        ]
        for path in stripped {
            XCTAssertTrue(AuxiliaryFilter.shouldStrip(path: path), "expected strip for \(path)")
        }
    }

    func testKeepsNormalPaths() {
        let kept = [
            "docs/a.txt",
            "README.md",
            "a.txt",
            "docs/notes/Thumbs.db.txt",
            ".hidden",
            "中文 目录/报告 2026.txt",
        ]
        for path in kept {
            XCTAssertFalse(AuxiliaryFilter.shouldStrip(path: path), "expected keep for \(path)")
        }
    }
}

final class EntryFormatterTests: XCTestCase {
    func testTSVLineForFile() {
        let entry = ArchiveEntry(path: "a.txt",
                                 kind: .file,
                                 size: 5,
                                 modified: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(EntryFormatter.tsvLine(for: entry), "a.txt\t5\t1970-01-01T00:00:00Z")
    }

    func testTSVLineForDirectory() {
        let entry = ArchiveEntry(path: "docs", kind: .directory, size: nil, modified: nil)
        XCTAssertEqual(EntryFormatter.tsvLine(for: entry), "docs/\t-\t-")
    }

    func testEscapesControlCharacters() {
        let entry = ArchiveEntry(path: "a\\b\tc\nd", kind: .file, size: 1, modified: nil)
        let line = EntryFormatter.tsvLine(for: entry)
        XCTAssertEqual(line, "a\\\\b\\tc\\nd\t1\t-")
        XCTAssertFalse(line.contains("\n"))
        XCTAssertEqual(line.split(separator: "\t", omittingEmptySubsequences: false).count, 3)
    }

    func testNeedsEscaping() {
        XCTAssertTrue(EntryFormatter.needsEscaping("a\\b"))
        XCTAssertTrue(EntryFormatter.needsEscaping("a\tb"))
        XCTAssertTrue(EntryFormatter.needsEscaping("a\nb"))
        XCTAssertFalse(EntryFormatter.needsEscaping("plain name.txt"))
    }

    func testISO8601UTCFormat() {
        let value = EntryFormatter.iso8601UTC(Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(value, "2023-11-14T22:13:20Z")
        XCTAssertNotNil(value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"#,
                                    options: .regularExpression))
    }

    func testSummaryLine() {
        var summary = ExtractionSummary()
        summary.extracted = 2
        summary.skipped = 1
        XCTAssertEqual(summary.line, "extracted=2 skipped=1 renamed=0 failed=0")
    }
}

final class ExitCodeTests: XCTestCase {
    func testExitCodeValues() {
        XCTAssertEqual(ExitCode.ok.rawValue, 0)
        XCTAssertEqual(ExitCode.internalError.rawValue, 1)
        XCTAssertEqual(ExitCode.usage.rawValue, 2)
        XCTAssertEqual(ExitCode.unsupportedFormat.rawValue, 3)
        XCTAssertEqual(ExitCode.corruptArchive.rawValue, 4)
        XCTAssertEqual(ExitCode.password.rawValue, 5)
        XCTAssertEqual(ExitCode.unsafePath.rawValue, 6)
        XCTAssertEqual(ExitCode.ioError.rawValue, 7)
        XCTAssertEqual(ExitCode.toolMissing.rawValue, 8)
        XCTAssertEqual(ExitCode.partial.rawValue, 9)
    }

    func testUnzipMapping() {
        XCTAssertNil(EngineErrorMapping.unzip(0))
        XCTAssertNil(EngineErrorMapping.unzip(1))
        XCTAssertEqual(EngineErrorMapping.unzip(82), .password)
        XCTAssertEqual(EngineErrorMapping.unzip(9), .corruptArchive)
        XCTAssertEqual(EngineErrorMapping.unzip(50), .ioError)
        XCTAssertEqual(EngineErrorMapping.unzip(81), .corruptArchive)
        XCTAssertEqual(EngineErrorMapping.unzip(2), .corruptArchive)
    }

    func testZipMapping() {
        XCTAssertNil(EngineErrorMapping.zip(0))
        XCTAssertEqual(EngineErrorMapping.zip(12), .ioError)
        XCTAssertEqual(EngineErrorMapping.zip(3), .ioError)
    }

    func testSevenZipMapping() {
        XCTAssertNil(EngineErrorMapping.sevenZip(0))
        XCTAssertEqual(EngineErrorMapping.sevenZip(2), .corruptArchive)
        XCTAssertEqual(EngineErrorMapping.sevenZip(7), .password)
    }

    func testTarMapping() {
        XCTAssertNil(EngineErrorMapping.tar(0, stderr: ""))
        XCTAssertEqual(EngineErrorMapping.tar(1, stderr: "Cannot open file"), .ioError)
        XCTAssertEqual(EngineErrorMapping.tar(1, stderr: "Permission denied"), .ioError)
        XCTAssertEqual(EngineErrorMapping.tar(1, stderr: "Unrecognized archive format"), .corruptArchive)
    }

    func testHdiutilMapping() {
        XCTAssertNil(EngineErrorMapping.hdiutil(0, stderr: ""))
        XCTAssertEqual(EngineErrorMapping.hdiutil(1, stderr: "image is encrypted"), .password)
        XCTAssertEqual(EngineErrorMapping.hdiutil(1, stderr: "hdiutil: attach failed - authentication error"), .password)
        XCTAssertEqual(EngineErrorMapping.hdiutil(1, stderr: "no mountable file systems"), .ioError)
    }

    func testPasswordMasking() {
        XCTAssertEqual(CommandLineSanitizer.maskedArguments(["-P", "secret", "a.zip"]),
                       ["-P", "***", "a.zip"])
        XCTAssertEqual(CommandLineSanitizer.maskedArguments(["-psecret", "a.7z"]), ["-p***", "a.7z"])
        XCTAssertEqual(CommandLineSanitizer.maskedArguments(["--password=secret", "a.zip"]),
                       ["--password=***", "a.zip"])
        XCTAssertEqual(CommandLineSanitizer.maskedArguments(["-s", "1m", "a.zip"]), ["-s", "1m", "a.zip"])
    }

    func testDiagnosticEscapesSingleLine() {
        let error = OrzipError(.unsafePath, subject: "evil\n.zip", message: "line1\nline2")
        XCTAssertFalse(error.diagnostic.contains("\n"))
        XCTAssertTrue(error.diagnostic.hasPrefix("orzip: error[6] "))
    }
}
