import Darwin
import Foundation
import XCTest
@testable import OrzipKit

final class ArchiveMemberSessionTests: XCTestCase {
    private var workspace: TestWorkspace!
    override func setUpWithError() throws { workspace = try TestWorkspace() }
    override func tearDownWithError() throws { workspace = nil }

    private func archive(password: String? = nil) throws -> URL {
        try workspace.write("input/文档/read me.txt", "preview text")
        try workspace.write("input/other.txt", "not selected")
        let url = workspace.url("fixture.zip")
        let result = try TestTools.run("/usr/bin/zip", ["-qr", "-y"] + (password.map { ["-P", $0] } ?? []) + [url.path, "."], cwd: workspace.url("input"))
        XCTAssertEqual(result.status, 0, result.stderr)
        return url
    }

    func testPreviewReusesCacheAndReleasesItWithSession() throws {
        let archive = try archive()
        let original = try Data(contentsOf: archive)
        var session: ArchiveMemberSession? = try ArchiveMemberSession(archive: archive)
        let file = try session!.fileURL(for: "文档/read me.txt")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "preview text")
        XCTAssertEqual(try session!.fileURL(for: "文档/read me.txt"), file)
        session = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try Data(contentsOf: archive), original)
    }

    func testExportsOnlySelectedFileAndDirectoryWithoutReplacingExistingFile() throws {
        let session = try ArchiveMemberSession(archive: archive())
        try workspace.mkdir("out")
        try session.writeMember("文档/read me.txt", to: workspace.url("out/read me.txt"))
        XCTAssertEqual(workspace.contents("out/read me.txt"), "preview text")
        XCTAssertFalse(workspace.exists("out/other.txt"))
        try session.writeMember("文档", to: workspace.url("out/文档"))
        XCTAssertEqual(workspace.contents("out/文档/read me.txt"), "preview text")
        try workspace.write("out/existing.txt", "keep me")
        XCTAssertThrowsError(try session.writeMember("other.txt", to: workspace.url("out/existing.txt")))
        XCTAssertEqual(workspace.contents("out/existing.txt"), "keep me")
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }

    func testRemovesNestedSelectionsButKeepsDistinctSameBasenames() {
        XCTAssertEqual(ArchiveMemberSession.topLevelPaths(["a/one.txt", "a", "a", "b/one.txt", "ab/two.txt"]), ["a", "ab/two.txt", "b/one.txt"])
    }

    func testReadProgressTracksHashedBytes() throws {
        let url = workspace.url("read-progress.bin")
        try Data(repeating: 9, count: 2_097_152).write(to: url)
        var fractions: [Double] = []
        _ = try ArchiveMemberSession(archive: url) { fractions.append($0) }
        XCTAssertEqual(fractions.last, 1)
        XCTAssertTrue(fractions.contains { $0 > 0 && $0 < 1 })
        XCTAssertEqual(fractions, fractions.sorted())
    }

    func testMetadataChangesDoNotInvalidateArchiveContent() throws {
        let archive = try archive()
        let session = try ArchiveMemberSession(archive: archive)
        let result = try TestTools.run("/usr/bin/xattr", ["-w", "com.orzip.test", "metadata", archive.path])
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertNoThrow(try session.validateSource())
        XCTAssertEqual(try String(contentsOf: session.fileURL(for: "other.txt"), encoding: .utf8), "not selected")
    }

    func testSameSizeRewriteWithRestoredModificationDateIsRejected() throws {
        let archive = try archive()
        let session = try ArchiveMemberSession(archive: archive)
        var before = stat()
        XCTAssertEqual(stat(archive.path, &before), 0)
        var bytes = try Data(contentsOf: archive)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: archive)
        var times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, archive.path, &times, 0), 0)
        XCTAssertThrowsError(try session.validateSource())
    }

    func testChangedSourceRejectsCachedContent() throws {
        let archive = try archive()
        let session = try ArchiveMemberSession(archive: archive)
        _ = try session.fileURL(for: "other.txt")
        try Data("changed".utf8).write(to: archive)
        XCTAssertThrowsError(try session.fileURL(for: "other.txt"))
    }

    func testRejectsTraversalMissingMembersAndEscapingDirectoryLinks() throws {
        try workspace.mkdir("input/文档")
        try workspace.symlink("input/文档/link", to: "../other.txt")
        let session = try ArchiveMemberSession(archive: archive())
        XCTAssertThrowsError(try session.fileURL(for: "../outside"))
        XCTAssertThrowsError(try session.fileURL(for: "/etc/passwd"))
        XCTAssertThrowsError(try session.fileURL(for: "missing.txt"))
        try workspace.mkdir("out")
        XCTAssertThrowsError(try session.writeMember("文档", to: workspace.url("out/文档")))
        XCTAssertFalse(workspace.exists("out/文档"))
        let link = try session.fileURL(for: "文档/link")
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "not selected")
    }

    func testSevenZipPreviewAndPromisedExportUseTheSameConfiguredEngine() throws {
        let tool = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("packaging/ThirdParty/7zip/7zz")
        let previous = ProcessInfo.processInfo.environment["ORZIP_7ZZ"]
        setenv("ORZIP_7ZZ", tool.path, 1)
        defer {
            if let previous { setenv("ORZIP_7ZZ", previous, 1) } else { unsetenv("ORZIP_7ZZ") }
        }
        try workspace.write("payload.txt", "sevenzip preview")
        let archive = workspace.url("encrypted.7z")
        let result = try TestTools.run(tool.path, ["a", "-t7z", "-psecret", "-mhe=on", archive.path, workspace.path("payload.txt")])
        XCTAssertEqual(result.status, 0, result.stderr)
        let session = try ArchiveMemberSession(archive: archive, password: "secret")
        XCTAssertEqual(try String(contentsOf: session.fileURL(for: "payload.txt"), encoding: .utf8), "sevenzip preview")
        try workspace.mkdir("out")
        try session.writeMember("payload.txt", to: workspace.url("out/exported.txt"))
        XCTAssertEqual(workspace.contents("out/exported.txt"), "sevenzip preview")
    }

    func testEncryptedContentRequiresCorrectPassword() throws {
        let archive = try archive(password: "secret")
        for password in [nil, "wrong"] as [String?] {
            let session = try ArchiveMemberSession(archive: archive, password: password)
            XCTAssertThrowsError(try session.fileURL(for: "other.txt")) { error in
                XCTAssertEqual((error as? OrzipError)?.code, .password)
            }
        }
        let session = try ArchiveMemberSession(archive: archive, password: "secret")
        XCTAssertEqual(try String(contentsOf: session.fileURL(for: "other.txt"), encoding: .utf8), "not selected")
    }

    func testSelectionExtractionRenamesConflictsAndSkipsNestedSelections() throws {
        let session = try ArchiveMemberSession(archive: archive())
        try workspace.write("out/文档", "preserve")
        try session.extractSelection(["文档/read me.txt", "文档"], into: workspace.url("out"),
                                     control: ArchiveOperationControl())
        XCTAssertEqual(workspace.contents("out/文档"), "preserve")
        XCTAssertEqual(workspace.contents("out/文档 (1)/read me.txt"), "preview text")
        XCTAssertFalse(workspace.exists("out/read me.txt"))
        XCTAssertFalse(workspace.exists("out/other.txt"))
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }

    func testCancelledOrInvalidSelectionLeavesNoOutput() throws {
        let session = try ArchiveMemberSession(archive: archive())
        try workspace.mkdir("out")
        let control = ArchiveOperationControl()
        control.cancel()
        XCTAssertThrowsError(try session.extractSelection(["other.txt"], into: workspace.url("out"), control: control))
        XCTAssertThrowsError(try session.extractSelection(["other.txt", "z-missing"], into: workspace.url("out"),
                                                          control: ArchiveOperationControl()))
        XCTAssertFalse(workspace.exists("out/other.txt"))
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }

    func testEditingDocumentCopyDoesNotChangeSubsequentPreview() throws {
        var session: ArchiveMemberSession? = try ArchiveMemberSession(archive: archive())
        let copy = try session!.documentCopy(for: "other.txt")
        try Data("edited".utf8).write(to: copy)
        let preview = try session!.fileURL(for: "other.txt")
        XCTAssertEqual(try String(contentsOf: preview, encoding: .utf8), "not selected")
        session = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }
}
