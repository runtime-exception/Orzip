import Foundation

/// DMG/ISO engine: read-only `hdiutil` attach, recursive enumeration, guaranteed detach
/// (FR-23, FR-37, FR-64).
public final class DiskImageEngine: ArchiveEngine {
    private let operation: ArchiveOperationControl?
    private let runner: ProcessRunning
    private let hdiutil: URL
    private let format: ArchiveFormat
    private let diagnostic: DiagnosticHandler?
    private let attachTimeout: TimeInterval = 30

    public init(runner: ProcessRunning,
                operation: ArchiveOperationControl? = nil,
                hdiutil: URL,
                format: ArchiveFormat,
                diagnostic: DiagnosticHandler? = nil) {
        self.operation = operation
        self.runner = runner
        self.hdiutil = hdiutil
        self.format = format
        self.diagnostic = diagnostic
    }

    public var name: String { "hdiutil" }

    private func attach(archive: URL, mountPoint: URL) throws {
        try operation?.checkCancellation()
        // Encrypted UDIF images encrypt their trailer, so the `koly` signature is missing.
        // Detect this before attaching: hdiutil would otherwise block on an authentication prompt.
        if format == .dmg, !Self.hasKolyTrailer(archive) {
            throw OrzipError(.password,
                             subject: archive.lastPathComponent,
                             message: "encrypted disk images are not supported; decrypt the image first")
        }
        let result = try runner.run(executable: hdiutil,
                                    arguments: ["attach", "-readonly", "-nobrowse", "-mountpoint", mountPoint.path, archive.path],
                                    currentDirectory: nil,
                                    environment: nil,
                                    stdoutFile: nil,
                                    timeout: attachTimeout)
        if result.timedOut {
            let code: ExitCode = (format == .dmg && !Self.hasKolyTrailer(archive)) ? .password : .ioError
            throw OrzipError(code,
                             subject: archive.lastPathComponent,
                             message: "hdiutil attach timed out after \(Int(attachTimeout))s (encrypted images are not supported)")
        }
        if var code = EngineErrorMapping.hdiutil(result.status, stderr: result.stderrText) {
            // Encrypted UDIF images encrypt their trailer as well, so the `koly` signature is
            // missing. hdiutil reports a localized "authentication error" for those.
            if code == .ioError, format == .dmg, !Self.hasKolyTrailer(archive) {
                code = .password
            }
            let reason: String
            switch code {
            case .password:
                reason = "encrypted disk images are not supported (hdiutil exit \(result.status)); decrypt it first"
            default:
                reason = "could not mount the disk image (hdiutil exit \(result.status)): \(result.stderrFirstLine)"
            }
            throw OrzipError(code, subject: archive.lastPathComponent, message: reason)
        }
    }

