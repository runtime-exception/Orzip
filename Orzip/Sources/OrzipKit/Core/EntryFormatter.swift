import Foundation

/// TSV row formatting for `list` (FR-20) and ISO-8601 timestamps.
public enum EntryFormatter {
    private static let iso8601Formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter
    }()

    public static func iso8601UTC(_ date: Date) -> String {
        iso8601Formatter.string(from: date)
    }

    /// Escapes `\`, TAB, CR and LF so that one entry is always one physical TSV line.
    public static func escapeField(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for character in value {
            switch character {
            case "\\": out += "\\\\"
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            default: out.append(character)
            }
        }
        return out
    }

    public static func needsEscaping(_ value: String) -> Bool {
        value.contains("\\") || value.contains("\t") || value.contains("\n") || value.contains("\r")
    }

    /// `<path>\t<size>\t<mtime>` — path uses `/`, directories end with `/`, size `-` for dirs,
    /// mtime ISO-8601 UTC; unknown values are `-`.
    public static func tsvLine(for entry: ArchiveEntry) -> String {
        var path = entry.normalizedPath.isEmpty ? entry.path : entry.normalizedPath
        if entry.isDirectory && !path.hasSuffix("/") {
            path += "/"
        }
        var size = "-"
        if !entry.isDirectory, let bytes = entry.size {
            size = String(bytes)
        }
        var modified = "-"
        if let date = entry.modified {
            modified = iso8601UTC(date)
        }
        return "\(escapeField(path))\t\(size)\t\(modified)"
    }
}
