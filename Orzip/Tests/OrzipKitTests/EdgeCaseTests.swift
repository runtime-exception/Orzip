import Darwin
import Foundation
import XCTest
@testable import OrzipKit

/// Extra robustness cases aligned with the tester's edge-case matrix (EX-01 … EX-11).
final class EdgeCaseTests: XCTestCase {
    private var workspace: TestWorkspace!

    override func setUpWithError() throws {
        workspace = try TestWorkspace()
    }

    override func tearDownWithError() throws {
        workspace = nil
    }

    // MARK: - EX-02 empty archives

    func testEmptyZipListAndExtract() throws {
        let script = "import zipfile\nzipfile.ZipFile('empty.zip', 'w').close()\n"
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let list = runOrzip(["list", workspace.path("empty.zip")])
        XCTAssertEqual(list.code, 0)
        XCTAssertEqual(list.stdout, "")
        XCTAssertEqual(list.stderr, "")

        let extract = runOrzip(["extract", workspace.path("empty.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(extract.code, 0)
        XCTAssertEqual(extract.stdout, "extracted=0 skipped=0 renamed=0 failed=0\n")
        XCTAssertEqual(extract.stderr, "")
        XCTAssertEqual(workspace.entries("out"), [])
    }

    func testEmptyTarListAndExtract() throws {
        let script = "import tarfile\ntarfile.open('empty.tar', 'w').close()\n"
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let list = runOrzip(["list", workspace.path("empty.tar")])
        XCTAssertEqual(list.code, 0)
        XCTAssertEqual(list.stdout, "")

        let extract = runOrzip(["extract", workspace.path("empty.tar"), "-o", workspace.path("out")])
        XCTAssertEqual(extract.code, 0)
        XCTAssertEqual(extract.stdout, "extracted=0 skipped=0 renamed=0 failed=0\n")
        XCTAssertEqual(workspace.entries("out"), [])
    }

    // MARK: - EX-01 / EX-03 TSV escaping and ordering

    func testTSVEscapesSpecialEntryNamesAndKeepsOrder() throws {
        let script = """
        import zipfile
        with zipfile.ZipFile('weird.zip', 'w') as z:
            z.writestr('z.txt', 'z')
            z.writestr('tab\\tname.txt', 'a')
            z.writestr('a.txt', 'a')
            z.writestr('back\\\\slash.txt', 'b')
            z.writestr('new\\nline.txt', 'c')
            z.writestr('m.txt', 'm')
        """
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let list = runOrzip(["list", workspace.path("weird.zip")])
        XCTAssertEqual(list.code, 0)
        let lines = list.stdoutLines
        XCTAssertEqual(lines.count, 6)
        for line in lines {
            XCTAssertEqual(line.components(separatedBy: "\t").count, 3)
        }
        XCTAssertEqual(lines[1].components(separatedBy: "\t")[0], "tab\\tname.txt")
        XCTAssertEqual(lines[3].components(separatedBy: "\t")[0], "back\\\\slash.txt")
        XCTAssertEqual(lines[4].components(separatedBy: "\t")[0], "new\\nline.txt")
        XCTAssertTrue(list.stderr.contains("escaped control characters"))

        // Archive order is preserved (no sorting): z.txt before a.txt.
        let names = lines.map { $0.components(separatedBy: "\t")[0] }
        XCTAssertEqual(names.first, "z.txt")
        XCTAssertEqual(names[2], "a.txt")
        XCTAssertEqual(names.last, "m.txt")
    }

    // MARK: - EX-04 corrupt / truncated archives

    func testCorruptCRCAndTruncatedArchivesMapToCorruptArchive() throws {
        try workspace.write("a.txt", "hello world")
        try workspace.createZip("good.zip", entries: ["a.txt"])

        let corruptScript = """
        import struct
        data = bytearray(open('good.zip', 'rb').read())
        nlen = struct.unpack('<H', data[26:28])[0]
        elen = struct.unpack('<H', data[28:30])[0]
        offset = 30 + nlen + elen
        data[offset] = data[offset] ^ 0xFF
        open('crc.zip', 'wb').write(data)
        open('trunc.zip', 'wb').write(bytes(data[:20]))
        """
        let created = try TestTools.run("python3", ["-c", corruptScript], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let corrupt = runOrzip(["extract", workspace.path("crc.zip"), "-o", workspace.path("oc")])
        XCTAssertEqual(corrupt.code, 4)
        XCTAssertTrue(corrupt.stderr.contains("error[4]"))
        XCTAssertEqual(corrupt.stdout, "")
        XCTAssertFalse(workspace.exists("oc"))

        let truncatedList = runOrzip(["list", workspace.path("trunc.zip")])
        XCTAssertEqual(truncatedList.code, 4)
        let truncatedExtract = runOrzip(["extract", workspace.path("trunc.zip"), "-o", workspace.path("ot")])
        XCTAssertEqual(truncatedExtract.code, 4)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - EX-05 / EX-11 destination and input errors

    func testDestinationIsFileAndInputErrors() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("f.zip", entries: ["a.txt"])
        try workspace.write("destfile", "old")

        let destinationIsFile = runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("destfile")])
        XCTAssertEqual(destinationIsFile.code, 7)
        XCTAssertEqual(workspace.contents("destfile"), "old")

        let directoryInput = runOrzip(["list", workspace.path("src")])
        XCTAssertEqual(directoryInput.code, 7)

        let missingInput = runOrzip(["list", workspace.path("missing.zip")])
        XCTAssertEqual(missingInput.code, 7)

        let unreadable = workspace.url("noread.zip")
        try FileManager.default.copyItem(at: workspace.url("f.zip"), to: unreadable)
        chmod(unreadable.path, 0o000)
        defer { chmod(unreadable.path, 0o644) }
        let unreadableResult = runOrzip(["list", unreadable.path])
        XCTAssertEqual(unreadableResult.code, 7)
    }

    // MARK: - EX-06 usage matrix

    func testUsageMatrix() throws {
        try workspace.mkdir("src")
        try workspace.write("src/a.txt", "x")

        XCTAssertEqual(runOrzip(["extract", workspace.path("x.zip")]).code, 2) // missing -o
        XCTAssertEqual(runOrzip(["list", workspace.path("x.zip"), "--7zz"]).code, 2) // missing value
        XCTAssertEqual(runOrzip(["extract", "a.zip", "-o", "d", "--conflict", "bogus"]).code, 2)
        XCTAssertEqual(runOrzip(["create", workspace.path("out.zip")]).code, 2) // missing inputs
        XCTAssertEqual(runOrzip(["create", workspace.path("out.rar"), workspace.path("src")]).code, 3)
        XCTAssertEqual(runOrzip(["search", workspace.path("x.zip")]).code, 2) // missing query
        XCTAssertEqual(runOrzip(["list", "a.zip", "--bogus"]).code, 2)
        XCTAssertEqual(runOrzip(["search", "a.zip", "q", "extra"]).code, 2)
        XCTAssertEqual(runOrzip(["create", workspace.path("o.zip"), workspace.path("src"), "--level", "99"]).code, 2)
    }

    // MARK: - EX-07 tar.bz2 / tar.xz

    func testTarBzip2AndTarXz() throws {
        try workspace.write("src/a.txt", "hello")
        try workspace.createTar("plain.tar", entries: ["src"])
        let script = """
        import bz2, lzma
        data = open('plain.tar', 'rb').read()
        open('t.tar.bz2', 'wb').write(bz2.compress(data))
        open('t.tar.xz', 'wb').write(lzma.compress(data))
        """
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        for archive in ["t.tar.bz2", "t.tar.xz"] {
            let list = runOrzip(["list", workspace.path(archive)])
            XCTAssertEqual(list.code, 0, "\(archive): \(list.stderr)")
            XCTAssertTrue(list.stdout.contains("src/a.txt"))
            let destination = "out-\(archive)"
            let extract = runOrzip(["extract", workspace.path(archive), "-o", workspace.path(destination)])
            XCTAssertEqual(extract.code, 0, "\(archive): \(extract.stderr)")
            XCTAssertEqual(workspace.contents("\(destination)/src/a.txt"), "hello")
        }
    }

    // MARK: - EX-08 tar mtime precision

    func testTarMtimeHasUTCISO8601WithZeroSeconds() throws {
        try workspace.write("src/a.txt", "x")
        try workspace.createTar("t.tar", entries: ["src"])
        let list = runOrzip(["list", workspace.path("t.tar")])
        XCTAssertEqual(list.code, 0)
        for row in tsvRows(list.stdout) {
            XCTAssertNotNil(row[2].range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:00Z$"#,
                                         options: .regularExpression), "unexpected mtime \(row[2])")
        }
    }

    // MARK: - EX-09 zip64 (70k entries)

    func testZip64CentralDirectoryWithManyEntries() throws {
        let script = """
        import zipfile
        with zipfile.ZipFile('many.zip', 'w', zipfile.ZIP_STORED) as z:
            for i in range(70000):
                z.writestr('f%06d.txt' % i, 'x')
        """
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let list = runOrzip(["list", workspace.path("many.zip")])
        XCTAssertEqual(list.code, 0, list.stderr)
        let rows = tsvRows(list.stdout)
        XCTAssertEqual(rows.count, 70_000)
        XCTAssertEqual(rows.first?.first, "f000000.txt")
        XCTAssertEqual(rows.last?.first, "f069999.txt")
    }

    // MARK: - EX-10 encrypted DMG

    func testEncryptedDiskImageMapsToPassword() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil"), "hdiutil unavailable")
        try workspace.write("disc/README.txt", "readme")
        let create = try TestTools.run("/usr/bin/hdiutil",
                                       ["create", "-quiet", "-format", "UDZO", "-encryption", "-stdinpass",
                                        "-volname", "Enc", "-srcfolder", "disc", "enc.dmg"],
                                       cwd: workspace.root,
                                       stdin: Data("secret\n".utf8))
        try XCTSkipUnless(create.status == 0, "cannot create encrypted DMG fixture: \(create.stderr)")

        let list = runOrzip(["list", workspace.path("enc.dmg")])
        XCTAssertEqual(list.code, 5, list.stderr)
        XCTAssertTrue(list.stderr.contains("error[5]"))
        XCTAssertEqual(list.stdout, "")

        let extract = runOrzip(["extract", workspace.path("enc.dmg"), "-o", workspace.path("out")])
        XCTAssertEqual(extract.code, 5)
        XCTAssertFalse(workspace.exists("out"))
    }

