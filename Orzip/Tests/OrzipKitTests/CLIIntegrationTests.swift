import Darwin
import Foundation
import XCTest
@testable import OrzipKit

/// End-to-end CLI behaviour exercised in-process against the real system tools.
final class CLIIntegrationTests: XCTestCase {
    private var workspace: TestWorkspace!

    override func setUpWithError() throws {
        workspace = try TestWorkspace()
        unsetenv("ORZIP_7ZZ")
    }

    override func tearDownWithError() throws {
        workspace = nil
    }

    // MARK: - AC-01 help / version / usage

    func testHelpVersionAndUsageErrors() {
        let help = runOrzip(["--help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertEqual(help.stdout.split(separator: "\n").first.map(String.init), "usage: orzip <command> [options]")
        for command in ["list", "extract", "create", "search"] {
            XCTAssertTrue(help.stdout.contains(command))
        }
        XCTAssertEqual(help.stderr, "")

        let shortHelp = runOrzip(["-h"])
        XCTAssertEqual(shortHelp.code, 0)

        let version = runOrzip(["--version"])
        XCTAssertEqual(version.code, 0)
        XCTAssertNotNil(version.stdout.trimmingCharacters(in: .newlines).range(of: #"^orzip [0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression))
        XCTAssertEqual(version.stderr, "")

        let bogus = runOrzip(["bogus"])
        XCTAssertEqual(bogus.code, 2)
        XCTAssertTrue(bogus.stderr.hasPrefix("orzip: error[2] "))
        XCTAssertEqual(bogus.stdout, "")

        let missingArgument = runOrzip(["list"])
        XCTAssertEqual(missingArgument.code, 2)
        XCTAssertTrue(missingArgument.stderr.hasPrefix("orzip: error[2] "))
        XCTAssertEqual(missingArgument.stdout, "")

        let noArguments = runOrzip([])
        XCTAssertEqual(noArguments.code, 2)
        XCTAssertTrue(noArguments.stderr.hasPrefix("orzip: error[2] "))
    }

    // MARK: - AC-02 format detection

    func testFormatDetectionByMagicAndExtension() throws {
        try workspace.write("f.txt", "x")
        try workspace.createTar("real.tar", entries: ["f.txt"])
        try FileManager.default.copyItem(at: workspace.url("real.tar"), to: workspace.url("fake.zip"))
        try workspace.writeData("x.bin", Data("garbage".utf8))
        try workspace.writeData("a.7z", Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 0]))

        let fakeZip = runOrzip(["list", workspace.path("fake.zip")])
        XCTAssertEqual(fakeZip.code, 0)
        XCTAssertEqual(tsvRows(fakeZip.stdout).first?.first, "f.txt")
        XCTAssertTrue(fakeZip.stderr.contains("does not match"))

        let garbage = runOrzip(["list", workspace.path("x.bin")])
        XCTAssertEqual(garbage.code, 3)
        XCTAssertTrue(garbage.stderr.contains("error[3]"))

        let sevenZip = runOrzip(["list", workspace.path("a.7z")], environment: environmentWithout7zz())
        XCTAssertEqual(sevenZip.code, 8)
        XCTAssertTrue(sevenZip.stderr.contains("7zz"))
        XCTAssertTrue(sevenZip.stderr.contains("ORZIP_7ZZ"))
        XCTAssertTrue(sevenZip.stderr.contains("--7zz"))
    }

    // MARK: - AC-03 list TSV

    func testListZipTSV() throws {
        try workspace.write("a.txt", "hello")
        try workspace.write("d/b.txt", "x")
        try workspace.createZip("f.zip", entries: ["a.txt", "d/b.txt"])
        let result = runOrzip(["list", workspace.path("f.zip")])
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stderr, "")
        let rows = tsvRows(result.stdout)
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertEqual(row.count, 3)
            XCTAssertNotNil(row[2].range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"#,
                                         options: .regularExpression))
        }
        XCTAssertEqual(findRow(rows, path: "a.txt")?[1], "5")
        XCTAssertEqual(findRow(rows, path: "d/b.txt")?[1], "1")
    }

    // MARK: - AC-04 single-stream gz / bz2

    func testSingleStreamGzipAndBzip2() throws {
        try workspace.write("s.txt", "hello world")
        let gz = try TestTools.runRaw("/usr/bin/gzip", ["-c", "s.txt"], cwd: workspace.root)
        try workspace.writeData("s.txt.gz", gz.stdout)
        let bz = try TestTools.runRaw("/usr/bin/bzip2", ["-c", "s.txt"], cwd: workspace.root)
        try workspace.writeData("s.txt.bz2", bz.stdout)

        let gzList = runOrzip(["list", workspace.path("s.txt.gz")])
        XCTAssertEqual(gzList.code, 0)
        let rows = tsvRows(gzList.stdout)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0][0], "s.txt")
        XCTAssertEqual(rows[0][1], "11")

        let gzExtract = runOrzip(["extract", workspace.path("s.txt.gz"), "-o", workspace.path("o1")])
        XCTAssertEqual(gzExtract.code, 0)
        XCTAssertEqual(workspace.contents("o1/s.txt"), "hello world")

        let bzExtract = runOrzip(["extract", workspace.path("s.txt.bz2"), "-o", workspace.path("o2")])
        XCTAssertEqual(bzExtract.code, 0)
        XCTAssertEqual(workspace.contents("o2/s.txt"), "hello world")
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-05 unicode / long names

    func testUnicodeAndLongNames() throws {
        try workspace.write("中文 目录/报告 2026.txt", "x")
        let longName = String(repeating: "长", count: 120) + ".txt"
        try workspace.write("中文 目录/\(longName)", "y")
        try workspace.createZip("z.zip", entries: ["中文 目录"])

        let list = runOrzip(["list", workspace.path("z.zip")])
        XCTAssertEqual(list.code, 0)
        XCTAssertTrue(list.stdout.contains("中文 目录/报告 2026.txt"))
        XCTAssertTrue(list.stdout.contains(longName))

        let extract = runOrzip(["extract", workspace.path("z.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(extract.code, 0)
        XCTAssertEqual(workspace.contents("out/中文 目录/报告 2026.txt"), "x")
        XCTAssertTrue(workspace.exists("out/中文 目录/\(longName)"))

        // Repeated extraction with the default rename policy must be deterministic.
        let second = runOrzip(["extract", workspace.path("z.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(second.code, 0)
        XCTAssertTrue(workspace.exists("out/中文 目录/报告 2026 (1).txt"))
    }

    // MARK: - AC-07 extract + summary

    func testExtractBasicAndSummary() throws {
        try workspace.write("a.txt", "hello")
        try workspace.write("d/b.txt", "x")
        try workspace.createZip("f.zip", entries: ["a.txt", "d/b.txt"])
        let result = runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stdout, "extracted=2 skipped=0 renamed=0 failed=0\n")
        XCTAssertEqual(workspace.contents("out/a.txt"), "hello")
        XCTAssertEqual(workspace.contents("out/d/b.txt"), "x")
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-08 conflict strategies

    func testConflictOverwriteSkipRename() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("f.zip", entries: ["a.txt"])

        // overwrite
        try workspace.mkdir("dest1")
        try workspace.write("dest1/a.txt", "OLD")
        let overwrite = runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("dest1"),
                                  "--conflict", "overwrite"])
        XCTAssertEqual(overwrite.code, 0)
        XCTAssertEqual(workspace.contents("dest1/a.txt"), "hello")
        XCTAssertEqual(overwrite.stdout, "extracted=1 skipped=0 renamed=0 failed=0\n")

        // skip
        try workspace.mkdir("dest2")
        try workspace.write("dest2/a.txt", "OLD")
        let skip = runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("dest2"),
                             "--conflict", "skip"])
        XCTAssertEqual(skip.code, 0)
        XCTAssertEqual(workspace.contents("dest2/a.txt"), "OLD")
        XCTAssertEqual(skip.stdout, "extracted=0 skipped=1 renamed=0 failed=0\n")

        // rename (default)
        try workspace.mkdir("dest3")
        try workspace.write("dest3/a.txt", "OLD")
        let rename = runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("dest3")])
        XCTAssertEqual(rename.code, 0)
        XCTAssertEqual(workspace.contents("dest3/a.txt"), "OLD")
        XCTAssertEqual(workspace.contents("dest3/a (1).txt"), "hello")
        XCTAssertEqual(rename.stdout, "extracted=1 skipped=0 renamed=1 failed=0\n")
    }

    // MARK: - AC-09 auxiliary filtering

    func testStripAuxiliaryFiles() throws {
        try workspace.createPythonZip("aux.zip", entries: [
            (name: "docs/a.txt", contents: "a"),
            (name: "__MACOSX/._a.txt", contents: "x"),
            (name: "docs/.DS_Store", contents: "x"),
            (name: "docs/Thumbs.db", contents: "x"),
            (name: "docs/desktop.ini", contents: "x"),
            (name: ".DS_Store", contents: "x"),
        ])
        let plain = runOrzip(["extract", workspace.path("aux.zip"), "-o", workspace.path("out")])
        XCTAssertEqual(plain.code, 0)
        XCTAssertEqual(plain.stdout, "extracted=6 skipped=0 renamed=0 failed=0\n")
        XCTAssertEqual(workspace.entries("out").sorted(), [".DS_Store", "__MACOSX", "docs"])

        let stripped = runOrzip(["extract", workspace.path("aux.zip"), "-o", workspace.path("out2"), "--strip-aux"])
        XCTAssertEqual(stripped.code, 0)
        XCTAssertEqual(stripped.stdout, "extracted=1 skipped=5 renamed=0 failed=0\n")
        XCTAssertEqual(workspace.entries("out2"), ["docs"])
        XCTAssertEqual(workspace.contents("out2/docs/a.txt"), "a")
    }

    // MARK: - AC-10 path traversal / absolute path rejection

    func testUnsafePathsRejectedAsWholeBatch() throws {
        try workspace.createPythonZip("evil.zip", entries: [
            (name: "ok.txt", contents: "ok"),
            (name: "../evil.txt", contents: "evil"),
            (name: "/abs.txt", contents: "abs"),
        ])
        let result = runOrzip(["extract", workspace.path("evil.zip"), "-o", workspace.path("dest")])
        XCTAssertEqual(result.code, 6)
        XCTAssertTrue(result.stderr.contains("error[6]"))
        XCTAssertTrue(result.stderr.contains("../evil.txt"))
        XCTAssertEqual(result.stdout, "")
        XCTAssertFalse(workspace.exists("dest/ok.txt"))
        XCTAssertFalse(workspace.exists("dest"))
        XCTAssertFalse(workspace.exists("evil.txt"))
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-11 symlink escape rejection

    func testSymlinkEscapesAreRejected() throws {
        try workspace.write("ok.txt", "ok")
        try workspace.symlink("evil_link", to: "/etc/passwd")
        try workspace.createTar("evil.tar", entries: ["ok.txt", "evil_link"])
        let evil = runOrzip(["extract", workspace.path("evil.tar"), "-o", workspace.path("d1")])
        XCTAssertEqual(evil.code, 6)
        XCTAssertFalse(workspace.exists("d1"))
        XCTAssertFalse(workspace.exists("d1/ok.txt"))
        XCTAssertFalse(workspace.exists("d1/evil_link"))

        try workspace.symlink("good_link", to: "ok.txt")
        try workspace.createTar("good.tar", entries: ["ok.txt", "good_link"])
        let good = runOrzip(["extract", workspace.path("good.tar"), "-o", workspace.path("d2")])
        XCTAssertEqual(good.code, 0)
        XCTAssertTrue(workspace.isSymlink("d2/good_link"))
        XCTAssertEqual(workspace.linkTarget("d2/good_link"), "ok.txt")
    }

    // MARK: - AC-12 passwords

    func testPasswordsAndRedaction() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("pw.zip", entries: ["a.txt"], extraArguments: ["-P", "secret"])

        let missing = runOrzip(["extract", workspace.path("pw.zip"), "-o", workspace.path("o1")])
        XCTAssertEqual(missing.code, 5)
        XCTAssertTrue(missing.stderr.lowercased().contains("password"))
        XCTAssertFalse(workspace.exists("o1"))

        let wrong = runOrzip(["extract", workspace.path("pw.zip"), "-o", workspace.path("o2"), "--password", "wrong"])
        XCTAssertEqual(wrong.code, 5)
        XCTAssertFalse(workspace.exists("o2"))

        let right = runOrzip(["extract", workspace.path("pw.zip"), "-o", workspace.path("o3"), "--password", "secret"])
        XCTAssertEqual(right.code, 0)
        XCTAssertEqual(workspace.contents("o3/a.txt"), "hello")

        let list = runOrzip(["list", workspace.path("pw.zip")])
        XCTAssertEqual(list.code, 0)

        for result in [missing, wrong, right, list] {
            XCTAssertFalse(result.stdout.contains("secret"))
            XCTAssertFalse(result.stderr.contains("secret"))
        }
    }

    // MARK: - AC-14 create zip

    func testCreateZip() throws {
        try workspace.write("src/a.txt", "data")
        try workspace.write("src/sub/b.txt", "x")
        try workspace.symlink("src/link", to: "a.txt")
        let create = runOrzip(["create", workspace.path("out.zip"), workspace.path("src")])
        XCTAssertEqual(create.code, 0, create.stderr)
        XCTAssertTrue(workspace.exists("out.zip"))

        let test = try TestTools.run("/usr/bin/unzip", ["-tq", "out.zip"], cwd: workspace.root)
        XCTAssertEqual(test.status, 0)

        let list = runOrzip(["list", workspace.path("out.zip")])
        XCTAssertEqual(list.code, 0)
        let paths = tsvRows(list.stdout).map { $0[0] }
        XCTAssertTrue(paths.contains("src/a.txt"))
        XCTAssertTrue(paths.contains("src/sub/b.txt"))
        XCTAssertTrue(paths.contains("src/sub/"))
        XCTAssertTrue(paths.contains("src/link"))

        var records: [ZipCentralRecord] = []
        try ZipCentralDirectoryReader.read(archive: workspace.url("out.zip")) { records.append($0) }
        XCTAssertEqual(records.first { $0.name == "src/link" }?.kind, .symlink)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-15 tar.gz creation and levels

    func testCreateTarGzLevels() throws {
        let payload = String(repeating: "abcd", count: 500_000)
        try workspace.write("big.txt", payload)
        try workspace.mkdir("src")
        try FileManager.default.copyItem(at: workspace.url("big.txt"), to: workspace.url("src/big.txt"))

        let level1 = runOrzip(["create", workspace.path("a.tgz"), workspace.path("src"), "--level", "1"])
        XCTAssertEqual(level1.code, 0, level1.stderr)
        let level9 = runOrzip(["create", workspace.path("b.tgz"), workspace.path("src"), "--level", "9"])
        XCTAssertEqual(level9.code, 0, level9.stderr)

        let tarList = try TestTools.run("/usr/bin/tar", ["-tzf", "a.tgz"], cwd: workspace.root)
        XCTAssertEqual(tarList.status, 0)

        let size1 = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: workspace.path("a.tgz"))[.size] as? NSNumber)?.intValue)
        let size9 = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: workspace.path("b.tgz"))[.size] as? NSNumber)?.intValue)
        XCTAssertLessThanOrEqual(size9, size1)

        let level0 = runOrzip(["create", workspace.path("c.tgz"), workspace.path("src"), "--level", "0"])
        XCTAssertEqual(level0.code, 2)
        XCTAssertFalse(workspace.exists("c.tgz"))

        XCTAssertEqual(runOrzip(["create", workspace.path("d.tgz"), workspace.path("src"), "--level", "10"]).code, 2)
        XCTAssertEqual(runOrzip(["create", workspace.path("e.tgz"), workspace.path("src"), "--level", "-1"]).code, 2)

        let extract = runOrzip(["extract", workspace.path("a.tgz"), "-o", workspace.path("oa")])
        XCTAssertEqual(extract.code, 0)
        XCTAssertEqual(workspace.contents("oa/src/big.txt"), payload)
    }

    // MARK: - AC-16 creation validation and atomicity

    func testCreateValidationAndAtomicity() throws {
        try workspace.mkdir("src")
        try workspace.write("src/a.txt", "x")

        let missingInput = runOrzip(["create", workspace.path("out.zip"), workspace.path("nope.txt")])
        XCTAssertEqual(missingInput.code, 7)
        XCTAssertFalse(workspace.exists("out.zip"))
        XCTAssertEqual(workspace.orzipArtifacts(), [])

        try workspace.write("exist.zip", "old")
        let before = try Data(contentsOf: workspace.url("exist.zip"))
        let exists = runOrzip(["create", workspace.path("exist.zip"), workspace.path("src")])
        XCTAssertEqual(exists.code, 7)
        XCTAssertEqual(try Data(contentsOf: workspace.url("exist.zip")), before)
        XCTAssertEqual(workspace.orzipArtifacts(), [])

        let inside = runOrzip(["create", workspace.path("src/out.zip"), workspace.path("src")])
        XCTAssertEqual(inside.code, 2)
        XCTAssertFalse(workspace.exists("src/out.zip"))

        let success = runOrzip(["create", workspace.path("ok.zip"), workspace.path("src")])
        XCTAssertEqual(success.code, 0)
        let permissions = try FileManager.default.attributesOfItem(atPath: workspace.path("ok.zip"))[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o644)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-17 source archive untouched

    func testSourceArchiveIsNeverModified() throws {
        try workspace.write("a.txt", "hello")
        try workspace.write("d/b.txt", "x")
        try workspace.createZip("f.zip", entries: ["a.txt", "d/b.txt"])
        let before = try Data(contentsOf: workspace.url("f.zip"))
        let beforeAttributes = try FileManager.default.attributesOfItem(atPath: workspace.path("f.zip"))
        let beforeEntries = workspace.entries()

        XCTAssertEqual(runOrzip(["list", workspace.path("f.zip")]).code, 0)
        XCTAssertEqual(runOrzip(["search", workspace.path("f.zip"), "a"]).code, 0)
        XCTAssertEqual(runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("out")]).code, 0)

        let after = try Data(contentsOf: workspace.url("f.zip"))
        let afterAttributes = try FileManager.default.attributesOfItem(atPath: workspace.path("f.zip"))
        XCTAssertEqual(before, after)
        XCTAssertEqual(beforeAttributes[.modificationDate] as? Date, afterAttributes[.modificationDate] as? Date)
        let afterEntries = workspace.entries()
        XCTAssertEqual(beforeEntries.filter { $0 != "out" }, afterEntries.filter { $0 != "out" })
    }

    // MARK: - AC-18 missing external tools

    func testMissingSevenZipTool() throws {
        try workspace.writeData("a.7z", Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 0]))
        let environment = environmentWithout7zz()

        let missing = runOrzip(["list", workspace.path("a.7z")], environment: environment)
        XCTAssertEqual(missing.code, 8)
        for token in ["7zz", "ORZIP_7ZZ", "--7zz"] {
            XCTAssertTrue(missing.stderr.contains(token), "stderr should mention \(token): \(missing.stderr)")
        }

        let badOverride = runOrzip(["list", workspace.path("a.7z"), "--7zz", "/nonexistent/7zz"],
                                   environment: environment)
        XCTAssertEqual(badOverride.code, 8)

        try workspace.writeData("s.txt.xz", Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]))
        let xz = runOrzip(["extract", workspace.path("s.txt.xz"), "-o", workspace.path("o")], environment: environment)
        XCTAssertEqual(xz.code, 8)
        XCTAssertFalse(workspace.exists("o"))

        try workspace.write("f.txt", "x")
        try workspace.createZip("f.zip", entries: ["f.txt"])
        let zipWorks = runOrzip(["list", workspace.path("f.zip")], environment: environment)
        XCTAssertEqual(zipWorks.code, 0)
    }

    // MARK: - AC-19 encrypted / split creation + verbose redaction

    func testEncryptedAndSplitCreation() throws {
        try workspace.writeData("big.bin", Data((0..<2_500_000).map { _ in UInt8.random(in: 0...255) }))

        let encrypted = runOrzip(["create", workspace.path("p.zip"), workspace.path("big.bin"),
                                  "--password", "secret"])
        XCTAssertEqual(encrypted.code, 0, encrypted.stderr)
        let goodPassword = try TestTools.run("/usr/bin/unzip", ["-P", "secret", "-tq", "p.zip"], cwd: workspace.root)
        XCTAssertEqual(goodPassword.status, 0)
        let badPassword = try TestTools.run("/usr/bin/unzip", ["-P", "wrong", "-tq", "p.zip"], cwd: workspace.root)
        XCTAssertNotEqual(badPassword.status, 0)

        let combined = runOrzip(["create", workspace.path("x.tgz"), workspace.path("big.bin"), "--password", "secret"])
        XCTAssertEqual(combined.code, 2)

        let verbose = runOrzip(["--verbose", "create", workspace.path("v.zip"), workspace.path("big.bin"),
                                "--password", "secret"])
        XCTAssertEqual(verbose.code, 0, verbose.stderr)
        XCTAssertTrue(verbose.stderr.contains("***"))
        XCTAssertFalse(verbose.stderr.contains("secret"))
        XCTAssertFalse(verbose.stdout.contains("secret"))

        let split = runOrzip(["create", workspace.path("split.zip"), workspace.path("big.bin"), "--split", "1"])
        XCTAssertEqual(split.code, 0, split.stderr)
        XCTAssertTrue(workspace.exists("split.z01"))
        XCTAssertTrue(workspace.exists("split.z02"))
        XCTAssertTrue(workspace.exists("split.zip"))
        for volume in ["split.z01", "split.z02"] {
            let size = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: workspace.path(volume))[.size] as? NSNumber)?.intValue)
            XCTAssertLessThanOrEqual(size, 1_048_576)
            XCTAssertGreaterThan(size, 0)
        }
        let splitList = runOrzip(["list", workspace.path("split.zip")])
        XCTAssertEqual(splitList.code, 0)
        XCTAssertEqual(tsvRows(splitList.stdout).first?.first, "big.bin")
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-20 DMG / ISO

    func testDiskImageListAndExtract() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil"), "hdiutil unavailable")
        try workspace.write("disc/README.txt", "readme")
        try workspace.write("disc/Docs/a.txt", "doc")

        let createDmg = try TestTools.run("/usr/bin/hdiutil",
                                          ["create", "-quiet", "-format", "UDZO", "-volname", "TestVol",
                                           "-srcfolder", "disc", "t.dmg"],
                                          cwd: workspace.root)
        XCTAssertEqual(createDmg.status, 0, createDmg.stderr)
        let createIso = try TestTools.run("/usr/bin/hdiutil",
                                          ["makehybrid", "-quiet", "-iso", "-joliet", "-o", "t.iso", "disc"],
                                          cwd: workspace.root)
        XCTAssertEqual(createIso.status, 0, createIso.stderr)

        let listDmg = runOrzip(["list", workspace.path("t.dmg")])
        XCTAssertEqual(listDmg.code, 0, listDmg.stderr)
        XCTAssertTrue(listDmg.stdout.contains("README.txt"))
        XCTAssertTrue(listDmg.stdout.contains("Docs/a.txt"))

        let extractDmg = runOrzip(["extract", workspace.path("t.dmg"), "-o", workspace.path("od")])
        XCTAssertEqual(extractDmg.code, 0, extractDmg.stderr)
        XCTAssertEqual(workspace.contents("od/README.txt"), "readme")
        XCTAssertEqual(workspace.contents("od/Docs/a.txt"), "doc")

        let listIso = runOrzip(["list", workspace.path("t.iso")])
        XCTAssertEqual(listIso.code, 0, listIso.stderr)
        XCTAssertTrue(listIso.stdout.contains("README.txt"))

        let extractIso = runOrzip(["extract", workspace.path("t.iso"), "-o", workspace.path("oi")])
        XCTAssertEqual(extractIso.code, 0, extractIso.stderr)
        XCTAssertEqual(workspace.contents("oi/README.txt"), "readme")

        let info = try TestTools.run("/usr/bin/hdiutil", ["info"])
        XCTAssertFalse(info.stdout.contains(workspace.path("od")))
        XCTAssertFalse(workspace.orzipArtifacts().contains { $0.contains("mnt") })
    }

    // MARK: - AC-21 create option combinations

    func testCreateCombinationErrors() throws {
        try workspace.mkdir("src")
        try workspace.write("src/a.txt", "x")

        XCTAssertEqual(runOrzip(["create", workspace.path("x.tgz"), workspace.path("src"), "--split", "1"]).code, 2)
        XCTAssertEqual(runOrzip(["create", workspace.path("x.zip"), workspace.path("src"), "--split", "0"]).code, 2)
        XCTAssertEqual(runOrzip(["create", workspace.path("x.tgz"), workspace.path("src"), "--password", "p"]).code, 2)

        let combo = runOrzip(["create", workspace.path("y.zip"), workspace.path("src"),
                              "--split", "1", "--level", "9"])
        XCTAssertEqual(combo.code, 0, combo.stderr)
        XCTAssertTrue(workspace.exists("y.zip"))
    }

    // MARK: - AC-22 command injection safety

    func testArchiveNamesAreNeverInterpretedByAShell() throws {
        let payloads = ["$(touch PWNED).txt", ";touch PWNED2;.txt", "`touch PWNED3`.txt"]
        try workspace.createPythonZip("inject.zip", entries: payloads.map { ($0, "x") })
        let result = runOrzip(["extract", workspace.path("inject.zip"), "-o", workspace.path("o")])
        XCTAssertEqual(result.code, 0, result.stderr)
        let names = workspace.entries("o")
        XCTAssertEqual(Set(names), Set(payloads))
        for marker in ["PWNED", "PWNED2", "PWNED3"] {
            XCTAssertFalse(workspace.exists(marker))
        }
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-24 partial publish failure

    func testPartialPublishFailureExitCode9() throws {
        try XCTSkipIf(isRootUser(), "permission-based partial failure is skipped as root")
        try workspace.write("ok.txt", "ok")
        try workspace.write("ro/a.txt", "x")
        try workspace.createZip("f2.zip", entries: ["ok.txt", "ro/a.txt"])
        try workspace.mkdir("dest/ro")
        chmod(workspace.path("dest/ro"), 0o555)
        defer { chmod(workspace.path("dest/ro"), 0o755) }

        let result = runOrzip(["extract", workspace.path("f2.zip"), "-o", workspace.path("dest"),
                               "--conflict", "overwrite"])
        XCTAssertEqual(result.code, 9)
        XCTAssertTrue(result.stdout.contains("failed=1"))
        XCTAssertEqual(workspace.contents("dest/ok.txt"), "ok")
        XCTAssertTrue(result.stderr.contains("error") || result.stderr.contains("warning"))
    }

    func testAllPublishFailuresExit7() throws {
        try XCTSkipIf(isRootUser(), "permission-based failure is skipped as root")
        try workspace.write("a.txt", "hello")
        try workspace.createZip("f.zip", entries: ["a.txt"])
        try workspace.mkdir("dest")
        chmod(workspace.path("dest"), 0o555)
        defer { chmod(workspace.path("dest"), 0o755) }

        let result = runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("dest"),
                               "--conflict", "overwrite"])
        XCTAssertEqual(result.code, 7)
        XCTAssertTrue(result.stderr.contains("error[7]"))
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    // MARK: - AC-25 search

    func testSearch() throws {
        try workspace.write("a.txt", "hello")
        try workspace.write("d/b.txt", "x")
        try workspace.write("中文.txt", "y")
        try workspace.createZip("f.zip", entries: ["a.txt", "d/b.txt", "中文.txt"])
        try workspace.write("src/中文.txt", "x")
        try workspace.createTar("f.tgz", entries: ["src"], gzip: true)

        let lower = runOrzip(["search", workspace.path("f.zip"), "a"])
        XCTAssertEqual(lower.code, 0)
        XCTAssertTrue(lower.stdoutLines.contains("a.txt"))

        let upper = runOrzip(["search", workspace.path("f.zip"), "A"])
        XCTAssertEqual(upper.code, 0)
        XCTAssertTrue(upper.stdoutLines.contains("a.txt"))

        let none = runOrzip(["search", workspace.path("f.zip"), "zzz"])
        XCTAssertEqual(none.code, 0)
        XCTAssertEqual(none.stdout, "")

        let empty = runOrzip(["search", workspace.path("f.zip"), ""])
        XCTAssertEqual(empty.code, 2)

        let tarSearch = runOrzip(["search", workspace.path("f.tgz"), "中文"])
        XCTAssertEqual(tarSearch.code, 0)
        XCTAssertTrue(tarSearch.stdoutLines.contains("src/中文.txt"))
    }

    // MARK: - AC-13 staging cleanup on success / failure

    func testStagingCleanedUpOnSuccessAndFailure() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("f.zip", entries: ["a.txt"])
        XCTAssertEqual(runOrzip(["extract", workspace.path("f.zip"), "-o", workspace.path("out")]).code, 0)
        XCTAssertEqual(workspace.orzipArtifacts(), [])

        try workspace.createPythonZip("evil.zip", entries: [("../x", "x")])
        XCTAssertEqual(runOrzip(["extract", workspace.path("evil.zip"), "-o", workspace.path("bad")]).code, 6)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
        XCTAssertFalse(workspace.exists("bad"))
    }

    // MARK: - AC-06 performance gate (opt-in)

    func testListPerformanceGate() throws {
        guard ProcessInfo.processInfo.environment["ORZIP_PERF"] == "1" else {
            throw XCTSkip("set ORZIP_PERF=1 to run the 1 GiB performance gate")
        }
        let payload = try TestTools.run("/bin/dd", ["if=/dev/zero", "of=payload.bin", "bs=1m", "count=1024"],
                                        cwd: workspace.root)
        XCTAssertEqual(payload.status, 0, payload.stderr)
        let zip = try TestTools.run("/usr/bin/zip", ["-q", "-0", "big.zip", "payload.bin"], cwd: workspace.root)
        XCTAssertEqual(zip.status, 0, zip.stderr)
        let start = Date()
        let result = runOrzip(["list", workspace.path("big.zip")])
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(tsvRows(result.stdout).count, 1)
        XCTAssertLessThan(elapsed, 10.0, "1 GiB zip listing took \(elapsed)s")
    }
}
