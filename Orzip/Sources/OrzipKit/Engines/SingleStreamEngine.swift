import Foundation

/// Engine for bare single-stream `.gz` / `.bz2` / `.xz` files (FR-12, FR-63).
public final class SingleStreamEngine: ArchiveEngine {
    public enum Tool {
        case gzip(URL)
        case bzip2(URL)
        case sevenZip(URL)
    }

    private let runner: ProcessRunning
    private let tool: Tool
    private let diagnostic: DiagnosticHandler?

    public init(runner: ProcessRunning, tool: Tool, diagnostic: DiagnosticHandler? = nil) {
        self.runner = runner
        self.tool = tool
        self.diagnostic = diagnostic
    }

    public var name: String {
        switch tool {
        case .gzip: return "gzip"
        case .bzip2: return "bzip2"
        case .sevenZip: return "7zz"
        }
    }

    /// `s.txt.gz` -> `s.txt`; unknown/absent extension -> archive basename.
    public static func outputName(for archive: URL) -> String {
        let basename = archive.lastPathComponent
        let lower = basename.lowercased()
        for suffix in [".gz", ".bz2", ".xz"] where lower.hasSuffix(suffix) {
            let stem = String(basename.dropLast(suffix.count))
            return stem.isEmpty ? "data" : stem
        }
        let stem = (basename as NSString).deletingPathExtension
        return stem.isEmpty ? "data" : stem
    }

    public func listEntries(archive: URL, password: String?, emit: @escaping (ArchiveEntry) throws -> Void) throws {
        let name = Self.outputName(for: archive)
        var size: Int64?
        if case .gzip = tool {
            size = Self.gzipUncompressedSize(archive: archive)
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: archive.path)[.modificationDate]) as? Date
        try emit(ArchiveEntry(path: name, kind: .file, size: size, modified: modified))
    }

    /// gzip stores the uncompressed size modulo 2^32 in the last four bytes (ISIZE).
    static func gzipUncompressedSize(archive: URL) -> Int64? {
        guard let handle = FileHandle(forReadingAtPath: archive.path) else { return nil }
        defer { try? handle.close() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: archive.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value, size >= 4 else {
            return nil
        }
        do {
            try handle.seek(toOffset: UInt64(size - 4))
            guard let data = try handle.read(upToCount: 4), data.count == 4 else { return nil }
            let base = data.startIndex
            let value = UInt32(data[base])
                | (UInt32(data[base + 1]) << 8)
                | (UInt32(data[base + 2]) << 16)
                | (UInt32(data[base + 3]) << 24)
            return Int64(value)
        } catch {
            return nil
        }
    }

    public func extract(archive: URL, to staging: URL, entries: [ArchiveEntry], password: String?) throws {
        let name = Self.outputName(for: archive)
        let destination = staging.appendingPathComponent(name)
        let result: ProcessResult
        switch tool {
        case .gzip(let executable):
            result = try runner.run(executable: executable,
                                    arguments: ["-dc", archive.path],
                                    currentDirectory: nil,
                                    environment: nil,
                                    stdoutFile: destination,
                                    timeout: nil)
            if result.status != 0 {
                throw OrzipError(.corruptArchive,
                                 subject: archive.lastPathComponent,
                                 message: "gzip decompression failed (gzip exit \(result.status)): \(result.stderrFirstLine)")
            }
        case .bzip2(let executable):
            result = try runner.run(executable: executable,
                                    arguments: ["-dc", archive.path],
                                    currentDirectory: nil,
                                    environment: nil,
                                    stdoutFile: destination,
                                    timeout: nil)
            if result.status != 0 {
                throw OrzipError(.corruptArchive,
                                 subject: archive.lastPathComponent,
                                 message: "bzip2 decompression failed (bzip2 exit \(result.status)): \(result.stderrFirstLine)")
            }
        case .sevenZip(let executable):
            result = try runner.run(executable: executable,
                                    arguments: ["e", "-so", archive.path],
                                    currentDirectory: nil,
                                    environment: nil,
                                    stdoutFile: destination,
                                    timeout: nil)
            if let code = SevenZipEngine.mapFailure(status: result.status, stderr: result.stderrText) {
                throw OrzipError(code,
                                 subject: archive.lastPathComponent,
                                 message: "7zz could not decompress the .xz stream (7zz exit \(result.status)): \(result.stderrFirstLine)")
            }
        }
    }
}
