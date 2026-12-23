import Foundation
import XCTest
@testable import OrzipKit

struct CLIResult {
    let code: Int32
    let stdout: String
    let stderr: String

    var stdoutLines: [String] {
        stdout.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    var stderrLines: [String] {
        stderr.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }
}

enum TestTools {
    /// Resolves a bare tool name through PATH (mirrors a shell, test-only convenience).
    static func resolveExecutable(_ name: String) -> String {
        if name.hasPrefix("/") { return name }
        let pathValue = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for directory in pathValue.split(separator: ":") {
            let candidate = String(directory) + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return name
    }

    @discardableResult
    static func run(_ executable: String,
                    _ arguments: [String],
                    cwd: URL? = nil,
                    environment: [String: String]? = nil,
                    stdin: Data? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
        let raw = try runRaw(executable, arguments, cwd: cwd, environment: environment, stdin: stdin)
        return (raw.status, String(decoding: raw.stdout, as: UTF8.self), raw.stderr)
    }

    @discardableResult
    static func runRaw(_ executable: String,
                       _ arguments: [String],
                       cwd: URL? = nil,
                       environment: [String: String]? = nil,
                       stdin: Data? = nil) throws -> (status: Int32, stdout: Data, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolveExecutable(executable))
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
        if let stdin {
            let stdinPipe = Pipe()
            process.standardInput = stdinPipe
            try process.run()
            stdinPipe.fileHandleForWriting.write(stdin)
            try? stdinPipe.fileHandleForWriting.close()
        } else {
            process.standardInput = FileHandle.nullDevice
            try process.run()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                outData,
                String(decoding: errData, as: UTF8.self))
    }
}

final class TestWorkspace {
    let root: URL
    private let fileManager = FileManager.default

    init() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("orzip-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? fileManager.removeItem(at: root)
    }

    func url(_ relative: String) -> URL {
        root.appendingPathComponent(relative)
    }

    func path(_ relative: String) -> String {
        url(relative).path
    }

    @discardableResult
    func write(_ relative: String, _ contents: String) throws -> URL {
        let target = url(relative)
        try fileManager.createDirectory(at: target.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        try contents.data(using: .utf8)!.write(to: target)
        return target
    }

    func writeData(_ relative: String, _ data: Data) throws {
        let target = url(relative)
        try fileManager.createDirectory(at: target.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        try data.write(to: target)
    }

    func mkdir(_ relative: String) throws {
        try fileManager.createDirectory(at: url(relative), withIntermediateDirectories: true)
    }

    func symlink(_ relative: String, to target: String) throws {
        try fileManager.createSymbolicLink(atPath: path(relative), withDestinationPath: target)
    }

    func exists(_ relative: String) -> Bool {
        fileManager.fileExists(atPath: path(relative))
    }

    func isSymlink(_ relative: String) -> Bool {
        (try? fileManager.destinationOfSymbolicLink(atPath: path(relative))) != nil
    }

    func linkTarget(_ relative: String) -> String? {
        try? fileManager.destinationOfSymbolicLink(atPath: path(relative))
    }

    func contents(_ relative: String) -> String? {
        guard let data = fileManager.contents(atPath: path(relative)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func entries(_ relative: String = "") -> [String] {
        let directory = relative.isEmpty ? root : url(relative)
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted()
    }

    /// Recursively finds paths matching `.orzip-*` (staging / temporary artifacts).
    func orzipArtifacts() -> [String] {
        var found: [String] = []
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return found
        }
        for case let url as URL in enumerator {
            if url.lastPathComponent.hasPrefix(".orzip-") {
                found.append(url.path)
            }
        }
        return found
    }

    func createZip(_ archive: String, entries: [String], extraArguments: [String] = []) throws {
        let result = try TestTools.run("/usr/bin/zip",
                                       ["-q", "-r"] + extraArguments + [archive] + entries,
                                       cwd: root)
        XCTAssertEqual(result.status, 0, "zip fixture failed: \(result.stderr)")
    }

    func createTar(_ archive: String, entries: [String], gzip: Bool = false) throws {
        let arguments = gzip ? ["-czf", archive] + entries : ["-cf", archive] + entries
        let result = try TestTools.run("/usr/bin/tar", arguments, cwd: root)
        XCTAssertEqual(result.status, 0, "tar fixture failed: \(result.stderr)")
    }

    /// Creates a ZIP with arbitrary (possibly unsafe) entry names using python3 (test-only dependency).
    func createPythonZip(_ archive: String, entries: [(name: String, contents: String)]) throws {
        var script = "import zipfile\n"
        script += "with zipfile.ZipFile(\(String(reflecting: archive)), 'w') as z:\n"
        for entry in entries {
            script += "    z.writestr(\(String(reflecting: entry.name)), \(String(reflecting: entry.contents)))\n"
        }
        let result = try TestTools.run("python3", ["-c", script], cwd: root)
        XCTAssertEqual(result.status, 0, "python zip fixture failed: \(result.stderr)")
    }
}

func runOrzip(_ arguments: [String], environment: [String: String]? = nil) -> CLIResult {
    let stdout = StringOutput()
    let stderr = StringOutput()
    var env = ProcessInfo.processInfo.environment
    env["TZ"] = "UTC"
    env["LC_ALL"] = "C"
    if let environment {
        for (key, value) in environment { env[key] = value }
    }
    let code = OrzipCLI.run(arguments: ["orzip"] + arguments,
                            stdout: stdout,
                            stderr: stderr,
                            environment: env)
    return CLIResult(code: code, stdout: stdout.text, stderr: stderr.text)
}

/// Explicitly disable 7zz so missing-tool tests remain deterministic on installed machines.
func environmentWithout7zz() -> [String: String] {
    ["PATH": "/usr/bin:/bin", "ORZIP_7ZZ": "/nonexistent/orzip-test-disabled-7zz"]
}

func tsvRows(_ stdout: String) -> [[String]] {
    stdout.split(separator: "\n", omittingEmptySubsequences: true).map {
        $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }
}

func findRow(_ rows: [[String]], path: String) -> [String]? {
    rows.first { $0.first == path }
}

func isRootUser() -> Bool {
    getuid() == 0
}
