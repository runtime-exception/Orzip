import Foundation

/// How an archive entry materializes on disk.
public enum EntryKind: String, Sendable, Equatable {
    case file
    case directory
    case symlink
    case hardlink
    case special
}

/// One archive entry as produced by an engine. Engines stream these to the caller.
public struct ArchiveEntry: Equatable, Sendable {
    public var path: String
    public var kind: EntryKind
    public var size: Int64?
    public var modified: Date?
    public var linkTarget: String?
    public var isEncrypted: Bool
    var hasDOSUTF8Name = false

    public init(path: String,
                kind: EntryKind = .file,
                size: Int64? = nil,
                modified: Date? = nil,
                linkTarget: String? = nil,
                isEncrypted: Bool = false) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.linkTarget = linkTarget
        self.isEncrypted = isEncrypted
    }

    public var isDirectory: Bool { kind == .directory }

    /// Archive-relative path used for publishing: no leading `./`, no trailing `/`, collapsed
    /// empty components. `..` is preserved here on purpose (the safety pre-flight rejects it long
    /// before publishing).
    public var normalizedPath: String {
        var value = path
        while value.hasPrefix("./") { value.removeFirst(2) }
        let components = value.split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
        return components.joined(separator: "/")
    }
}

extension ArchiveEntry {
    /// Basename used by `search` (last `/`-separated component).
    public var basename: String {
        let normalized = normalizedPath
        guard let slash = normalized.lastIndex(of: "/") else { return normalized }
        return String(normalized[normalized.index(after: slash)...])
    }
}
