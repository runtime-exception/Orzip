import Foundation

/// Destination for user-visible text. `stdout` carries data only, `stderr` diagnostics only.
public protocol TextOutput: AnyObject {
    func write(_ text: String)
}

public final class FileHandleOutput: TextOutput {
    private let handle: FileHandle

    public init(_ handle: FileHandle = FileHandle.standardOutput) {
        self.handle = handle
    }

    public func write(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        try? handle.write(contentsOf: data)
    }
}

/// In-memory output used by unit and integration tests.
public final class StringOutput: TextOutput {
    public private(set) var text = ""

    public init() {}

    public func write(_ text: String) {
        self.text += text
    }
}

/// Small façade that enforces the stdout/stderr contract and the diagnostic formats.
public final class Reporter {
    public let stdout: TextOutput
    public let stderr: TextOutput
    public let verboseEnabled: Bool

    public init(stdout: TextOutput, stderr: TextOutput, verboseEnabled: Bool = false) {
        self.stdout = stdout
        self.stderr = stderr
        self.verboseEnabled = verboseEnabled
    }

    /// Writes one data line to stdout (adds exactly one newline).
    public func data(_ line: String) {
        stdout.write(line + "\n")
    }

    /// Writes raw data to stdout.
    public func raw(_ text: String) {
        stdout.write(text)
    }

    /// `orzip: warning: <subject>: <message>` (single line).
    public func warning(_ subject: String, _ message: String) {
        stderr.write("orzip: warning: \(subject.diagnosticEscaped): \(message.diagnosticEscaped)\n")
    }

    public func error(_ error: OrzipError) {
        stderr.write(error.diagnostic + "\n")
    }

    public func internalError(_ message: String) {
        stderr.write("orzip: error[1] internal: \(message.diagnosticEscaped)\n")
    }

    /// `orzip: verbose: <message>` — only printed when `--verbose` is active.
    public func verbose(_ message: String) {
        guard verboseEnabled else { return }
        stderr.write("orzip: verbose: \(message.diagnosticEscaped)\n")
    }
}
