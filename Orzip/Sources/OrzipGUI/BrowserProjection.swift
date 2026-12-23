import Foundation
import OrzipKit

/// Presentation only: the full manifest remains available to validation and copying.
/// Applications are opaque packages, not ordinary folders to flatten into thousands of rows.
enum BrowserProjection {
    static func isApplication(_ entry: ArchiveEntry) -> Bool {
        entry.isDirectory && entry.basename.lowercased().hasSuffix(".app")
    }

    static func items(_ entries: [ArchiveEntry], directory: String = "", query: String = "",
                      displayNames: [String: String] = [:]) -> [ArchiveEntry] {
        var logical: [String: ArchiveEntry] = [:]
        for entry in entries {
            let parts = entry.normalizedPath.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            if parts.first!.hasPrefix(".") || parts.first == "__MACOSX" { continue }
            var prefix = ""
            for (index, part) in parts.enumerated() {
                prefix = prefix.isEmpty ? part : prefix + "/" + part
                let last = index == parts.count - 1
                let projected = last ? entry : ArchiveEntry(path: prefix, kind: .directory)
                if logical[prefix] == nil || last { logical[prefix] = projected }
                if part.lowercased().hasSuffix(".app") && (!last || entry.isDirectory) { break }
            }
        }
        let values = logical.values.filter { entry in
            let path = entry.normalizedPath
            if !query.isEmpty {
                return path.localizedCaseInsensitiveContains(query) || displayNames[path]?.localizedCaseInsensitiveContains(query) == true
            }
            return path.split(separator: "/").dropLast().joined(separator: "/") == directory
        }
        return values.sorted {
            if isApplication($0) != isApplication($1) { return isApplication($0) }
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.basename.localizedStandardCompare($1.basename) == .orderedAscending
        }
    }

    static func applications(_ entries: [ArchiveEntry]) -> [ArchiveEntry] {
        items(entries, query: ".app").filter(isApplication)
    }
}