    // MARK: - BUG-FR40-01: nested file inputs keep their relative structure

    private func withWorkingDirectory(_ directory: URL, _ body: () -> Void) {
        let previous = FileManager.default.currentDirectoryPath
        _ = FileManager.default.changeCurrentDirectoryPath(directory.path)
        defer { _ = FileManager.default.changeCurrentDirectoryPath(previous) }
        body()
    }

    func testCreateNestedFileInputPreservesRelativeStructure() throws {
        try workspace.write("sub/plain.txt", "y")
        withWorkingDirectory(workspace.root) {
            let create = runOrzip(["create", "plain.zip", "sub/plain.txt"])
            XCTAssertEqual(create.code, 0, create.stderr)
            XCTAssertTrue(workspace.exists("plain.zip"))

            let list = runOrzip(["list", "plain.zip"])
            XCTAssertEqual(list.code, 0)
            let paths = tsvRows(list.stdout).map { $0[0] }
            XCTAssertTrue(paths.contains("sub/plain.txt"), "entries: \(paths)")

            let extract = runOrzip(["extract", "plain.zip", "-o", "out"])
            XCTAssertEqual(extract.code, 0, extract.stderr)
            XCTAssertEqual(workspace.contents("out/sub/plain.txt"), "y")
        }
    }

