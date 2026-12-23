import Foundation

/// The nine archive families the MVP understands (FR-10).
public enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip
    case sevenZip
    case rar
    case tar
    case gzip
    case bzip2
    case xz
    case dmg
    case iso

    public var displayName: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .rar: return "rar"
        case .tar: return "tar"
        case .gzip: return "gzip"
        case .bzip2: return "bzip2"
        case .xz: return "xz"
        case .dmg: return "dmg"
        case .iso: return "iso"
        }
    }

    public var isSingleStream: Bool {
        switch self {
        case .gzip, .bzip2, .xz: return true
        default: return false
        }
    }
}

/// Compression applied to a tar container (`.tar.gz`, `.tar.bz2`, `.tar.xz`).
public enum StreamCompression: String, Sendable {
    case gzip
    case bzip2
    case xz
}

/// Result of extension-hint + magic-number format identification.
public struct FormatDetection: Sendable, Equatable {
    public let format: ArchiveFormat
    public let compression: StreamCompression?
    /// Extension hint and magic number disagree (the magic number wins, with a warning).
    public let extensionMismatch: Bool
    /// `false` when the format could only be derived from the filename extension.
    public let detectedByMagic: Bool

    public init(format: ArchiveFormat, compression: StreamCompression?, extensionMismatch: Bool, detectedByMagic: Bool) {
        self.format = format
        self.compression = compression
        self.extensionMismatch = extensionMismatch
        self.detectedByMagic = detectedByMagic
    }

    public var isTarContainer: Bool {
        format == .tar && compression != nil
    }
}

extension FormatDetection {
    /// Human readable description used in warnings, e.g. "tar+gzip" or "zip".
    public var displayName: String {
        if let compression {
            return "\(format.displayName)+\(compression.rawValue)"
        }
        return format.displayName
    }
}
