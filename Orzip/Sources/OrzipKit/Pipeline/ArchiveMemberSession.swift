import CryptoKit
import Darwin
import Foundation

/// Owns a validated, private archive snapshot for previews and delayed file promises.
/// Callers retain the session while using its URLs. All I/O must run off the UI thread.
public final class ArchiveMemberSession: @unchecked Sendable {
    public let archive: URL
    private let password: String?
    private let identity: Identity
    private let contentDigest: SHA256.Digest
    private let lock = NSLock()
    private var cache: URL?

    public convenience init(archive: URL, password: String? = nil, readProgress: ((Double) -> Void)? = nil) throws {
        try self.init(archive: archive, password: password) { bytes, size in
            if size > 0 { readProgress?(min(1, Double(bytes) / Double(size))) }
        }
    }

    public init(archive: URL, password: String? = nil, onRead: @escaping (Int64, Int64) throws -> Void) throws {
        self.archive = archive.standardizedFileURL
        self.password = password
        self.identity = try Identity(archive)
        let size = self.identity.size
        self.contentDigest = try Self.digest(self.archive) { bytes in
            try onRead(bytes, size)
        }
        try validateSource(onRead: onRead)
    }

    deinit {
        if let cache { StagingManager.shared.removeDirectory(cache) }
    }

    /// Password retries keep the identity captured when the archive was opened.
    public func replacingPassword(_ password: String?) throws -> ArchiveMemberSession {
        try validateSource()
        return ArchiveMemberSession(archive: archive, password: password, identity: identity, contentDigest: contentDigest)
    }

    private init(archive: URL, password: String?, identity: Identity, contentDigest: SHA256.Digest) {
        self.archive = archive; self.password = password; self.identity = identity; self.contentDigest = contentDigest
    }

    public func validateSource(onRead: ((Int64, Int64) throws -> Void)? = nil) throws {
        let current = try Identity(archive)
        // ctime also changes for Finder tags, quarantine and hdiutil checksum xattrs.
        // Only re-read content when metadata changed; keep detecting same-size rewrites.
        guard try current == identity || (current.matchesContentMetadata(identity) &&
            Self.digest(archive, didRead: { try onRead?($0, current.size) }) == contentDigest && Identity(archive) == current) else {
            throw OrzipError(.ioError, subject: archive.lastPathComponent,
                             message: "归档已变化，请重新打开后再预览或拖出。")
        }
    }