    func testCreateMultipleNestedInputsPreserveStructure() throws {
        try workspace.write("a/one.txt", "1")
        try workspace.write("b/two.txt", "2")
        withWorkingDirectory(workspace.root) {
            let create = runOrzip(["create", "multi.zip", "a/one.txt", "b/two.txt"])
            XCTAssertEqual(create.code, 0, create.stderr)
            let list = runOrzip(["list", "multi.zip"])
            let paths = Set(tsvRows(list.stdout).map { $0[0] })
            XCTAssertEqual(paths, ["a/one.txt", "b/two.txt"])
        }
    }

    // MARK: - BUG-FR31-01: duplicate entries inside one archive

    func testBatchDuplicateEntriesFollowRenamePolicy() throws {
        let script = """
        import warnings, zipfile
        with warnings.catch_warnings():
            warnings.simplefilter('ignore')
            with zipfile.ZipFile('dup.zip', 'w') as z:
                z.writestr('dup.txt', 'first')
                z.writestr('dup.txt', 'second')
        """
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let extract = runOrzip(["extract", workspace.path("dup.zip"), "-o", workspace.path("dest")])
        XCTAssertEqual(extract.code, 0, extract.stderr)
        XCTAssertEqual(extract.stdout, "extracted=2 skipped=0 renamed=1 failed=0\n")
        XCTAssertEqual(workspace.entries("dest").sorted(), ["dup (1).txt", "dup.txt"])
        XCTAssertEqual(workspace.contents("dest/dup.txt"), "second")
        XCTAssertEqual(workspace.contents("dest/dup (1).txt"), "second")
    }

