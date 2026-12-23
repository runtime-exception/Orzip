import Foundation

enum ZipReadError: Error, CustomStringConvertible {
    case io(String)
    case corrupt(String)

    var description: String {
        switch self {
        case .io(let message): return message
        case .corrupt(let message): return message
        }
    }
}

/// One central-directory record.
struct ZipCentralRecord {
    let name: String
    let kind: EntryKind
    let size: Int64?
    let modified: Date?
    let encrypted: Bool
    let hasDOSUTF8Name: Bool
    let hadDecodingIssue: Bool
}

/// Minimal, dependency-free ZIP central-directory reader.
///
/// Reading the central directory directly (instead of parsing `zipinfo` text output) keeps entry
/// names byte-accurate for UTF-8 / long / CJK names, works for encrypted archives without a
/// password, and still lists multi-volume archives (AC-12, AC-19, NFR-06, FR-21).
struct ZipCentralDirectoryReader {
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    private static let centralSignature: UInt32 = 0x0201_4B50

    static func read(archive: URL, progress: ((Double, Int) -> Void)? = nil, emit: (ZipCentralRecord) throws -> Void) throws {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: archive.path),
              let sizeNumber = attributes[.size] as? NSNumber else {
            throw ZipReadError.io("cannot stat archive")
        }
        let fileSize = sizeNumber.int64Value
        guard fileSize >= 22 else {
            throw ZipReadError.corrupt("file is too small to be a ZIP archive")
        }
        guard let handle = FileHandle(forReadingAtPath: archive.path) else {
            throw ZipReadError.io("cannot open archive for reading")
        }
        defer { try? handle.close() }

