import Foundation

/// Auxiliary macOS/Windows metadata filtering for `extract --strip-aux` (FR-32).
public enum AuxiliaryFilter {
    /// Directory components (case-insensitive) that are always auxiliary.
    public static let directoryNames: Set<String> = [
        "__macosx",
        ".spotlight-v100",
        ".trashes",
        ".fseventsd",
        ".temporaryitems",
        ".background",
    ]

    /// File basenames (case-insensitive) that are always auxiliary.
    public static let fileNames: Set<String> = [
        ".ds_store",
        "thumbs.db",
        "desktop.ini",
        ".volumeicon.icns",
        ".apdisk",
    ]

    public static func isDiskImageBackgroundFile(_ path: String) -> Bool {
        [".background.png", ".background.jpg", ".background.jpeg"].contains(path.lowercased())
    }

    public static func shouldStrip(path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map {
            $0.lowercased()
        }
        guard let basename = components.last else { return true }
        for component in components.dropLast() where directoryNames.contains(component) {
            return true
        }
        if directoryNames.contains(basename) { return true }
        if basename.hasPrefix("._") { return true }
        if fileNames.contains(basename) { return true }
        return false
    }
}

/// `extracted=<n> skipped=<n> renamed=<n> failed=<n>` (FR-36).
public struct ExtractionSummary: Equatable, Sendable {
    public var extracted: Int = 0
    public var skipped: Int = 0
    public var renamed: Int = 0
    public var failed: Int = 0

    public init() {}

    public var line: String {
        "extracted=\(extracted) skipped=\(skipped) renamed=\(renamed) failed=\(failed)"
    }
}
