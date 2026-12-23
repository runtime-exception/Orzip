import Darwin
import Foundation
import XCTest
@testable import OrzipKit

final class PathSafetyValidatorTests: XCTestCase {
    // MARK: - Malicious entry-name sample set (must reject 100%)

    func testRejectsMaliciousEntryNames() {
        let malicious = [
            "/etc/passwd",
            "/abs.txt",
            "../evil.txt",
            "..",
            "a/../../b",
            "a/../b",
            "..\\evil.txt",
            "C:\\Windows\\system32\\evil.dll",
            "c:/temp/evil",
            "",
            "file\u{0}name",
            "./../x",
        ]
        for name in malicious {
            XCTAssertNotNil(PathSafetyValidator.checkEntryName(name), "expected rejection for \(String(reflecting: name))")
        }
    }

    func testAcceptsSafeEntryNames() {
        let safe = [
            "a.txt",
            "d/b.txt",
            "./a.txt",
            "中文 目录/报告.txt",
            "a/./b.txt",
            "._AppleDouble",
            "name with spaces.txt",
        ]
        for name in safe {
            XCTAssertNil(PathSafetyValidator.checkEntryName(name), "expected acceptance for \(String(reflecting: name))")
        }
    }

    func testRejectsSpecialFileEntries() {
        let entries = [
            ArchiveEntry(path: "dev/null", kind: .special),
            ArchiveEntry(path: "pipe", kind: .special),
        ]
        let violations = PathSafetyValidator.checkEntries(entries)
        XCTAssertEqual(violations.count, 2)
        XCTAssertTrue(violations.allSatisfy { if case .specialFile = $0 { return true }; return false })
    }

    func testRejectsEscapingSymlinkEntries() {
        let escaping = ArchiveEntry(path: "d/link", kind: .symlink, linkTarget: "/etc/passwd")
        let escapingRelative = ArchiveEntry(path: "link", kind: .symlink, linkTarget: "../outside")
        let good = ArchiveEntry(path: "d/link", kind: .symlink, linkTarget: "../target.txt")
        let goodAbsoluteLooking = ArchiveEntry(path: "d/link", kind: .symlink, linkTarget: "sibling.txt")

        var violations = PathSafetyValidator.checkEntries([escaping])
        XCTAssertEqual(violations.count, 1)
        if case .symlinkEscape(let path, let target) = violations[0] {
            XCTAssertEqual(path, "d/link")
            XCTAssertEqual(target, "/etc/passwd")
        } else {
            XCTFail("expected symlinkEscape")
        }

        violations = PathSafetyValidator.checkEntries([escapingRelative])
        XCTAssertEqual(violations.count, 1)

        XCTAssertTrue(PathSafetyValidator.checkEntries([good]).isEmpty)
        XCTAssertTrue(PathSafetyValidator.checkEntries([goodAbsoluteLooking]).isEmpty)
    }

    func testRejectsEscapingHardlinkEntries() {
        XCTAssertFalse(PathSafetyValidator.checkEntries([ArchiveEntry(path: "h", kind: .hardlink, linkTarget: "/etc/passwd")]).isEmpty)
        XCTAssertFalse(PathSafetyValidator.checkEntries([ArchiveEntry(path: "h", kind: .hardlink, linkTarget: "../../outside")]).isEmpty)
        XCTAssertTrue(PathSafetyValidator.checkEntries([ArchiveEntry(path: "h", kind: .hardlink, linkTarget: "real.txt")]).isEmpty)
    }

    // MARK: - Materialized tree validation

    func testValidatesSafeTree() throws {
        let workspace = try TestWorkspace()
        try workspace.write("staging/a.txt", "hello")
        try workspace.mkdir("staging/d")
        try workspace.write("staging/d/b.txt", "x")
        try workspace.symlink("staging/d/link", to: "b.txt")
        let violations = PathSafetyValidator.validateExtractedTree(at: workspace.url("staging"))
        XCTAssertTrue(violations.isEmpty, "unexpected violations: \(violations)")
    }

    func testDetectsEscapingSymlinkInTree() throws {
        let workspace = try TestWorkspace()
        try workspace.mkdir("staging")
        try workspace.symlink("staging/evil", to: "/etc/passwd")
        try workspace.write("staging/ok.txt", "ok")
        let violations = PathSafetyValidator.validateExtractedTree(at: workspace.url("staging"))
        XCTAssertEqual(violations.count, 1)
        if case .symlinkEscape(let path, let target) = violations[0] {
            XCTAssertEqual(path, "evil")
            XCTAssertEqual(target, "/etc/passwd")
        } else {
            XCTFail("expected symlinkEscape, got \(violations)")
        }
    }

    func testDetectsSpecialFilesInTree() throws {
        let workspace = try TestWorkspace()
        try workspace.mkdir("staging")
        let fifoPath = workspace.path("staging/named_pipe")
        XCTAssertEqual(mkfifo(fifoPath, 0o644), 0, "mkfifo failed")
        let violations = PathSafetyValidator.validateExtractedTree(at: workspace.url("staging"))
        XCTAssertEqual(violations.count, 1)
        if case .specialFile(let path) = violations[0] {
            XCTAssertEqual(path, "named_pipe")
        } else {
            XCTFail("expected specialFile")
        }
    }

    func testDetectsHardlinkOutsideTree() throws {
        let workspace = try TestWorkspace()
        try workspace.mkdir("staging")
        try workspace.write("outside.txt", "secret")
        try FileManager.default.linkItem(at: workspace.url("outside.txt"),
                                         to: workspace.url("staging/inside.txt"))
        let violations = PathSafetyValidator.validateExtractedTree(at: workspace.url("staging"))
        XCTAssertEqual(violations.count, 1)
        if case .hardlinkEscape(let path) = violations[0] {
            XCTAssertEqual(path, "inside.txt")
        } else {
            XCTFail("expected hardlinkEscape, got \(violations)")
        }
    }

    func testDetectsDeviceNodes() throws {
        try XCTSkipIf(!isRootUser(), "creating device nodes requires root")
    }
}