        func readBytes(at offset: Int64, count: Int) throws -> Data {
            guard offset >= 0, count > 0 else { return Data() }
            do {
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: count) ?? Data()
            } catch {
                throw ZipReadError.io("read failed at offset \(offset): \(error.localizedDescription)")
            }
        }

        // 1. End of central directory record (search backwards in the last 64 KiB + 20 bytes).
        let tailLimit = min(fileSize, 65_557 + 20)
        let tail = try readBytes(at: fileSize - tailLimit, count: Int(tailLimit))
        guard let tailEOCDIndex = findLastSignature(eocdSignature, in: tail) else {
            throw ZipReadError.corrupt("end-of-central-directory record not found")
        }
        let tailBase = fileSize - tailLimit
        let eocdAbsoluteOffset = tailBase + Int64(tailEOCDIndex)

        guard let diskNumber = u16(tail, tailEOCDIndex + 4),
              u16(tail, tailEOCDIndex + 6) != nil,
              u16(tail, tailEOCDIndex + 8) != nil,
              let totalEntries16 = u16(tail, tailEOCDIndex + 10),
              let cdSize32 = u32(tail, tailEOCDIndex + 12),
              let cdOffset32 = u32(tail, tailEOCDIndex + 16) else {
            throw ZipReadError.corrupt("truncated end-of-central-directory record")
        }

        var totalEntries = Int(totalEntries16)
        var cdSize = Int64(cdSize32)
        var cdOffset = Int64(cdOffset32)

        // 2. ZIP64 (needed for >4 GiB / >65535 entries archives).
        if totalEntries16 == 0xFFFF || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF || diskNumber == 0xFFFF {
            let locatorOffset = eocdAbsoluteOffset - 20
            if locatorOffset >= 0 {
                let locator = try readBytes(at: locatorOffset, count: 20)
                if u32(locator, 0) == zip64LocatorSignature, let zip64OffsetNumber = u64(locator, 8) {
                    let zip64Offset = Int64(bitPattern: zip64OffsetNumber)
                    let record = try readBytes(at: zip64Offset, count: 56)
                    if u32(record, 0) == zip64EOCDSignature,
                       let entries64 = u64(record, 32),
                       let cdSize64 = u64(record, 40),
                       let cdOffset64 = u64(record, 48) {
                        totalEntries = Int(entries64)
                        cdSize = Int64(bitPattern: cdSize64)
                        cdOffset = Int64(bitPattern: cdOffset64)
                    }
                }
            }
        }

        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= fileSize else {
            throw ZipReadError.corrupt("central directory lies outside the file")
        }
        guard cdSize <= 512 * 1024 * 1024, totalEntries >= 0, totalEntries <= 20_000_000 else {
            throw ZipReadError.corrupt("implausible central directory size or entry count")
        }

        let central = try readBytes(at: cdOffset, count: Int(cdSize))
        var offset = 0
        var emitted = 0
        while emitted < totalEntries {
            guard offset + 46 <= central.count else {
                throw ZipReadError.corrupt("truncated central directory entry #\(emitted + 1)")
            }
            guard u32(central, offset) == centralSignature else {
                throw ZipReadError.corrupt("bad central directory signature at entry #\(emitted + 1)")
            }
            let versionMadeBy = u16(central, offset + 4) ?? 0
            let flags = u16(central, offset + 8) ?? 0
            let dosTime = u16(central, offset + 12) ?? 0
            let dosDate = u16(central, offset + 14) ?? 0
            var uncompressedSize = Int64(u32(central, offset + 24) ?? 0)
            let nameLength = Int(u16(central, offset + 28) ?? 0)
            let extraLength = Int(u16(central, offset + 30) ?? 0)
            let commentLength = Int(u16(central, offset + 32) ?? 0)
            let externalAttributes = u32(central, offset + 38) ?? 0
            let recordLength = 46 + nameLength + extraLength + commentLength
            guard offset + recordLength <= central.count else {
                throw ZipReadError.corrupt("truncated central directory entry #\(emitted + 1)")
            }
            let nameData = central.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            let extraData = central.subdata(in: (offset + 46 + nameLength)..<(offset + 46 + nameLength + extraLength))
            offset += recordLength
            emitted += 1

            let (name, decodingIssue) = decodeName(nameData, utf8Flag: (flags & 0x0800) != 0)
            var kind = EntryKind.file
            if name.hasSuffix("/") {
                kind = .directory
            }
            let unixMode = UInt16((externalAttributes >> 16) & 0xFFFF)
            let madeByUnix = (versionMadeBy >> 8) == 3
            if madeByUnix, unixMode != 0 {
                switch unixMode & 0xF000 {
                case 0xA000: kind = .symlink
                case 0x4000: kind = .directory
                case 0x1000, 0x2000, 0x6000, 0xC000: kind = .special
                default: break
                }
            }
            if (externalAttributes & 0x10) != 0, kind == .file {
                kind = .directory
            }

            var modified: Date?
            var extraOffset = 0
            while extraOffset + 4 <= extraData.count {
                let tag = u16(extraData, extraOffset) ?? 0
                let length = Int(u16(extraData, extraOffset + 2) ?? 0)
                guard extraOffset + 4 + length <= extraData.count else { break }
                if tag == 0x5455, length >= 5 {
                    let timestampFlags = extraData[extraData.startIndex + extraOffset + 4]
                    if timestampFlags & 0x01 != 0 {
                        if let unixTime = u32(extraData, extraOffset + 5) {
                            modified = Date(timeIntervalSince1970: Double(unixTime))
                        }
                    }
                } else if tag == 0x0001, uncompressedSize == 0xFFFF_FFFF {
                    if let size64 = u64(extraData, extraOffset + 4) {
                        uncompressedSize = Int64(bitPattern: size64)
                    }
                }
                extraOffset += 4 + length
            }
            if modified == nil {
                modified = dateFromDOS(dosDate: dosDate, dosTime: dosTime)
            }

            let size: Int64? = kind == .directory ? nil : uncompressedSize
            let record = ZipCentralRecord(name: name,
                                          kind: kind,
                                          size: size,
                                          modified: modified,
                                          encrypted: (flags & 0x0001) != 0,
                                          hasDOSUTF8Name: versionMadeBy >> 8 == 0 && flags & 0x0800 != 0
                                              && nameData.contains { $0 >= 0x80 },
                                          hadDecodingIssue: decodingIssue)
            try emit(record)
            progress?(Double(emitted) / Double(totalEntries), emitted)
        }
    }

    private static func findLastSignature(_ signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 4 else { return nil }
        var index = data.count - 4
        while index >= 0 {
            if u32(data, index) == signature { return index }
            index -= 1
        }
        return nil
    }

    private static func decodeName(_ data: Data, utf8Flag: Bool) -> (String, Bool) {
        if utf8Flag, let value = String(data: data, encoding: .utf8) {
            return (value, false)
        }
        if let value = String(data: data, encoding: .utf8) {
            return (value, false)
        }
        // ZipCrypto/legacy archives may not be UTF-8; replace invalid sequences (FR-22).
        return (String(decoding: data, as: UTF8.self), true)
    }

    private static func dateFromDOS(dosDate: UInt16, dosTime: UInt16) -> Date? {
        let year = 1980 + Int((dosDate >> 9) & 0x7F)
        let month = Int((dosDate >> 5) & 0x0F)
        let day = Int(dosDate & 0x1F)
        let hour = Int((dosTime >> 11) & 0x1F)
        let minute = Int((dosTime >> 5) & 0x3F)
        let second = Int(dosTime & 0x1F) * 2
        guard month >= 1, month <= 12, day >= 1, day <= 31, hour <= 23, minute <= 59, second <= 59 else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)
    }

    // MARK: little-endian readers

    private static func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func u64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(data[data.startIndex + offset + index]) << (8 * UInt64(index))
        }
        return value
    }
}