    func testBatchDuplicateEntriesFollowOverwritePolicy() throws {
        let script = """
        import warnings, zipfile
        with warnings.catch_warnings():
            warnings.simplefilter('ignore')
            with zipfile.ZipFile('dup.zip', 'w') as z:
                z.writestr('dup.txt', 'first')
                z.writestr('dup.txt', 'second')
        """
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let extract = runOrzip(["extract", workspace.path("dup.zip"), "-o", workspace.path("dest"),
                                "--conflict", "overwrite"])
        XCTAssertEqual(extract.code, 0, extract.stderr)
        XCTAssertEqual(extract.stdout, "extracted=2 skipped=0 renamed=0 failed=0\n")
        XCTAssertEqual(workspace.entries("dest"), ["dup.txt"])
    }

    // MARK: - FR-22 non-UTF-8 ZIP names

    func testNonUTF8ZipNamesAreReplacedWithWarning() throws {
        let script = """
        import struct, zlib
        name = '中文.txt'.encode('gbk')  # raw GBK bytes, no UTF-8 flag
        data = b'x'
        crc = zlib.crc32(data) & 0xffffffff
        local = struct.pack('<IHHHHHIIIHH', 0x04034b50, 20, 0, 0, 0, 0, crc, len(data), len(data), len(name), 0) + name + data
        central = struct.pack('<IHHHHHHIIIHHHHHII', 0x02014b50, 20, 20, 0, 0, 0, 0, crc, len(data), len(data), len(name), 0, 0, 0, 0, 0, 0) + name
        eocd = struct.pack('<IHHHHIIH', 0x06054b50, 0, 0, 1, 1, len(central), len(local), 0)
        open('gbk.zip', 'wb').write(local + central + eocd)
        """
        let created = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(created.status, 0, created.stderr)

        let list = runOrzip(["list", workspace.path("gbk.zip")])
        XCTAssertEqual(list.code, 0)
        XCTAssertTrue(list.stdout.contains("\u{FFFD}"))
        XCTAssertTrue(list.stderr.contains("not valid UTF-8"))
    }

    // MARK: - FR-65 no shell interpretation

