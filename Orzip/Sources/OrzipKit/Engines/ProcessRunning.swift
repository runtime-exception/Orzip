import Foundation

/// Result of one external process invocation.
public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool

    public init(status: Int32, stdout: Data = Data(), stderr: Data = Data(), timedOut: Bool = false) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    public var stderrFirstLine: String {
        stderrText.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init)
            ?? stderrText
    }
}

/// Injection point for external tool execution (FR-65, FR-66). Implementations MUST use
/// `Process` with an argv array — never a shell.
public protocol ProcessRunning: AnyObject {
    func run(executable: URL,
             arguments: [String],
             currentDirectory: URL?,
             environment: [String: String]?,
             stdoutFile: URL?,
             timeout: TimeInterval?) throws -> ProcessResult

    func runStreaming(executable: URL,
                      arguments: [String],
                      currentDirectory: URL?,
                      environment: [String: String]?,
                      timeout: TimeInterval?,
                      onStdout: @escaping (Data) -> Void) throws -> ProcessResult
}

public extension ProcessRunning {
    func run(executable: URL, arguments: [String]) throws -> ProcessResult {
        try run(executable: executable,
                arguments: arguments,
                currentDirectory: nil,
                environment: nil,
                stdoutFile: nil,
                timeout: nil)
    }

    func run(executable: URL,
             arguments: [String],
             currentDirectory: URL? = nil,
             environment: [String: String]? = nil) throws -> ProcessResult {
        try run(executable: executable,
                arguments: arguments,
                currentDirectory: currentDirectory,
                environment: environment,
                stdoutFile: nil,
                timeout: nil)
    }
}

/// Masks passwords in verbose engine logging (FR-71, NFR-04).
public enum CommandLineSanitizer {
    public static func maskedArguments(_ arguments: [String]) -> [String] {
        var masked: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "-P" || argument == "-p" || argument == "--password" || argument == "--passphrase" {
                masked.append(argument)
                if index + 1 < arguments.count {
                    masked.append("***")
                    index += 2
                    continue
                }
                index += 1
                continue
            }
            if argument.hasPrefix("--password=") {
                masked.append("--password=***")
            } else if argument.hasPrefix("-p"), argument.count > 2, argument != "-p" {
                masked.append("-p***")
            } else if argument.hasPrefix("-P"), argument.count > 2, argument != "-P" {
                masked.append("-P***")
            } else {
                masked.append(argument)
            }
            index += 1
        }
        return masked
    }
}

/// Decorator that reports every external invocation when `--verbose` is enabled.
public final class VerboseProcessRunner: ProcessRunning {
    private let base: ProcessRunning
    private let log: (String) -> Void

    public init(base: ProcessRunning, log: @escaping (String) -> Void) {
        self.base = base
        self.log = log
    }

    private func logInvocation(_ executable: URL, _ arguments: [String]) {
        let masked = CommandLineSanitizer.maskedArguments(arguments).joined(separator: " ")
        log("exec \(executable.path) \(masked)")
    }

    public func run(executable: URL,
                    arguments: [String],
                    currentDirectory: URL?,
                    environment: [String: String]?,
                    stdoutFile: URL?,
                    timeout: TimeInterval?) throws -> ProcessResult {
        logInvocation(executable, arguments)
        return try base.run(executable: executable,
                            arguments: arguments,
                            currentDirectory: currentDirectory,
                            environment: environment,
                            stdoutFile: stdoutFile,
                            timeout: timeout)
    }

    public func runStreaming(executable: URL,
                             arguments: [String],
                             currentDirectory: URL?,
                             environment: [String: String]?,
                             timeout: TimeInterval?,
                             onStdout: @escaping (Data) -> Void) throws -> ProcessResult {
        logInvocation(executable, arguments)
        return try base.runStreaming(executable: executable,
                                     arguments: arguments,
                                     currentDirectory: currentDirectory,
                                     environment: environment,
                                     timeout: timeout,
                                     onStdout: onStdout)
    }
}
