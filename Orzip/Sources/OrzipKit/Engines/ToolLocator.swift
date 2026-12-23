import Foundation

/// System tools used by the engines; paths are fixed to `/usr/bin` (FR-60).
public enum SystemTool: String, CaseIterable, Sendable {
    case zip
    case unzip
    case tar
    case hdiutil
    case gzip
    case bzip2
    case zipinfo

    public var path: String { "/usr/bin/" + rawValue }

    public var url: URL { URL(fileURLWithPath: path) }
}

public enum ToolLocator {
    /// Verifies that every requested tool exists and is executable (FR-60).
    @discardableResult
    public static func require(_ tools: [SystemTool], fileManager: FileManager = .default) throws -> [SystemTool: URL] {
        var resolved: [SystemTool: URL] = [:]
        for tool in tools {
            let url = tool.url
            guard fileManager.isExecutableFile(atPath: url.path) else {
                throw OrzipError(.toolMissing,
                                 subject: tool.rawValue,
                                 message: "required system tool missing or not executable at \(url.path); install the Xcode Command Line Tools")
            }
            resolved[tool] = url
        }
        return resolved
    }
}

/// Explicit overrides precede the bundled engine, PATH, then common installations.
public enum SevenZipResolution: Equatable {
    case found(URL)
    /// No usable override, bundled engine or installed executable was found.
    case notConfigured
    /// An explicit `--7zz` / `ORZIP_7ZZ` value was supplied but is not usable.
    case invalidOverride(String)
}

public enum SevenZipLocator {
    public static var bundledCandidates: [URL] {
        [Bundle.main.resourceURL?.appendingPathComponent("7zz"),
         Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("7zz")].compactMap { $0 }
        + [URL(fileURLWithPath: "/usr/local/libexec/orzip/7zz")]
    }

    public static let fallbackDirectories = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    public static func resolve(cliOverride: String?,
                               environment: [String: String],
                               fileManager: FileManager = .default,
                               bundledCandidates: [URL] = SevenZipLocator.bundledCandidates,
                               fallbackDirectories: [URL] = SevenZipLocator.fallbackDirectories) -> SevenZipResolution {
        if let cliOverride, !cliOverride.isEmpty {
            return executableURL(for: cliOverride, fileManager: fileManager)
                .map { .found($0) } ?? .invalidOverride(cliOverride)
        }
        if let envValue = environment["ORZIP_7ZZ"], !envValue.isEmpty {
            return executableURL(for: envValue, fileManager: fileManager)
                .map { .found($0) } ?? .invalidOverride(envValue)
        }
        for candidate in bundledCandidates {
            if let url = executableURL(for: candidate.path, fileManager: fileManager) { return .found(url) }
        }
        let pathValue = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for directory in pathValue.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true)
                .appendingPathComponent("7zz")
            if let url = executableURL(for: candidate.path, fileManager: fileManager) { return .found(url) }
        }
        for directory in fallbackDirectories {
            if let url = executableURL(for: directory.appendingPathComponent("7zz").path, fileManager: fileManager) { return .found(url) }
        }
        return .notConfigured
    }

    private static func executableURL(for path: String, fileManager: FileManager) -> URL? {
        let url: URL
        if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path)
        } else {
            url = PathUtilities.absolute(path)
        }
        var directory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue,
              fileManager.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Resolves 7zz or throws the exit-8 diagnostic mandated by FR-61.
    public static func require(cliOverride: String?,
                               environment: [String: String],
                               subject: String,
                               fileManager: FileManager = .default) throws -> URL {
        switch resolve(cliOverride: cliOverride, environment: environment, fileManager: fileManager) {
        case .found(let url):
            return url
        case .invalidOverride(let path):
            throw OrzipError(.toolMissing,
                             subject: subject,
                             message: "7zz not found or not executable at '\(path)'; install 7-Zip, set ORZIP_7ZZ, or pass --7zz <path>")
        case .notConfigured:
            throw OrzipError(.toolMissing,
                             subject: subject,
                             message: "7zz not available; 7z/rar/xz support requires 7-Zip. Install 7-Zip, set ORZIP_7ZZ, or pass --7zz <path>")
        }
    }
}