    /// A plain UDIF image ends with a 512-byte `koly` trailer; encrypted images do not.
    static func hasKolyTrailer(_ archive: URL) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: archive.path) else { return false }
        defer { try? handle.close() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: archive.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value, size >= 512 else {
            return false
        }
        do {
            try handle.seek(toOffset: UInt64(size - 512))
            guard let data = try handle.read(upToCount: 4), data.count == 4 else { return false }
            return data.elementsEqual(Data("koly".utf8))
        } catch {
            return false
        }
    }

    private func detach(mountPoint: URL) {
        for _ in 0..<2 {
            let result = try? runner.run(executable: hdiutil,
                                         arguments: ["detach", mountPoint.path, "-quiet"])
            if let result, result.status == 0 { return }
        }
        diagnostic?("hdiutil", "failed to detach mount point \(mountPoint.path); it may need manual `hdiutil detach`")
    }

    private func shouldOmitRootLink(named name: String, target: String?) -> Bool {
        // DMG installers can localize the Finder drop target. Omit the link from both the
        // manifest and the copy, using the literal target without following the link.
        target == "/Applications" && (name == "Applications" || format == .dmg)
    }

    /// Read the display name of the install target while the image is mounted.
    public func applicationsShortcutName(in mountPoint: URL) -> String? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: mountPoint.path)) ?? []
        return names.sorted().first { name in
            guard !name.hasPrefix(".") else { return false }
            let path = mountPoint.appendingPathComponent(name).path
            return shouldOmitRootLink(named: name, target: try? fm.destinationOfSymbolicLink(atPath: path))
        }
    }

    private func enumerate(mountPoint: URL, progress: ((Double, Int) -> Void)?) throws -> [ArchiveEntry] {
        let fm = FileManager.default
        var entries: [ArchiveEntry] = []

        func walk(_ directory: String, prefix: String, start: Double, span: Double) throws {
            let names: [String]
            do {
                names = try fm.contentsOfDirectory(atPath: directory)
            } catch {
                throw OrzipError(.ioError, subject: URL(fileURLWithPath: directory).lastPathComponent,
                                 message: "cannot read mounted directory: \(error.localizedDescription)")
            }
            // Each child owns a slice of this directory's progress. Subdivide it as
            // directories are discovered, without an extra walk to count their contents.
            let step = span / Double(max(1, names.count))
            for (index, name) in names.sorted().enumerated() {
                try operation?.checkCancellation()
                let childStart = start + Double(index) * step
                let child = directory + "/" + name
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                let linkTarget = try? fm.destinationOfSymbolicLink(atPath: child)
                if prefix.isEmpty && shouldOmitRootLink(named: name, target: linkTarget) { continue }
                let isSymlink = linkTarget != nil
                let attributes = try? fm.attributesOfItem(atPath: child)
                let isDirectory = attributes?[.type] as? FileAttributeType == .typeDirectory
                let size = (attributes?[.size] as? NSNumber)?.int64Value
                let modified = attributes?[.modificationDate] as? Date
                if isDirectory && !isSymlink {
                    entries.append(ArchiveEntry(path: relative + "/", kind: .directory, size: nil, modified: modified))
                    try walk(child, prefix: relative, start: childStart, span: step)
                } else {
                    entries.append(ArchiveEntry(path: relative,
                                                kind: isSymlink ? .symlink : .file,
                                                size: isSymlink ? nil : size,
                                                modified: modified,
                                                linkTarget: linkTarget))
                }
                progress?(childStart + step, entries.count)
            }
        }

        try walk(mountPoint.path, prefix: "", start: 0, span: 1)
        return entries
    }

    public func listEntries(archive: URL, password: String?, emit: @escaping (ArchiveEntry) throws -> Void) throws {
        try listEntries(archive: archive, password: password, onMounted: { _ in }, emit: emit)
    }

    /// The callback runs while the read-only volume is mounted; callers must copy any data they need.
    public func listEntries(archive: URL, password: String?, onMounted: (URL) throws -> Void,
                            scanProgress: ((Double, Int) -> Void)? = nil,
                            emit: @escaping (ArchiveEntry) throws -> Void) throws {
        let mountPoint = try StagingManager.shared.createTemporaryDirectory(prefix: ".orzip-mnt-")
        defer {
            detach(mountPoint: mountPoint)
            StagingManager.shared.removeDirectory(mountPoint)
        }
        try attach(archive: archive, mountPoint: mountPoint)
        try operation?.checkCancellation()
        try onMounted(mountPoint)
        for entry in try enumerate(mountPoint: mountPoint, progress: scanProgress) {
            try emit(entry)
        }
    }

    public func extract(archive: URL, to staging: URL, entries: [ArchiveEntry], password: String?) throws {
        let fm = FileManager.default
        // Keep the mount outside the payload tree, including for images containing `mnt`.
        let mountPoint = try StagingManager.shared.createStagingDirectory(near: staging)
        var mounted = false
        defer {
            if mounted { detach(mountPoint: mountPoint) }
            StagingManager.shared.removeDirectory(mountPoint)
        }
        try attach(archive: archive, mountPoint: mountPoint)
        mounted = true

        do {
            let names = try fm.contentsOfDirectory(atPath: mountPoint.path)
            for name in names {
                try operation?.checkCancellation()
                let source = mountPoint.appendingPathComponent(name)
                let linkTarget = try? fm.destinationOfSymbolicLink(atPath: source.path)
                if shouldOmitRootLink(named: name, target: linkTarget) { continue }
                // Foundation copies complete directories, permissions, extended attributes and
                // symbolic links without resolving framework links or rebuilding directories.
                try fm.copyItem(at: source, to: staging.appendingPathComponent(name))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as OrzipError {
            throw error
        } catch {
            throw OrzipError(.ioError, subject: archive.lastPathComponent,
                             message: "failed to copy mounted volume content: \(error.localizedDescription)")
        }

    }
}
