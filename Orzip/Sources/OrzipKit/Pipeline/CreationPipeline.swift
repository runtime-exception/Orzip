import Foundation

public struct CreateOptions {
    public var level: Int?
    public var password: String?
    public var splitMegabytes: Int?

    public init(level: Int? = nil, password: String? = nil, splitMegabytes: Int? = nil) {
        self.level = level
        self.password = password
        self.splitMegabytes = splitMegabytes
    }
}

/// Archive creation for `.zip` and `.tar.gz` (FR-40 … FR-48).
///
/// Inputs are materialized into a private staging tree (hard links where possible) so that the
/// archive-internal paths are deterministic, then a temporary hidden output is written and
/// atomically renamed into place.
public final class CreationPipeline {
    private enum CreateFormat {
        case zip
        case tarGz
    }

    private let dependencies: EngineDependencies
    private let reporter: Reporter
    private let fileManager = FileManager.default

    public init(dependencies: EngineDependencies, reporter: Reporter) {
        self.dependencies = dependencies
        self.reporter = reporter
    }

    public func run(outputPath: String, inputs: [String], options: CreateOptions) throws -> ExitCode {
        let output = PathUtilities.absolute(outputPath)

        // ---- Parse-level validation (exit 2) ----
        let format: CreateFormat
        let lower = outputPath.lowercased()
        if lower.hasSuffix(".zip") {
            format = .zip
        } else if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") {
            format = .tarGz
        } else {
            throw OrzipError(.unsupportedFormat, subject: outputPath,
                             message: "unsupported output format; use .zip or .tar.gz/.tgz")
        }

        let level = options.level ?? 6
        guard (0...9).contains(level) else {
            throw OrzipError(.usage, subject: outputPath, message: "--level must be an integer between 0 and 9")
        }
        if format == .tarGz && level == 0 {
            throw OrzipError(.usage, subject: outputPath,
                             message: "gzip has no store mode; --level 0 is not supported for .tar.gz (use 1-9)")
        }
        if options.password != nil && format != .zip {
            throw OrzipError(.usage, subject: outputPath, message: "--password is only supported for .zip output")
        }
        if let split = options.splitMegabytes {
            if format != .zip {
                throw OrzipError(.usage, subject: outputPath, message: "--split is only supported for .zip output")
            }
            guard split >= 1 else {
                throw OrzipError(.usage, subject: outputPath, message: "--split must be an integer >= 1 (megabytes)")
            }
        }

