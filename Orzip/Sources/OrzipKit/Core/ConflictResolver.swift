import Foundation

/// Conflict strategy for `extract` (FR-31). Default is `rename`.
public enum ConflictPolicy: String, CaseIterable, Sendable {
    case overwrite
    case skip
    case rename
}

public enum ConflictResolution: Equatable, Sendable {
    /// No conflict: write the incoming name as-is.
    case create(String)
    /// Overwrite policy: remove the existing item, then write the incoming name.
    case replace(String)
    /// Both are directories: merge contents.
    case merge
    /// Skip policy: keep the existing item and skip the incoming one.
    case skip
    /// Rename policy: write under the generated conflict-free name.
    case rename(String)
}

/// Pure conflict-resolution logic (FR-31, NFR-08). Names are compared after NFC normalization
/// (APFS is normalization-insensitive).
public struct ConflictResolver: Sendable {
    public let policy: ConflictPolicy

    public init(policy: ConflictPolicy) {
        self.policy = policy
    }

    public static func normalizedKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }

    /// `existing` maps NFC-normalized destination names to "is directory".
    public func resolve(incomingName: String,
                        isDirectory: Bool,
                        existing: [String: Bool]) -> ConflictResolution {
        resolve(incomingName: incomingName, isDirectory: isDirectory) { existing[Self.normalizedKey($0)] }
    }

    func resolve(incomingName: String, isDirectory: Bool,
                 existingKind: (String) -> Bool?) -> ConflictResolution {
        guard let existingIsDirectory = existingKind(incomingName) else {
            return .create(incomingName)
        }
        if isDirectory && existingIsDirectory {
            return .merge
        }
        switch policy {
        case .overwrite:
            return .replace(incomingName)
        case .skip:
            return .skip
        case .rename:
            var index = 1
            while true {
                let candidate = Self.renamed(incomingName, index: index, isDirectory: isDirectory)
                if existingKind(candidate) == nil {
                    return .rename(candidate)
                }
                index += 1
            }
        }
    }

    /// `name (1).ext`, `name (2).ext`, … Directories keep no extension handling.
    public static func renamed(_ name: String, index: Int, isDirectory: Bool) -> String {
        let suffix = " (\(index))"
        if isDirectory {
            return name + suffix
        }
        let ns = name as NSString
        let ext = ns.pathExtension
        if !ext.isEmpty, !name.hasPrefix(".") {
            let stem = ns.deletingPathExtension
            return stem + suffix + "." + ext
        }
        return name + suffix
    }
}
