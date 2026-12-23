import Foundation

/// Stable process exit codes (requirements §6).
public enum ExitCode: Int32, Sendable {
    case ok = 0
    case internalError = 1
    case usage = 2
    case unsupportedFormat = 3
    case corruptArchive = 4
    case password = 5
    case unsafePath = 6
    case ioError = 7
    case toolMissing = 8
    case partial = 9
}

/// A fatal CLI error carrying the stable exit code, a subject (archive/output path
/// or a short subsystem name) and a one-line message.
public struct OrzipError: Error, Sendable, Equatable {
    public let code: ExitCode
    public let subject: String
    public let message: String

    public init(_ code: ExitCode, subject: String, message: String) {
        self.code = code
        self.subject = subject
        self.message = message
    }

    /// `orzip: error[<code>] <subject>: <message>` — always exactly one physical line.
    public var diagnostic: String {
        "orzip: error[\(code.rawValue)] \(subject.diagnosticEscaped): \(message.diagnosticEscaped)"
    }
}

extension String {
    /// Escapes characters that would break the one-line diagnostic / TSV contracts.
    var diagnosticEscaped: String {
        var out = ""
        out.reserveCapacity(count)
        for ch in self {
            switch ch {
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out
    }
}

/// External tool exit-code mapping table (FR-62). `nil` means success.
public enum EngineErrorMapping {
    /// `unzip`: 0 ok, 1 ok-with-warnings, 82 bad password, 50 output failure, 9/51–81 corrupt/read failure.
    public static func unzip(_ status: Int32) -> ExitCode? {
        switch status {
        case 0, 1: return nil
        case 82: return .password
        case 50: return .ioError
        case 2, 9, 51...81: return .corruptArchive
        default: return .corruptArchive
        }
    }

    /// `zip`: 12 means "nothing to do" (no valid input), everything else is I/O.
    public static func zip(_ status: Int32) -> ExitCode? {
        guard status != 0 else { return nil }
        return .ioError
    }

    /// `7zz`: 2 = fatal error (corrupt), 7 = command line error (password), 8 = not enough memory.
    public static func sevenZip(_ status: Int32) -> ExitCode? {
        switch status {
        case 0: return nil
        case 2: return .corruptArchive
        case 7: return .password
        case 8: return .corruptArchive
        default: return .corruptArchive
        }
    }

    /// `tar`: 1 is generic; distinguish I/O by stderr keywords, else corrupt (FR-62).
    public static func tar(_ status: Int32, stderr: String) -> ExitCode? {
        guard status != 0 else { return nil }
        let lower = stderr.lowercased()
        let ioKeywords = [
            "cannot open", "no such file", "permission denied", "cannot read",
            "failed to open", "cannot stat", "read error",
        ]
        if ioKeywords.contains(where: { lower.contains($0) }) { return .ioError }
        return .corruptArchive
    }

    /// `hdiutil`: 1 means attach/detach failure; encrypted images map to password.
    public static func hdiutil(_ status: Int32, stderr: String) -> ExitCode? {
        guard status != 0 else { return nil }
        let lower = stderr.lowercased()
        let passwordKeywords = ["encrypted", "password", "passphrase", "authentication", "认证", "密码"]
        if passwordKeywords.contains(where: { lower.contains($0) }) { return .password }
        return .ioError
    }
}
