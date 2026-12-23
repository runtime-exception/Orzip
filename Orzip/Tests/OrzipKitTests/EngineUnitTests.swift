import Foundation
import XCTest
@testable import OrzipKit

/// Injectable fake used to prove engines are decoupled from real processes (AC-23, FR-66).
final class FakeProcessRunner: ProcessRunning {
    struct Call {
        let executable: URL
        let arguments: [String]
        let currentDirectory: URL?
        let stdoutFile: URL?
    }

    private(set) var calls: [Call] = []
    var handler: ((Call) -> ProcessResult)?

    init(handler: ((Call) -> ProcessResult)? = nil) {
        self.handler = handler
    }

    func run(executable: URL,
             arguments: [String],
             currentDirectory: URL?,
             environment: [String: String]?,
             stdoutFile: URL?,
             timeout: TimeInterval?) throws -> ProcessResult {
        let call = Call(executable: executable,
                        arguments: arguments,
                        currentDirectory: currentDirectory,
                        stdoutFile: stdoutFile)
        calls.append(call)
        return handler?(call) ?? ProcessResult(status: 0)
    }

    func runStreaming(executable: URL,
                      arguments: [String],
                      currentDirectory: URL?,
                      environment: [String: String]?,
                      timeout: TimeInterval?,
                      onStdout: @escaping (Data) -> Void) throws -> ProcessResult {
        let call = Call(executable: executable,
                        arguments: arguments,
                        currentDirectory: currentDirectory,
                        stdoutFile: nil)
        calls.append(call)
        let result = handler?(call) ?? ProcessResult(status: 0)
        onStdout(result.stdout)
        return result
    }
}

final class EngineUnitTests: XCTestCase {
    private var workspace: TestWorkspace!

    override func setUpWithError() throws {
        workspace = try TestWorkspace()
    }

    override func tearDownWithError() throws {
        workspace = nil
    }

