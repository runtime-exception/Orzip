import Foundation

public enum PathUtilities {
    /// Resolves a user-supplied path against the current working directory and standardizes it.
    public static func absolute(_ path: String) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return URL(fileURLWithPath: path, relativeTo: cwd).standardizedFileURL
    }

    /// Canonical absolute path with symlinks resolved for the longest existing prefix.
    ///
    /// `standardizedFileURL` resolves `/var` → `/private/var` only for existing paths, which made
    /// string comparisons between an existing directory and a not-yet-created child inconsistent.
    public static func canonicalPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var remainder: [String] = []
        let fm = FileManager.default
        while !fm.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            remainder.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in remainder {
            resolved.appendPathComponent(component)
        }
        return resolved.path
    }
}

/// Magic-number + extension format detection (FR-10, FR-11).
public enum FormatDetector {
    private enum Magic {
        case zip, sevenZip, rar, tar, gzip, bzip2, xz, dmg, iso
    }

    public static func detect(archivePath: String) throws -> FormatDetection {
        try detect(archiveURL: PathUtilities.absolute(archivePath), subject: archivePath)
    }

    public static func detect(archiveURL: URL, subject: String? = nil) throws -> FormatDetection {
        let displaySubject = subject ?? archiveURL.lastPathComponent
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: archiveURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw OrzipError(.ioError, subject: displaySubject,
                             message: "archive not found or is not a regular file (\(archiveURL.path))")
        }
        guard let handle = FileHandle(forReadingAtPath: archiveURL.path) else {
            throw OrzipError(.ioError, subject: displaySubject,
                             message: "cannot open archive for reading (\(archiveURL.path)); check permissions")
        }
        defer { try? handle.close() }

        let size = (try? fm.attributesOfItem(atPath: archiveURL.path)[.size] as? NSNumber)?.int64Value ?? 0