    func testShellMetacharactersInFilenamesAreLiteral() throws {
        try workspace.write("a;b.txt", "x")
        try workspace.write("c$(d).txt", "y")
        try workspace.createZip("meta.zip", entries: ["a;b.txt", "c$(d).txt"])
        let extract = runOrzip(["extract", workspace.path("meta.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(extract.code, 0, extract.stderr)
        XCTAssertEqual(workspace.contents("out/a;b.txt"), "x")
        XCTAssertEqual(workspace.contents("out/c$(d).txt"), "y")
    }
}

extension EdgeCaseTests {
    func testArchiveRegressionDOSUTF8Zip() throws {
        let script = """
        import zipfile
        with zipfile.ZipFile('templates.zip', 'w') as z:
            entry = zipfile.ZipInfo('商家拒绝退款提醒.xls')
            entry.create_system = 0
            z.writestr(entry, b'template')
        """
        let fixture = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(fixture.status, 0, fixture.stderr)
        let result = runOrzip(["extract", workspace.path("templates.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(result.code, 0, result.stderr)
        XCTAssertEqual(workspace.contents("out/商家拒绝退款提醒.xls"), "template")

        try workspace.write("protected.txt", "encrypted content")
        try workspace.createZip("templates.zip", entries: ["protected.txt"], extraArguments: ["-P", "test-secret"])
        let encrypted = ["--verbose", "extract", workspace.path("templates.zip"), "-o", workspace.path("locked")]
        XCTAssertEqual(runOrzip(encrypted).code, 5)
        XCTAssertEqual(runOrzip(encrypted + ["--password", "wrong"]).code, 5)
        XCTAssertFalse(workspace.exists("locked"))
        let unlocked = runOrzip(encrypted + ["--password", "test-secret"])
        XCTAssertEqual(unlocked.code, 0, unlocked.stderr)
        XCTAssertFalse(unlocked.stderr.contains("test-secret"))
        XCTAssertEqual(workspace.contents("locked/商家拒绝退款提醒.xls"), "template")
        XCTAssertEqual(workspace.contents("locked/protected.txt"), "encrypted content")
    }

    func testArchiveRegressionSplitConflictKeepsAllExistingVolumes() throws {
        try workspace.writeData("large", Data(repeating: 42, count: 2_300_000))
        try workspace.write("bundle.z02", "previous volume")
        let result = runOrzip(["create", workspace.path("bundle.zip"), workspace.path("large"),
                               "--level", "0", "--split", "1"])
        XCTAssertEqual(result.code, 7)
        XCTAssertTrue(workspace.contents("bundle.z02") == "previous volume")
        XCTAssertFalse(workspace.exists("bundle.z01"))
        XCTAssertFalse(workspace.exists("bundle.zip"))
    }

    func testArchiveRegressionIndependentCreationOutput() throws {
        try workspace.write("previous.txt", "old")
        try workspace.write("new.txt", "current")
        let stale = ".backup.zip.orzip-partial.zip"
        try workspace.createZip(stale, entries: ["previous.txt"])
        let result = runOrzip(["create", workspace.path("backup.zip"), workspace.path("new.txt")])
        XCTAssertEqual(result.code, 0, result.stderr)
        XCTAssertEqual(tsvRows(runOrzip(["list", workspace.path("backup.zip")]).stdout).map { $0[0] }, ["new.txt"])
        XCTAssertTrue(workspace.exists(stale))
    }

    func testArchiveRegressionUnwritableSubdirectory() throws {
        try XCTSkipIf(isRootUser(), "requires unprivileged filesystem permissions")
        try workspace.mkdir("out/folder")
        let parent = workspace.path("out/folder")
        XCTAssertEqual(chmod(parent, 0o555), 0)
        defer { chmod(parent, 0o755) }
        try workspace.createPythonZip("nested.zip", entries: [("folder/sub/file.txt", "hello")])
        let args = ["extract", workspace.path("nested.zip"), "-o", workspace.path("out")]
        XCTAssertEqual(runOrzip(args).code, 7)
        try workspace.createPythonZip("nested.zip", entries: [("folder/sub/file.txt", "hello"), ("good.txt", "ok")])
        let partial = runOrzip(args)
        XCTAssertEqual(partial.code, 9)
        XCTAssertEqual(partial.stdout, "extracted=1 skipped=0 renamed=0 failed=1\n")
        XCTAssertEqual(workspace.contents("out/good.txt"), "ok")
    }

    func testArchiveRegressionTarOwnerWithSpaces() throws {
        let script = """
        import tarfile, io
        with tarfile.open('owners.tar', 'w') as f:
            item = tarfile.TarInfo('hello.txt')
            item.size = 2
            item.uname, item.gname = 'Build Team', 'Build Group'
            f.addfile(item, io.BytesIO(b'hi'))
        """
        let fixture = try TestTools.run("python3", ["-c", script], cwd: workspace.root)
        XCTAssertEqual(fixture.status, 0, fixture.stderr)
        let result = runOrzip(["extract", workspace.path("owners.tar"), "-o", workspace.path("out")])
        XCTAssertEqual(result.code, 0, result.stderr)
        XCTAssertEqual(workspace.contents("out/hello.txt"), "hi")
    }

    func testArchiveRegressionCaseConflictUsesVolumeSemantics() throws {
        try workspace.write("out/report.txt", "original")
        try workspace.write("out/report (1).txt", "previous")
        let sameFile = workspace.exists("out/Report.txt")
        try workspace.createPythonZip("report.zip", entries: [("Report.txt", "incoming")])
        let result = runOrzip(["extract", workspace.path("report.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(result.code, 0, result.stderr)
        XCTAssertEqual(workspace.contents("out/report.txt"), "original")
        XCTAssertEqual(workspace.contents("out/report (1).txt"), "previous")
        XCTAssertEqual(workspace.contents(sameFile ? "out/Report (2).txt" : "out/Report.txt"), "incoming")
    }
}