/// ZIP engine: native central-directory listing + system `unzip` extraction into staging.
public final class ZipEngine: ArchiveEngine {
    private let runner: ProcessRunning
    private let zip: URL
    private let unzip: URL
    private let diagnostic: DiagnosticHandler?

    public init(runner: ProcessRunning, zip: URL, unzip: URL, diagnostic: DiagnosticHandler? = nil) {
        self.runner = runner
        self.zip = zip
        self.unzip = unzip
        self.diagnostic = diagnostic
    }

    public var name: String { "unzip" }

    public func listEntries(archive: URL, password: String?, emit: @escaping (ArchiveEntry) throws -> Void) throws {
        try listEntries(archive: archive, progress: nil, emit: emit)
    }

    public func listEntries(archive: URL, progress: ((Double, Int) -> Void)?,
                            emit: @escaping (ArchiveEntry) throws -> Void) throws {
        var decodingIssues = 0
        do {
            try ZipCentralDirectoryReader.read(archive: archive, progress: progress) { record in
                if record.hadDecodingIssue { decodingIssues += 1 }
                var entry = ArchiveEntry(path: record.name,
                                         kind: record.kind,
                                         size: record.size,
                                         modified: record.modified,
                                         linkTarget: nil,
                                         isEncrypted: record.encrypted)
                entry.hasDOSUTF8Name = record.hasDOSUTF8Name
                try emit(entry)
            }
        } catch let error as ZipReadError {
            let code: ExitCode = {
                if case .io = error { return .ioError }
                return .corruptArchive
            }()
            throw OrzipError(code, subject: archive.lastPathComponent,
                             message: "invalid ZIP archive: \(error.description)")
        }
        if decodingIssues > 0 {
            diagnostic?(archive.lastPathComponent,
                         "\(decodingIssues) entry name(s) were not valid UTF-8; replaced invalid bytes with U+FFFD")
        }
    }

    public func extract(archive: URL, to staging: URL, entries: [ArchiveEntry], password: String?) throws {
        let encrypted = entries.contains { $0.isEncrypted }
        if encrypted && password == nil {
            throw OrzipError(.password,
                             subject: archive.lastPathComponent,
                             message: "archive is encrypted; provide --password <password> (ZipCrypto)")
        }
        // Apple's unzip recodes UTF-8 names marked as DOS/OEM, even with the UTF-8 flag set.
        if entries.contains(where: { $0.hasDOSUTF8Name }) {
            let tar = SystemTool.tar.url
            var arguments = ["--no-mac-metadata", "-xf", archive.path, "-C", staging.path]
            if encrypted, let password { arguments += ["--passphrase", password] }
            let result = try runner.run(executable: tar, arguments: arguments,
                                        environment: ["LC_ALL": "en_US.UTF-8"])
            if let code = EngineErrorMapping.tar(result.status, stderr: result.stderrText) {
                if encrypted && result.stderrText.localizedCaseInsensitiveContains("passphrase") {
                    throw OrzipError(.password, subject: archive.lastPathComponent,
                                     message: "incorrect password; enter the correct archive password")
                }
                throw OrzipError(code, subject: archive.lastPathComponent,
                                 message: "ZIP extraction failed (tar exit \(result.status)): \(result.stderrFirstLine)")
            }
            return
        }
        // Quiet mode suppresses even incorrect-password diagnostics in Apple's unzip.
        var arguments = encrypted ? ["-o"] : ["-o", "-qq"]
        if let password {
            arguments += ["-P", password]
        }
        arguments += [archive.path, "-d", staging.path]
        let result = try runner.run(executable: unzip, arguments: arguments)
        // unzip may return warning status 1 when it creates unencrypted directories
        // but skips encrypted files. Do not publish that incomplete tree as success.
        if result.status != 0, encrypted,
           result.stderrText.localizedCaseInsensitiveContains("incorrect password") {
            throw OrzipError(.password, subject: archive.lastPathComponent,
                             message: "incorrect password; enter the correct archive password")
        }
        if let code = EngineErrorMapping.unzip(result.status) {
            let reason: String
            switch code {
            case .password:
                reason = "incorrect or missing password (unzip exit \(result.status)); pass the correct --password"
            case .corruptArchive:
                reason = "archive is corrupt, truncated, or uses an unsupported feature (unzip exit \(result.status)): \(result.stderrFirstLine)"
            default:
                reason = "unzip exited \(result.status): \(result.stderrFirstLine)"
            }
            throw OrzipError(code, subject: archive.lastPathComponent, message: reason)
        }
        if result.status == 1, !result.stderrText.isEmpty {
            diagnostic?(archive.lastPathComponent, "unzip reported warnings: \(result.stderrFirstLine)")
        }
    }
}