        func read(at offset: Int64, count: Int) -> Data {
            guard offset >= 0, offset < size, count > 0 else { return Data() }
            let capped = min(Int64(count), size - offset)
            do {
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: Int(capped)) ?? Data()
            } catch {
                return Data()
            }
        }

        let head = read(at: 0, count: 512)
        let magic = magicKind(head: head, read: read, size: size)
        let extensionInfo = classifyExtension(archiveURL.lastPathComponent)

        if let magic {
            return combine(magic: magic, extensionInfo: extensionInfo)
        }
        if let extensionInfo {
            return FormatDetection(format: extensionInfo.format,
                                   compression: extensionInfo.compression,
                                   extensionMismatch: false,
                                   detectedByMagic: false)
        }
        throw OrzipError(.unsupportedFormat, subject: displaySubject,
                         message: "unrecognized archive format (magic number and file extension do not match a supported format; supported: zip, 7z, rar, tar, gz, bz2, xz, dmg, iso)")
    }

    // MARK: - Magic numbers

    private static func magicKind(head: Data, read: (Int64, Int) -> Data, size: Int64) -> Magic? {
        func byte(_ offset: Int) -> UInt8? {
            guard offset >= 0, offset < head.count else { return nil }
            return head[head.startIndex + offset]
        }

        // UDIF describes the outer container. Its first compressed block can have
        // an XZ/gzip/bzip2 signature, so inspect the DMG trailer before the payload.
        if size >= 512 {
            let tail = read(size - 512, 512)
            if match(tail, at: 0, bytes: Array("koly".utf8)) {
                return .dmg
            }
        }

        if head.count >= 4, byte(0) == 0x50, byte(1) == 0x4B,
           byte(2) == 0x03 && byte(3) == 0x04 || byte(2) == 0x05 && byte(3) == 0x06 || byte(2) == 0x07 && byte(3) == 0x08 {
            return .zip
        }
        if head.count >= 6, byte(0) == 0x37, byte(1) == 0x7A, byte(2) == 0xBC,
           byte(3) == 0xAF, byte(4) == 0x27, byte(5) == 0x1C {
            return .sevenZip
        }
        if head.count >= 7, byte(0) == 0x52, byte(1) == 0x61, byte(2) == 0x72,
           byte(3) == 0x21, byte(4) == 0x1A, byte(5) == 0x07 {
            if byte(6) == 0x00 { return .rar }
            if byte(6) == 0x01, head.count >= 8, byte(7) == 0x00 { return .rar }
        }
        if head.count >= 2, byte(0) == 0x1F, byte(1) == 0x8B { return .gzip }
        if head.count >= 3, byte(0) == 0x42, byte(1) == 0x5A, byte(2) == 0x68 { return .bzip2 }
        if head.count >= 6, byte(0) == 0xFD, byte(1) == 0x37, byte(2) == 0x7A,
           byte(3) == 0x58, byte(4) == 0x5A, byte(5) == 0x00 {
            return .xz
        }
        if head.count >= 263, match(head, at: 257, bytes: Array("ustar".utf8)) {
            return .tar
        }
        if size >= 0x8001 + 5 {
            let iso = read(0x8001, 5)
            if match(iso, at: 0, bytes: Array("CD001".utf8)) {
                return .iso
            }
        }
        return nil
    }

    private static func match(_ data: Data, at offset: Int, bytes: [UInt8]) -> Bool {
        guard offset >= 0, data.count >= offset + bytes.count else { return false }
        for (index, value) in bytes.enumerated() where data[data.startIndex + offset + index] != value {
            return false
        }
        return true
    }

    // MARK: - Extension hints

    private struct ExtensionInfo {
        let format: ArchiveFormat
        let compression: StreamCompression?
    }

    public static func classifyExtension(_ filename: String) -> (format: ArchiveFormat, compression: StreamCompression?)? {
        let lower = filename.lowercased()
        let compound: [(String, ArchiveFormat, StreamCompression?)] = [
            (".tar.gz", .tar, .gzip),
            (".tgz", .tar, .gzip),
            (".tar.bz2", .tar, .bzip2),
            (".tbz2", .tar, .bzip2),
            (".tbz", .tar, .bzip2),
            (".tar.xz", .tar, .xz),
            (".txz", .tar, .xz),
        ]
        for (suffix, format, compression) in compound where lower.hasSuffix(suffix) {
            return (format, compression)
        }
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "zip": return (.zip, nil)
        case "7z": return (.sevenZip, nil)
        case "rar": return (.rar, nil)
        case "tar": return (.tar, nil)
        case "gz": return (.gzip, nil)
        case "bz2": return (.bzip2, nil)
        case "xz": return (.xz, nil)
        case "dmg": return (.dmg, nil)
        case "iso": return (.iso, nil)
        default: return nil
        }
    }

    // MARK: - Combine

    private static func combine(magic: Magic, extensionInfo: (format: ArchiveFormat, compression: StreamCompression?)?) -> FormatDetection {
        switch magic {
        case .gzip:
            if let extensionInfo, extensionInfo.format == .tar, extensionInfo.compression == .gzip {
                return FormatDetection(format: .tar, compression: .gzip, extensionMismatch: false, detectedByMagic: true)
            }
            let mismatch = extensionInfo.map { !($0.format == .gzip && $0.compression == nil) } ?? false
            return FormatDetection(format: .gzip, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .bzip2:
            if let extensionInfo, extensionInfo.format == .tar, extensionInfo.compression == .bzip2 {
                return FormatDetection(format: .tar, compression: .bzip2, extensionMismatch: false, detectedByMagic: true)
            }
            let mismatch = extensionInfo.map { !($0.format == .bzip2 && $0.compression == nil) } ?? false
            return FormatDetection(format: .bzip2, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .xz:
            if let extensionInfo, extensionInfo.format == .tar, extensionInfo.compression == .xz {
                return FormatDetection(format: .tar, compression: .xz, extensionMismatch: false, detectedByMagic: true)
            }
            let mismatch = extensionInfo.map { !($0.format == .xz && $0.compression == nil) } ?? false
            return FormatDetection(format: .xz, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .tar:
            let mismatch = extensionInfo.map { !($0.format == .tar && $0.compression == nil) } ?? false
            return FormatDetection(format: .tar, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .zip:
            let mismatch = extensionInfo.map { !($0.format == .zip && $0.compression == nil) } ?? false
            return FormatDetection(format: .zip, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .sevenZip:
            let mismatch = extensionInfo.map { !($0.format == .sevenZip && $0.compression == nil) } ?? false
            return FormatDetection(format: .sevenZip, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .rar:
            let mismatch = extensionInfo.map { !($0.format == .rar && $0.compression == nil) } ?? false
            return FormatDetection(format: .rar, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .dmg:
            let mismatch = extensionInfo.map { !($0.format == .dmg && $0.compression == nil) } ?? false
            return FormatDetection(format: .dmg, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        case .iso:
            let mismatch = extensionInfo.map { !($0.format == .iso && $0.compression == nil) } ?? false
            return FormatDetection(format: .iso, compression: nil, extensionMismatch: mismatch, detectedByMagic: true)
        }
    }
}