    func testCancelledMountedScanStillDetachesAndRemovesMountPoint() throws {
        let runner = FakeProcessRunner()
        let control = ArchiveOperationControl()
        let disk = DiskImageEngine(runner: runner, operation: control, hdiutil: SystemTool.hdiutil.url, format: .iso)
        var mount: URL?
        XCTAssertThrowsError(try disk.listEntries(archive: workspace.url("test.iso"), password: nil,
            onMounted: { url in
                mount = url
                try Data().write(to: url.appendingPathComponent("item"))
                control.cancel()
            }, emit: { _ in XCTFail("Must stop before emitting entries") })) { error in
                XCTAssertTrue(error is CancellationError)
            }
        XCTAssertEqual(runner.calls.map { $0.arguments.first }, ["attach", "detach"])
        let mountedURL = try XCTUnwrap(mount)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mountedURL.path))
    }

    func testCancellationCannotRaceWithPublication() throws {
        let cancelled = ArchiveOperationControl()
        XCTAssertTrue(cancelled.cancel())
        XCTAssertThrowsError(try cancelled.beginPublication())
        let publishing = ArchiveOperationControl()
        try publishing.beginPublication()
        XCTAssertFalse(publishing.cancel())
        XCTAssertFalse(publishing.isCancelled)
    }

    func testDigestCancellationStopsAtFirstChunk() throws {
        try workspace.writeData("test.bin", Data(repeating: 1, count: 3_145_728))
        var reads = 0
        XCTAssertThrowsError(try ArchiveMemberSession(archive: workspace.url("test.bin")) { bytes, total in
            XCTAssertLessThan(bytes, total)
            reads += 1
            throw CancellationError()
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(reads, 1)
    }

    // MARK: - ZIP native central directory

    func testZipEngineListsEntriesNatively() throws {
        try workspace.write("a.txt", "hello")
        try workspace.mkdir("d")
        try workspace.write("d/b.txt", "x")
        try workspace.createZip("f.zip", entries: ["a.txt", "d/b.txt"])

        let engine = ZipEngine(runner: FakeProcessRunner(),
                               zip: URL(fileURLWithPath: "/usr/bin/zip"),
                               unzip: URL(fileURLWithPath: "/usr/bin/unzip"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("f.zip"), password: nil) { entries.append($0) }
        XCTAssertEqual(entries.count, 2)
        let a = entries.first { $0.path == "a.txt" }
        let b = entries.first { $0.path == "d/b.txt" }
        XCTAssertEqual(a?.size, 5)
        XCTAssertEqual(a?.kind, .file)
        XCTAssertNotNil(a?.modified)
        XCTAssertEqual(b?.size, 1)
        XCTAssertEqual(a?.isEncrypted, false)
    }

    func testZipEngineDetectsEncryptionAndPassesPasswordToUnzip() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("pw.zip", entries: ["a.txt"], extraArguments: ["-P", "secret"])
        let fake = FakeProcessRunner()
        let engine = ZipEngine(runner: fake,
                               zip: URL(fileURLWithPath: "/usr/bin/zip"),
                               unzip: URL(fileURLWithPath: "/usr/bin/unzip"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("pw.zip"), password: nil) { entries.append($0) }
        XCTAssertEqual(entries.first?.isEncrypted, true)

        let staging = try makeStaging()
        try engine.extract(archive: workspace.url("pw.zip"), to: staging, entries: entries, password: "secret")
        XCTAssertEqual(fake.calls.count, 1)
        let arguments = fake.calls[0].arguments
        XCTAssertEqual(arguments.first, "-o")
        XCTAssertTrue(arguments.contains("-P"))
        XCTAssertTrue(arguments.contains("secret"))
        XCTAssertTrue(arguments.contains("-d"))
        XCTAssertEqual(fake.calls[0].executable.lastPathComponent, "unzip")
    }

    func testZipEngineMissingPasswordFailsBeforeRunningUnzip() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("pw.zip", entries: ["a.txt"], extraArguments: ["-P", "secret"])
        let fake = FakeProcessRunner()
        let engine = ZipEngine(runner: fake,
                               zip: URL(fileURLWithPath: "/usr/bin/zip"),
                               unzip: URL(fileURLWithPath: "/usr/bin/unzip"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("pw.zip"), password: nil) { entries.append($0) }
        XCTAssertThrowsError(try engine.extract(archive: workspace.url("pw.zip"),
                                                to: try makeStaging(),
                                                entries: entries,
                                                password: nil)) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .password)
        }
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testZipEngineMapsBadPasswordExitCode() throws {
        try workspace.write("a.txt", "hello")
        try workspace.createZip("pw.zip", entries: ["a.txt"], extraArguments: ["-P", "secret"])
        let fake = FakeProcessRunner { _ in ProcessResult(status: 82, stderr: Data("incorrect password".utf8)) }
        let engine = ZipEngine(runner: fake,
                               zip: URL(fileURLWithPath: "/usr/bin/zip"),
                               unzip: URL(fileURLWithPath: "/usr/bin/unzip"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("pw.zip"), password: "wrong") { entries.append($0) }
        XCTAssertThrowsError(try engine.extract(archive: workspace.url("pw.zip"),
                                                to: try makeStaging(),
                                                entries: entries,
                                                password: "wrong")) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .password)
        }
    }

    func testCorruptZipIsCorruptArchive() throws {
        try workspace.writeData("bad.zip", Data(repeating: 0x41, count: 128))
        let engine = ZipEngine(runner: FakeProcessRunner(),
                               zip: URL(fileURLWithPath: "/usr/bin/zip"),
                               unzip: URL(fileURLWithPath: "/usr/bin/unzip"))
        var entries: [ArchiveEntry] = []
        XCTAssertThrowsError(try engine.listEntries(archive: workspace.url("bad.zip"), password: nil) { entries.append($0) }) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .corruptArchive)
        }
    }

    // MARK: - tar listing parser

    func testTarVerboseLineParsing() throws {
        let directoryLine = "drwxr-xr-x  0 yangbao staff       0 Nov  4 08:44 src/"
        let fileLine = "-rw-r--r--  0 yangbao staff       5 Nov  4 08:44 src/a b.txt"
        let symlinkLine = "lrwxr-xr-x  0 yangbao staff       0 Nov  4 08:44 src/link -> a.txt"
        let hardlinkLine = "hrw-r--r--  0 yangbao staff       0 Nov  4 08:44 hard.txt link to real.txt"
        let oldLine = "-rw-r--r--  0 yangbao staff       1 Jan  2  2020 old.txt"
        let deviceLine = "crw-rw-rw-  0 root wheel    0,   0 Nov  4 08:44 dev/null"
        let fifoLine = "prw-r--r--  0 yangbao staff       0 Nov  4 08:44 pipe"

        let directory = try XCTUnwrap(TarVerboseParser.parse(directoryLine))
        XCTAssertEqual(directory.path, "src/")
        XCTAssertEqual(directory.kind, .directory)
        XCTAssertNil(directory.size)

        let file = try XCTUnwrap(TarVerboseParser.parse(fileLine))
        XCTAssertEqual(file.path, "src/a b.txt")
        XCTAssertEqual(file.size, 5)
        XCTAssertEqual(file.kind, .file)
        XCTAssertNotNil(file.modified)

        let symlink = try XCTUnwrap(TarVerboseParser.parse(symlinkLine))
        XCTAssertEqual(symlink.path, "src/link")
        XCTAssertEqual(symlink.kind, .symlink)
        XCTAssertEqual(symlink.linkTarget, "a.txt")

        let hardlink = try XCTUnwrap(TarVerboseParser.parse(hardlinkLine))
        XCTAssertEqual(hardlink.path, "hard.txt")
        XCTAssertEqual(hardlink.kind, .hardlink)
        XCTAssertEqual(hardlink.linkTarget, "real.txt")

        let old = try XCTUnwrap(TarVerboseParser.parse(oldLine))
        XCTAssertEqual(old.path, "old.txt")
        let year = Calendar(identifier: .gregorian).component(.year, from: try XCTUnwrap(old.modified))
        XCTAssertEqual(year, 2020)

        XCTAssertEqual(TarVerboseParser.parse(deviceLine)?.kind, .special)
        XCTAssertEqual(TarVerboseParser.parse(fifoLine)?.kind, .special)
        XCTAssertNil(TarVerboseParser.parse("this is not a tar listing line"))
    }

    func testTarStreamingParserHandlesChunkBoundaries() throws {
        let parser = TarVerboseParser(subject: "fixture.tgz", diagnostic: nil)
        var entries: [ArchiveEntry] = []
        parser.onEntry = { entries.append($0) }
        let text = """
        drwxr-xr-x  0 yangbao staff       0 Nov  4 08:44 d/
        -rw-r--r--  0 yangbao staff       3 Nov  4 08:44 d/a.txt
        -rw-r--r--  0 yangbao staff       2 Nov  4 08:44 d/中文.txt
        """
        let data = Data(text.utf8)
        // Feed byte-by-byte to prove line buffering across arbitrary chunk boundaries.
        for byte in data {
            parser.feed(Data([byte]))
        }
        parser.finish()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[1].path, "d/a.txt")
        XCTAssertEqual(entries[2].path, "d/中文.txt")
        XCTAssertEqual(parser.failedLines, 0)
    }

    func testTarEngineListUsesTarToolAndStreams() throws {
        let output = """
        drwxr-xr-x  0 yangbao staff       0 Nov  4 08:44 src/
        -rw-r--r--  0 yangbao staff       5 Nov  4 08:44 src/a.txt
        """
        let fake = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data(output.utf8)) }
        let engine = TarEngine(runner: fake, tar: URL(fileURLWithPath: "/usr/bin/tar"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("fixture.tgz"), password: nil) { entries.append($0) }
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[1].path, "src/a.txt")
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertEqual(fake.calls[0].executable.lastPathComponent, "tar")
        XCTAssertEqual(fake.calls[0].arguments.first, "-tvf")
    }

    func testIncompleteTarListingIsAnError() throws {
        let listing = "-rw-r--r--  0 0 0 5 Nov 4 08:44 good.txt\nunrecognized listing line\n"
        let fake = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data(listing.utf8)) }
        let engine = TarEngine(runner: fake, tar: URL(fileURLWithPath: "/usr/bin/tar"))
        XCTAssertThrowsError(try engine.listEntries(archive: workspace.url("fixture.tar"), password: nil) { _ in }) {
            XCTAssertEqual(($0 as? OrzipError)?.code, .corruptArchive)
        }
    }

    func testTarEngineMapsMissingFileToIOError() throws {
        let fake = FakeProcessRunner { _ in
            ProcessResult(status: 1, stderr: Data("tar: Cannot open foo: No such file or directory".utf8))
        }
        let engine = TarEngine(runner: fake, tar: URL(fileURLWithPath: "/usr/bin/tar"))
        var entries: [ArchiveEntry] = []
        XCTAssertThrowsError(try engine.listEntries(archive: workspace.url("missing.tar"), password: nil) { entries.append($0) }) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .ioError)
        }
    }

    // MARK: - 7zz engine (fake runner, no real 7zz required)

    func testSevenZipEngineParsesSltOutput() throws {
        let output = """
        7-Zip (z) 26.04 (arm64) : Copyright (c) 1999-2026 Igor Pavlov : 2026-06-25
        Scanning the drive for archives:
        1 file, 1234 bytes (2 KiB)

        Listing archive: sample.7z

        --
        Path = sample.7z
        Type = 7z
        Physical Size = 1234
        Headers Size = 100
        Method = LZMA2:24

        ----------
        Path = docs
        Size = 0
        Packed Size = 0
        Modified = 2026-11-04 16:40:00
        Attributes = D
        Folder = +

        Path = docs/文件.txt
        Size = 11
        Packed Size = 11
        Modified = 2026-11-04 16:41:02
        Attributes = A
        Folder = -

        Path = link
        Size = 0
        Modified = 2026-11-04 16:41:02
        Attributes = l
        Folder = -
        """
        let fake = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data(output.utf8)) }
        let engine = SevenZipEngine(runner: fake, sevenZip: URL(fileURLWithPath: "/fake/7zz"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("sample.7z"), password: nil) { entries.append($0) }
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].path, "docs")
        XCTAssertEqual(entries[0].kind, .directory)
        XCTAssertEqual(entries[1].path, "docs/文件.txt")
        XCTAssertEqual(entries[1].size, 11)
        XCTAssertNotNil(entries[1].modified)
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertEqual(fake.calls[0].arguments.prefix(3), ["l", "-slt", "-sccUTF-8"])
    }

    func testSevenZipEnginePasswordArgumentAndFailureMapping() throws {
        let fake = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data()) }
        let engine = SevenZipEngine(runner: fake, sevenZip: URL(fileURLWithPath: "/fake/7zz"))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("mhe.7z"), password: "secret") { entries.append($0) }
        XCTAssertTrue(fake.calls[0].arguments.contains("-psecret"))

        let failing = FakeProcessRunner { _ in
            ProcessResult(status: 2, stderr: Data("Cannot open encrypted archive. Wrong password?".utf8))
        }
        let failingEngine = SevenZipEngine(runner: failing, sevenZip: URL(fileURLWithPath: "/fake/7zz"))
        XCTAssertThrowsError(try failingEngine.listEntries(archive: workspace.url("mhe.7z"), password: nil) { entries.append($0) }) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .password)
        }
    }

    func testSevenZipPreflightMissingTool() {
        let provider = EngineProvider(dependencies: EngineDependencies(
            runner: FakeProcessRunner(),
            sevenZipOverride: nil,
            environment: environmentWithout7zz(),
            diagnostic: nil
        ))
        let detection = FormatDetection(format: .sevenZip, compression: nil, extensionMismatch: false, detectedByMagic: true)
        XCTAssertThrowsError(try provider.preflight(for: detection)) { error in
            guard let orzipError = error as? OrzipError else { return XCTFail("wrong error") }
            XCTAssertEqual(orzipError.code, .toolMissing)
            XCTAssertTrue(orzipError.message.contains("7zz"))
            XCTAssertTrue(orzipError.message.contains("ORZIP_7ZZ"))
            XCTAssertTrue(orzipError.message.contains("--7zz"))
        }
    }

    func testSevenZipOverridePrecedence() throws {
        // --7zz wins over ORZIP_7ZZ; invalid override is reported as missing tool.
        let provider = EngineProvider(dependencies: EngineDependencies(
            runner: FakeProcessRunner(),
            sevenZipOverride: "/nonexistent/7zz",
            environment: ["PATH": "/usr/bin:/bin", "ORZIP_7ZZ": "/also/nonexistent"],
            diagnostic: nil
        ))
        let detection = FormatDetection(format: .rar, compression: nil, extensionMismatch: false, detectedByMagic: true)
        XCTAssertThrowsError(try provider.preflight(for: detection)) { error in
            let orzipError = error as? OrzipError
            XCTAssertEqual(orzipError?.code, .toolMissing)
            XCTAssertTrue(orzipError?.message.contains("/nonexistent/7zz") ?? false)
        }
    }

    func testSingleStreamGzipSizeAndName() throws {
        try workspace.write("s.txt", "hello world")
        let result = try TestTools.runRaw("/usr/bin/gzip", ["-c", "s.txt"], cwd: workspace.root)
        try workspace.writeData("s.txt.gz", result.stdout)

        let fake = FakeProcessRunner()
        let engine = SingleStreamEngine(runner: fake, tool: .gzip(URL(fileURLWithPath: "/usr/bin/gzip")))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("s.txt.gz"), password: nil) { entries.append($0) }
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].path, "s.txt")
        XCTAssertEqual(entries[0].size, 11)
    }

    func testSingleStreamXzRequiresSevenZipInPreflight() {
        let provider = EngineProvider(dependencies: EngineDependencies(
            runner: FakeProcessRunner(),
            sevenZipOverride: nil,
            environment: environmentWithout7zz(),
            diagnostic: nil
        ))
        let detection = FormatDetection(format: .xz, compression: nil, extensionMismatch: false, detectedByMagic: true)
        XCTAssertThrowsError(try provider.preflight(for: detection)) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .toolMissing)
        }
    }

    func testGzipDecompressionUsesStdoutFile() throws {
        try workspace.write("s.txt", "hello world")
        let result = try TestTools.runRaw("/usr/bin/gzip", ["-c", "s.txt"], cwd: workspace.root)
        try workspace.writeData("s.txt.gz", result.stdout)
        let staging = try makeStaging()
        let fake = FakeProcessRunner { call in
            if let file = call.stdoutFile {
                try? Data("hello world".utf8).write(to: file)
            }
            return ProcessResult(status: 0)
        }
        let engine = SingleStreamEngine(runner: fake, tool: .gzip(URL(fileURLWithPath: "/usr/bin/gzip")))
        var entries: [ArchiveEntry] = []
        try engine.listEntries(archive: workspace.url("s.txt.gz"), password: nil) { entries.append($0) }
        try engine.extract(archive: workspace.url("s.txt.gz"), to: staging, entries: entries, password: nil)
        XCTAssertEqual(fake.calls.first?.arguments.first, "-dc")
        XCTAssertEqual(try String(contentsOf: staging.appendingPathComponent("s.txt"), encoding: .utf8), "hello world")
    }

    // MARK: - helpers

    private func makeStaging() throws -> URL {
        let url = workspace.url("staging-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

final class ProcessRunnerTests: XCTestCase {
    private var workspace: TestWorkspace!

    override func setUpWithError() throws {
        workspace = try TestWorkspace()
    }

    override func tearDownWithError() throws {
        workspace = nil
    }

    func testRunsWithArgvWithoutShell() throws {
        let runner = ProcessRunner()
        let result = try runner.run(executable: URL(fileURLWithPath: "/bin/echo"),
                                    arguments: ["hello", "$(touch PWNED)", "; rm -rf /"],
                                    currentDirectory: workspace.root,
                                    environment: nil,
                                    stdoutFile: nil,
                                    timeout: nil)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.stdoutText.contains("$(touch PWNED)"))
        XCTAssertTrue(result.stdoutText.contains("rm -rf /"))
        XCTAssertFalse(workspace.exists("PWNED"))
    }

    func testStreamingCollectsOutput() throws {
        let runner = ProcessRunner()
        final class Box { var data = Data() }
        let box = Box()
        let result = try runner.runStreaming(executable: URL(fileURLWithPath: "/bin/cat"),
                                             arguments: [workspace.write("input.txt", "streamed content").path],
                                             currentDirectory: nil,
                                             environment: nil,
                                             timeout: nil) { chunk in
            box.data.append(chunk)
        }
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(String(decoding: box.data, as: UTF8.self), "streamed content")
    }

    func testStdoutFileRedirection() throws {
        try workspace.write("input.txt", "to file")
        let runner = ProcessRunner()
        let destination = workspace.url("output.txt")
        let result = try runner.run(executable: URL(fileURLWithPath: "/bin/cat"),
                                    arguments: [workspace.path("input.txt")],
                                    currentDirectory: nil,
                                    environment: nil,
                                    stdoutFile: destination,
                                    timeout: nil)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "to file")
    }

    func testMissingExecutableThrowsToolMissing() {
        let runner = ProcessRunner()
        XCTAssertThrowsError(try runner.run(executable: URL(fileURLWithPath: "/nonexistent/tool"),
                                            arguments: [],
                                            currentDirectory: nil,
                                            environment: nil,
                                            stdoutFile: nil,
                                            timeout: nil)) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .toolMissing)
        }
    }

    func testTimeoutTerminatesProcess() throws {
        let runner = ProcessRunner()
        let start = Date()
        let result = try runner.run(executable: URL(fileURLWithPath: "/bin/sleep"),
                                    arguments: ["10"],
                                    currentDirectory: nil,
                                    environment: nil,
                                    stdoutFile: nil,
                                    timeout: 0.3)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(elapsed, 5.0)
    }

    func testToolLocatorFindsSystemTools() throws {
        let tools = try ToolLocator.require([.zip, .unzip, .tar, .hdiutil, .gzip, .bzip2, .zipinfo])
        XCTAssertEqual(tools.count, 7)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: tools[.zip]!.path))
    }

    func testStagingManagerCreatesPrivateUniqueDirectories() throws {
        let manager = StagingManager()
        let destination = workspace.url("dest")
        let first = try manager.createStagingDirectory(near: destination)
        let second = try manager.createStagingDirectory(near: destination)
        XCTAssertNotEqual(first.path, second.path)
        XCTAssertTrue(first.lastPathComponent.hasPrefix(".orzip-"))
        let attributes = try FileManager.default.attributesOfItem(atPath: first.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        manager.removeDirectory(first)
        manager.removeDirectory(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }
}
