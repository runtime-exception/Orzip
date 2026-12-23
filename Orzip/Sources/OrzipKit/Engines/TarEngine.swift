import Foundation

/// Incremental parser for `tar -tvf` output (bsdtar 3.5.3 format).
///
/// Format: `<mode(10)> <nlink> <uname> <gname> <size> <Mon> <day> <HH:MM|YYYY> <name>`.
/// Symlinks append ` -> <target>`, hard links append ` link to <target>`.
final class TarVerboseParser {
    private let subject: String
    private let diagnostic: DiagnosticHandler?
    private(set) var failedLines = 0
    var onEntry: ((ArchiveEntry) -> Void)?

    private var buffer = Data()
    private static let regex = try? NSRegularExpression(
        pattern: #"^(.{10})\s+(\S+)\s+(\S+)\s+(\S+)\s+([0-9]+(?:,\s*[0-9]+)?)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s+(.*)$"#
    )
    private static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    init(subject: String, diagnostic: DiagnosticHandler?) {
        self.subject = subject
        self.diagnostic = diagnostic
    }

    func feed(_ chunk: Data) {
        buffer.append(chunk)
        processLines(flush: false)
    }

    func finish() {
        processLines(flush: true)
    }

    private func processLines(flush: Bool) {
        let newline = Data([0x0A])
        while let range = buffer.range(of: newline) {
            let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            handle(String(decoding: lineData, as: UTF8.self))
        }
        if flush, !buffer.isEmpty {
            let lineData = buffer
            buffer.removeAll()
            handle(String(decoding: lineData, as: UTF8.self))
        }
    }

    private func handle(_ line: String) {
        guard !line.isEmpty else { return }
        guard let entry = Self.parse(line) else {
            failedLines += 1
            return
        }
        onEntry?(entry)
    }

    static func parse(_ line: String) -> ArchiveEntry? {
        guard let regex else { return nil }
        let nsLine = line as NSString
        guard let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)),
              match.numberOfRanges == 10 else {
            return nil
        }
        func group(_ index: Int) -> String {
            let range = match.range(at: index)
            guard range.location != NSNotFound else { return "" }
            return nsLine.substring(with: range)
        }

        let mode = group(1)
        let sizeField = group(5).split(separator: ",").first.map(String.init) ?? group(5)
        guard let sizeValue = Int64(sizeField.trimmingCharacters(in: .whitespaces)) else { return nil }
        let monthName = group(6).lowercased()
        guard let month = months[monthName], let day = Int(group(7)) else { return nil }
        let timeOrYear = group(8)
        var name = group(9)
        guard !name.isEmpty else { return nil }

        var kind: EntryKind = .file
        var linkTarget: String?
        let typeCharacter = mode.first ?? "-"
        if typeCharacter == "d" {
            kind = .directory
        } else if typeCharacter == "l" {
            kind = .symlink
            if let separator = name.range(of: " -> ") {
                linkTarget = String(name[separator.upperBound...])
                name = String(name[..<separator.lowerBound])
            }
        } else if typeCharacter == "h" {
            kind = .hardlink
            if let separator = name.range(of: " link to ") {
                linkTarget = String(name[separator.upperBound...])
                name = String(name[..<separator.lowerBound])
            }
        } else if typeCharacter == "c" || typeCharacter == "b" || typeCharacter == "p" || typeCharacter == "s" {
            kind = .special
        }

        let modified = parseDate(month: month, day: day, timeOrYear: timeOrYear)
        let size: Int64? = kind == .directory ? nil : (kind == .special ? nil : sizeValue)
        return ArchiveEntry(path: name, kind: kind, size: size, modified: modified, linkTarget: linkTarget, isEncrypted: false)
    }

    private static func parseDate(month: Int, day: Int, timeOrYear: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        var components = DateComponents()
        components.month = month
        components.day = day
        components.second = 0
        if timeOrYear.contains(":") {
            let parts = timeOrYear.split(separator: ":")
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
            components.hour = hour
            components.minute = minute
            let now = Date()
            let currentYear = calendar.component(.year, from: now)
            components.year = currentYear
            guard let candidate = calendar.date(from: components) else { return nil }
            // bsdtar prints a time for the last ~6 months and a year for older entries. A run in
            // January must interpret "Dec 31" as the previous year.
            if candidate > now.addingTimeInterval(2 * 86_400) {
                components.year = currentYear - 1
            }
            return calendar.date(from: components)
        }
        guard let year = Int(timeOrYear) else { return nil }
        components.year = year
        components.hour = 0
        components.minute = 0
        return calendar.date(from: components)
    }
}

/// tar engine: listing via `tar -tvf` (streaming, handles gz/bz2/xz containers) and extraction
/// via `tar -xf` into the private staging directory (FR-21, FR-24, FR-42, R-04).
public final class TarEngine: ArchiveEngine {
    private let runner: ProcessRunning
    private let tar: URL
    private let diagnostic: DiagnosticHandler?

    public init(runner: ProcessRunning, tar: URL, diagnostic: DiagnosticHandler? = nil) {
        self.runner = runner
        self.tar = tar
        self.diagnostic = diagnostic
    }

    public var name: String { "tar" }

    public func listEntries(archive: URL, password: String?, emit: @escaping (ArchiveEntry) throws -> Void) throws {
        let parser = TarVerboseParser(subject: archive.lastPathComponent, diagnostic: diagnostic)
        final class EmitBox {
            var error: Error?
        }
        let box = EmitBox()
        parser.onEntry = { entry in
            guard box.error == nil else { return }
            do {
                try emit(entry)
            } catch {
                box.error = error
            }
        }
        let result = try runner.runStreaming(executable: tar,
                                             arguments: ["-tvf", archive.path, "--numeric-owner"],
                                             currentDirectory: nil,
                                             environment: ["LC_ALL": "en_US.UTF-8"],
                                             timeout: nil) { chunk in
            parser.feed(chunk)
        }
        parser.finish()
        if let error = box.error { throw error }
        if let code = EngineErrorMapping.tar(result.status, stderr: result.stderrText) {
            throw OrzipError(code,
                             subject: archive.lastPathComponent,
                             message: "tar listing failed (tar exit \(result.status)): \(result.stderrFirstLine)")
        }
        if parser.failedLines > 0 {
            throw OrzipError(.corruptArchive, subject: archive.lastPathComponent,
                             message: "cannot read the complete tar manifest (\(parser.failedLines) unrecognized listing lines)")
        }
    }

    public func extract(archive: URL, to staging: URL, entries: [ArchiveEntry], password: String?) throws {
        let result = try runner.run(executable: tar,
                                    arguments: ["-xf", archive.path, "-C", staging.path])
        if let code = EngineErrorMapping.tar(result.status, stderr: result.stderrText) {
            throw OrzipError(code,
                             subject: archive.lastPathComponent,
                             message: "tar extraction failed (tar exit \(result.status)): \(result.stderrFirstLine)")
        }
    }
}