    /// Returns a safe local URL, resolving standalone links inside the validated cache.
    public func fileURL(for path: String) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        return try memberURL(path)
    }

    /// Keep editor changes out of the validated content tree. The session owns these temporary copies.
    public func documentCopy(for path: String) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        let source = try memberURL(path)
        guard let cache, try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw OrzipError(.unsafePath, subject: path, message: "请选择普通文件。")
        }
        let folder = cache.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appendingPathComponent(ArchiveEntry(path: path).basename)
        try FileManager.default.copyItem(at: source, to: target)
        try validateSource()
        return target
    }

    /// Writes one promised item at the exact destination assigned by the receiver.
    /// A sibling staging directory keeps failed copies out of the final destination.
    public func writeMember(_ path: String, to destination: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let target = destination.standardizedFileURL
        guard !PackageTransfer.exists(target) else {
            throw OrzipError(.ioError, subject: target.lastPathComponent, message: "目标已存在，未覆盖原文件。")
        }
        let staging = try StagingManager.shared.createStagingDirectory(near: target)
        defer { StagingManager.shared.removeDirectory(staging) }
        let incoming = staging.appendingPathComponent("item")
        try stageMember(path, at: incoming, control: nil)
        try validateSource()
        // moveItem fails if a competing writer creates target during the copy.
        try fm.moveItem(at: incoming, to: target)
    }

    /// Prepare all selections before publishing so cancellation and password retries leave no output.
    public func extractSelection(_ paths: [String], into directory: URL, control: ArchiveOperationControl) throws {
        lock.lock()
        defer { lock.unlock() }
        try control.checkCancellation()
        let staging = try StagingManager.shared.createStagingDirectory(near: directory.appendingPathComponent("item"))
        defer { StagingManager.shared.removeDirectory(staging) }
        let selected = Self.topLevelPaths(paths)
        for (index, path) in selected.enumerated() {
            try control.checkCancellation()
            try stageMember(path, at: staging.appendingPathComponent(String(index)), control: control)
        }
        try validateSource()
        try control.beginPublication()
        for (index, path) in selected.enumerated() {
            let name = ArchiveEntry(path: path).basename
            var target = directory.appendingPathComponent(name)
            var suffix = 1
            while PackageTransfer.exists(target) {
                let next = ConflictResolver.renamed(name, index: suffix, isDirectory: false)
                target = directory.appendingPathComponent(next)
                suffix += 1
            }
            try FileManager.default.moveItem(at: staging.appendingPathComponent(String(index)), to: target)
        }
    }

    private func stageMember(_ path: String, at incoming: URL, control: ArchiveOperationControl?) throws {
        let source = try memberURL(path, control: control)
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        fm.fileExists(atPath: source.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            let violations = PathSafetyValidator.validateExtractedTree(at: source)
            guard violations.isEmpty else {
                throw OrzipError(.unsafePath, subject: path, message: "所选文件夹包含指向文件夹外部的链接，请选择包含链接目标的上级文件夹。")
            }
        }
        try control?.checkCancellation()
        try fm.copyItem(at: source, to: incoming)
    }

    public static func topLevelPaths(_ paths: [String]) -> [String] {
        var result: [String] = []
        for path in Set(paths).sorted() {
            if !result.contains(where: { path.hasPrefix($0 + "/") }) { result.append(path) }
        }
        return result
    }

    private func memberURL(_ path: String, control: ArchiveOperationControl? = nil) throws -> URL {
        guard PathSafetyValidator.checkEntryName(path) == nil,
              ArchiveEntry(path: path).normalizedPath == path, !path.contains("\\") else {
            throw OrzipError(.unsafePath, subject: path, message: "无效的归档内路径。")
        }
        try validateSource()
        if cache == nil {
            let temporary = try StagingManager.shared.createTemporaryDirectory(prefix: "orzip-members-")
            do {
                let dependencies = control.map { EngineDependencies(operation: $0) } ?? EngineDependencies(runner: ProcessRunner())
                let pipeline = ExtractionPipeline(dependencies: dependencies,
                                                  reporter: Reporter(stdout: StringOutput(), stderr: StringOutput()))
                let code = try pipeline.run(archivePath: archive.path, destinationPath: temporary.appendingPathComponent("content").path,
                                            options: ExtractionOptions(password: password),
                                            validateManifest: { _ in }, willValidate: {},
                                            beforePublish: { try control?.checkCancellation() })
                guard code == .ok else {
                    throw OrzipError(.ioError, subject: archive.lastPathComponent, message: "归档未完整读取，无法预览或拖出。")
                }
                try validateSource()
                cache = temporary
            } catch {
                StagingManager.shared.removeDirectory(temporary)
                throw error
            }
        }
        let root = cache!.appendingPathComponent("content").resolvingSymlinksInPath()
        let member = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard member.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: member.path) else {
            throw OrzipError(.ioError, subject: path, message: "归档内项目不存在或链接不可用。")
        }
        return member
    }

    private static func digest(_ url: URL, didRead: ((Int64) throws -> Void)? = nil) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes: Int64 = 0
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hash.update(data: chunk)
            bytes += Int64(chunk.count)
            try didRead?(bytes)
        }
        return hash.finalize()
    }

    private struct Identity: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        func matchesContentMetadata(_ other: Identity) -> Bool {
            device == other.device && inode == other.inode && size == other.size &&
            modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos
        }

        init(_ url: URL) throws {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw OrzipError(.ioError, subject: url.lastPathComponent, message: "无法读取源归档，请重新打开。")
            }
            device = info.st_dev; inode = info.st_ino; size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
        }
    }
}
