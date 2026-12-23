import Foundation

/// Incremental parser for `7zz l -slt -sccUTF-8` output (FR-24).
final class SevenZipListParser {
    private var entries: [ArchiveEntry] = []
    private var current: [String: String] = [:]
    private var sawSeparator = false
    private var lineBuffer = Data()
    private var lastKey: String?

    private static let modifiedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    func feed(_ chunk: Data) {
        lineBuffer.append(chunk)
        let newline = Data([0x0A])
        while let range = lineBuffer.range(of: newline) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<range.lowerBound)
            lineBuffer.removeSubrange(lineBuffer.startIndex..<range.upperBound)
            consume(String(decoding: lineData, as: UTF8.self))
        }
    }

    func finish() {
        if !lineBuffer.isEmpty {
            consume(String(decoding: lineBuffer, as: UTF8.self))
            lineBuffer.removeAll()
        }
        flushRecord()
    }

    private func consume(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        if line.hasPrefix("----------") {
            sawSeparator = true
            lastKey = nil
            return
        }
        if line.isEmpty {
            flushRecord()
            lastKey = nil
            return
        }
        guard line.contains(" = ") || line.contains("=") else {
            lastKey = nil
            return
        }
        if let index = line.range(of: " = ") {
            let key = String(line[..<index.lowerBound])
            let value = String(line[index.upperBound...])
            current[key] = value
            lastKey = key
        } else if let lastKey, line.contains(" =") {
            // Continuation lines are not expected in -slt output; keep the record intact.
            _ = lastKey
        }
    }

    private func flushRecord() {
        defer { current.removeAll() }
        guard sawSeparator, let path = current["Path"], !path.isEmpty else { return }
        var kind: EntryKind = .file
        if current["Folder"] == "+" || path.hasSuffix("/") {
            kind = .directory
        }
        var size: Int64?
        if kind != .directory, let sizeText = current["Size"], let value = Int64(sizeText) {
            size = value
        }
        var modified: Date?
        if let modifiedText = current["Modified"] {
            let prefix = String(modifiedText.prefix(19))
            modified = Self.modifiedFormatter.date(from: prefix)
        }
        entries.append(ArchiveEntry(path: path, kind: kind, size: size, modified: modified))
    }

    var parsedEntries: [ArchiveEntry] { entries }
}

/// 7z/rar engine backed by the optional external `7zz` binary (FR-24, FR-34, FR-61).
public final class SevenZipEngine: ArchiveEngine {
    private let runner: ProcessRunning
    private let sevenZip: URL
    private let diagnostic: DiagnosticHandler?

    public init(runner: ProcessRunning, sevenZip: URL, diagnostic: DiagnosticHandler? = nil) {
        self.runner = runner
        self.sevenZip = sevenZip
        self.diagnostic = diagnostic
    }

    public var name: String { "7zz" }

    /// Maps 7zz failures to stable exit codes (FR-62), with password detection for header-encrypted archives.
    static func mapFailure(status: Int32, stderr: String) -> ExitCode? {
        guard status != 0 else { return nil }
        let lower = stderr.lowercased()
        if lower.contains("password") || lower.contains("encrypted") {
            return .password
        }
        switch status {
        case 2: return .corruptArchive
        case 7: return .password
        case 8: return .corruptArchive
        case 255: return .corruptArchive
        default: return .corruptArchive
        }
    }

    private func passwordArguments(_ password: String?) -> [String] {
        guard let password else { return [] }
        return ["-p\(password)"]
    }

    public func listEntries(archive: URL, password: String?, emit: @escaping (ArchiveEntry) throws -> Void) throws {
        let parser = SevenZipListParser()
        let arguments = ["l", "-slt", "-sccUTF-8"] + passwordArguments(password) + [archive.path]
        let result = try runner.runStreaming(executable: sevenZip,
                                             arguments: arguments,
                                             currentDirectory: nil,
                                             environment: nil,
                                             timeout: nil) { chunk in
            parser.feed(chunk)
        }
        parser.finish()
        if let code = Self.mapFailure(status: result.status, stderr: result.stderrText) {
            let reason: String
            switch code {
            case .password:
                reason = "password missing or incorrect (7zz exit \(result.status)); pass --password for header-encrypted archives"
            default:
                reason = "7zz could not list the archive (7zz exit \(result.status)): \(result.stderrFirstLine)"
            }
            throw OrzipError(code, subject: archive.lastPathComponent, message: reason)
        }
        for entry in parser.parsedEntries {
            try emit(entry)
        }
    }

    public func extract(archive: URL, to staging: URL, entries: [ArchiveEntry], password: String?) throws {
        let arguments = ["x", "-y", "-bso0", "-bsp0", "-o\(staging.path)"]
            + passwordArguments(password)
            + [archive.path]
        let result = try runner.run(executable: sevenZip, arguments: arguments)
        if let code = Self.mapFailure(status: result.status, stderr: result.stderrText) {
            let reason: String
            switch code {
            case .password:
                reason = "password missing or incorrect (7zz exit \(result.status))"
            default:
                reason = "7zz could not extract the archive (7zz exit \(result.status)): \(result.stderrFirstLine)"
            }
            throw OrzipError(code, subject: archive.lastPathComponent, message: reason)
        }
    }
}