        // ---- Input validation (exit 7) ----
        struct ResolvedInput {
            let raw: String
            let url: URL
            let archivePath: String
        }
        var resolvedInputs: [ResolvedInput] = []
        for raw in inputs {
            try dependencies.operation?.checkCancellation()
            let url = PathUtilities.absolute(raw)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw OrzipError(.ioError, subject: raw, message: "input does not exist (\(url.path))")
            }
            guard fileManager.isReadableFile(atPath: url.path) else {
                throw OrzipError(.ioError, subject: raw, message: "input is not readable (\(url.path)); check permissions")
            }
            let archivePath = Self.archivePath(for: raw, absoluteURL: url)
            guard !archivePath.isEmpty, archivePath != "." else {
                throw OrzipError(.usage, subject: raw, message: "cannot derive an archive path for this input")
            }
            resolvedInputs.append(ResolvedInput(raw: raw, url: url, archivePath: archivePath))
        }

        // ---- Output/input relationship (exit 2) then output existence (exit 7) ----
        let outputStandardPath = PathUtilities.canonicalPath(output)
        for input in resolvedInputs {
            let inputPath = PathUtilities.canonicalPath(input.url)
            if inputPath == outputStandardPath {
                throw OrzipError(.usage, subject: outputPath, message: "output path must differ from every input")
            }
            var isDirectory: ObjCBool = false
            fileManager.fileExists(atPath: inputPath, isDirectory: &isDirectory)
            if isDirectory.boolValue, outputStandardPath.hasPrefix(inputPath + "/") {
                throw OrzipError(.usage, subject: outputPath,
                                 message: "output must not be located inside an input directory (\(input.raw))")
            }
        }
        if fileManager.fileExists(atPath: output.path) {
            throw OrzipError(.ioError, subject: outputPath,
                             message: "output already exists; remove it first (MVP has no --force)")
        }
        let outputParent = output.deletingLastPathComponent()
        var parentIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: outputParent.path, isDirectory: &parentIsDirectory),
              parentIsDirectory.boolValue else {
            throw OrzipError(.ioError, subject: outputPath,
                             message: "output directory does not exist (\(outputParent.path))")
        }

        // ---- Tools (exit 8) ----
        let tool: URL
        switch format {
        case .zip:
            tool = try ToolLocator.require([.zip])[.zip]!
        case .tarGz:
            tool = try ToolLocator.require([.tar])[.tar]!
        }

        // ---- Staging tree ----
        let staging = try StagingManager.shared.createStagingDirectory(near: output)
        defer { StagingManager.shared.removeDirectory(staging) }
        var orderedArchivePaths: [String] = []
        var seenArchivePaths = Set<String>()
        do {
            for input in resolvedInputs {
                if seenArchivePaths.contains(input.archivePath) {
                    reporter.warning(input.raw,
                                     "duplicate archive path '\(input.archivePath)'; keeping the last occurrence")
                    let target = staging.appendingPathComponent(input.archivePath)
                    try? fileManager.removeItem(at: target)
                } else {
                    seenArchivePaths.insert(input.archivePath)
                    orderedArchivePaths.append(input.archivePath)
                }
                let target = staging.appendingPathComponent(input.archivePath)
                try materialize(from: input.url, to: target)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let reason = (error as? OrzipError)?.message ?? error.localizedDescription
            throw OrzipError(.ioError, subject: outputPath, message: "failed to prepare input files: \(reason)")
        }

        // Keep outputs separate from inputs and from previous/concurrent operations.
        let outputStaging = try StagingManager.shared.createStagingDirectory(near: output)
        defer { StagingManager.shared.removeDirectory(outputStaging) }
        let partialURL = outputStaging.appendingPathComponent(format == .zip ? "archive.zip" : "archive.tar.gz")

        // ---- Run the creation engine ----
        let result: ProcessResult
        switch format {
        case .zip:
            var arguments = ["-q", "-r", "-y", level == 0 ? "-0" : "-\(level)"]
            if let password = options.password {
                arguments += ["-P", password]
            }
            if let split = options.splitMegabytes {
                arguments += ["-s", "\(split)m"]
            }
            arguments.append(partialURL.path)
            arguments += orderedArchivePaths
            result = try dependencies.runner.run(executable: tool,
                                                 arguments: arguments,
                                                 currentDirectory: staging)
        case .tarGz:
            let arguments = ["-czf", partialURL.path,
                             "--options", "gzip:compression-level=\(level)"]
                + orderedArchivePaths
            result = try dependencies.runner.run(executable: tool,
                                                 arguments: arguments,
                                                 currentDirectory: staging,
                                                 environment: ["COPYFILE_DISABLE": "1"])
        }

        let failureCode: ExitCode?
        switch format {
        case .zip:
            failureCode = EngineErrorMapping.zip(result.status)
        case .tarGz:
            failureCode = EngineErrorMapping.tar(result.status, stderr: result.stderrText)
        }
        if let failureCode {
            let engineName = format == .zip ? "zip" : "tar"
            throw OrzipError(failureCode,
                             subject: outputPath,
                             message: "\(engineName) failed to create the archive (\(engineName) exit \(result.status)): \(result.stderrFirstLine)")
        }

        // ---- Publish the partial output atomically ----
        try dependencies.operation?.beginPublication()
        do {
            if options.splitMegabytes != nil {
                try publishSplitZip(partial: partialURL, output: output)
            } else {
                try publishSingle(partial: partialURL, output: output)
            }
        } catch {
            let reason = (error as? OrzipError)?.message ?? error.localizedDescription
            throw OrzipError(.ioError, subject: outputPath, message: "failed to finalize output: \(reason)")
        }

        return .ok
    }

    // MARK: - Staging materialization

    private func materialize(from source: URL, to target: URL) throws {
        try dependencies.operation?.checkCancellation()
        // Ensure the staged parent directory exists: file inputs may carry directory components
        // (e.g. `create out.zip sub/plain.txt`), and link/copy needs the parent to exist (FR-40).
        let parent = target.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parent.path) {
            try fileManager.createDirectory(at: parent,
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
        }
        if let linkTarget = try? fileManager.destinationOfSymbolicLink(atPath: source.path) {
            try? fileManager.removeItem(at: target)
            try fileManager.createSymbolicLink(atPath: target.path, withDestinationPath: linkTarget)
            return
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw OrzipError(.ioError, subject: source.lastPathComponent,
                             message: "input disappeared while staging")
        }
        if isDirectory.boolValue {
            if !fileManager.fileExists(atPath: target.path) {
                try fileManager.createDirectory(at: target,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
            }
            let names = try fileManager.contentsOfDirectory(atPath: source.path)
            for name in names {
                try materialize(from: source.appendingPathComponent(name),
                                to: target.appendingPathComponent(name))
            }
        } else {
            try? fileManager.removeItem(at: target)
            do {
                try fileManager.linkItem(at: source, to: target)
            } catch {
                try fileManager.copyItem(at: source, to: target)
            }
        }
    }

    // MARK: - Finalization

    private func publishSingle(partial: URL, output: URL) throws {
        guard fileManager.fileExists(atPath: partial.path) else {
            throw OrzipError(.ioError, subject: output.lastPathComponent,
                             message: "temporary archive was not produced")
        }
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: partial.path)
        // Staging is on the output volume. Never replace a file created after preflight.
        guard renamex_np(partial.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSFilePathErrorKey: output.path])
        }
    }

    private func publishSplitZip(partial: URL, output: URL) throws {
        let directory = partial.deletingLastPathComponent()
        let parts = try fileManager.contentsOfDirectory(atPath: directory.path)
            .filter { $0 != partial.lastPathComponent }.sorted()
        var transfers = parts.map { name in
            let source = directory.appendingPathComponent(name)
            let target = output.deletingPathExtension().appendingPathExtension(source.pathExtension)
            return (source, target)
        }
        transfers.append((partial, output)) // publish the main volume last
        for (source, target) in transfers {
            guard fileManager.fileExists(atPath: source.path) else {
                throw OrzipError(.ioError, subject: source.lastPathComponent, message: "missing split volume")
            }
            if (try? fileManager.attributesOfItem(atPath: target.path)) != nil {
                throw OrzipError(.ioError, subject: target.lastPathComponent,
                                 message: "output already exists: \(target.path)")
            }
        }
        var published: [URL] = []
        do {
            for (source, target) in transfers {
                try publishSingle(partial: source, output: target)
                published.append(target)
            }
        } catch {
            for target in published.reversed() { try? fileManager.removeItem(at: target) }
            throw error
        }
    }

    // MARK: - Archive paths

    /// Relative inputs keep their relative structure (leading `./` removed); absolute inputs (and
    /// inputs that cannot be represented, e.g. `../x`) contribute only their basename.
    static func archivePath(for raw: String, absoluteURL: URL) -> String {
        if raw.hasPrefix("/") {
            return absoluteURL.lastPathComponent
        }
        var path = raw
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasSuffix("/") { path.removeLast() }
        var components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        components = components.filter { $0 != "." }
        if components.isEmpty || components.contains("..") {
            return absoluteURL.lastPathComponent
        }
        return components.joined(separator: "/")
    }
}
