import Foundation
import XCTest
@testable import OrzipKit

/// Exercises the actual `.build/debug/orzip` executable (process-level contracts: stdout/stderr
/// separation, exit codes, SIGINT cleanup). Skipped when the binary has not been built yet.
final class CLIProcessTests: XCTestCase {
    private var workspace: TestWorkspace!
    private var binary: URL!

    override func setUpWithError() throws {
        workspace = try TestWorkspace()
        guard let located = Self.locateBinary() else {
            throw XCTSkip("orzip executable not built; run `swift build` first")
        }
        binary = located
    }

    override func tearDownWithError() throws {
        workspace = nil
        binary = nil
    }

    static func locateBinary() -> URL? {
        let testFile = URL(fileURLWithPath: #filePath)
        let packageRoot = testFile
            .deletingLastPathComponent() // OrzipKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Orzip
        let candidates = [
            packageRoot.appendingPathComponent(".build/debug/orzip"),
            packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/orzip"),
        ]
        if let override = ProcessInfo.processInfo.environment["ORZIP_CLI_PATH"] {
            let url = URL(fileURLWithPath: override)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func runBinary(_ arguments: [String],
                           cwd: URL? = nil,
                           environment: [String: String]? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["TZ"] = "UTC"
        env["LC_ALL"] = "C"
        if let environment {
            for (key, value) in environment { env[key] = value }
        }
        process.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self))
    }

    func testHelpAndVersionOnStdoutOnly() throws {
        let help = try runBinary(["--help"])
        XCTAssertEqual(help.status, 0)
        XCTAssertEqual(help.stdout.split(separator: "\n").first.map(String.init), "usage: orzip <command> [options]")
        XCTAssertEqual(help.stderr, "")

        let version = try runBinary(["--version"])
        XCTAssertEqual(version.status, 0)
        XCTAssertTrue(version.stdout.hasPrefix("orzip "))
        XCTAssertEqual(version.stderr, "")
    }

    func testUsageErrorIsStderrOnly() throws {
        let result = try runBinary(["bogus"])
        XCTAssertEqual(result.status, 2)
        XCTAssertEqual(result.stdout, "")
        XCTAssertTrue(result.stderr.hasPrefix("orzip: error[2] "))
    }

    func testUnsafeArchiveWritesNothingAndExits6() throws {
        try workspace.createPythonZip("evil.zip", entries: [
            (name: "ok.txt", contents: "ok"),
            (name: "../escape.txt", contents: "x"),
        ])
        let result = try runBinary(["extract", workspace.path("evil.zip"), "-o", workspace.path("dest")])
        XCTAssertEqual(result.status, 6)
        XCTAssertEqual(result.stdout, "")
        XCTAssertTrue(result.stderr.contains("error[6]"))
        XCTAssertFalse(workspace.exists("dest"))
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testInterruptCleansStagingDirectory() throws {
        // Build a moderately large stored archive so extraction is still running when we signal.
        let payload = workspace.url("payload.bin")
        let fileManager = FileManager.default
        fileManager.createFile(atPath: payload.path, contents: nil)
        let handle = try FileHandle(forWritingTo: payload)
        let chunk = Data(repeating: 0xAB, count: 1024 * 1024)
        for _ in 0..<200 {
            try handle.write(contentsOf: chunk)
        }
        try handle.close()
        let zip = try TestTools.run("/usr/bin/zip", ["-q", "-0", "big.zip", "payload.bin"], cwd: workspace.root)
        XCTAssertEqual(zip.status, 0, zip.stderr)

        let process = Process()
        process.executableURL = binary
        process.arguments = ["extract", workspace.path("big.zip"), "-o", workspace.path("out")]
        var env = ProcessInfo.processInfo.environment
        env["TZ"] = "UTC"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Deterministic window: once the staging directory exists the engine is about to write
        // 200 MB, so SIGINT lands mid-extraction instead of racing process startup/teardown.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, process.isRunning, workspace.orzipArtifacts().isEmpty {
            usleep(10_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGINT)
        }
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 130)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
        let published = workspace.entries("out").filter { $0.hasPrefix("payload") }
        XCTAssertTrue(published.isEmpty, "interrupted extraction must not publish partial files: \(published)")
    }
}
