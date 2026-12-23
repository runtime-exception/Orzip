import Foundation

public struct ExtractionOptions {
    public var conflict: ConflictPolicy
    public var stripAuxiliary: Bool
    public var password: String?

    public init(conflict: ConflictPolicy = .rename, stripAuxiliary: Bool = false, password: String? = nil) {
        self.conflict = conflict
        self.stripAuxiliary = stripAuxiliary
        self.password = password
    }
}

/// Safe extraction pipeline: pre-flight → staging → link validation → conflict-aware publish
/// (FR-30, FR-33, FR-35, FR-36, FR-38; NFR-01, NFR-02, NFR-03).
public final class ExtractionPipeline {
    private let dependencies: EngineDependencies
    private let reporter: Reporter

    public init(dependencies: EngineDependencies, reporter: Reporter) {
        self.dependencies = dependencies
        self.reporter = reporter
    }

    public func run(archivePath: String,
                    destinationPath: String,
                    options: ExtractionOptions) throws -> ExitCode {
        try run(archivePath: archivePath, destinationPath: destinationPath, options: options,
                validateManifest: { _ in }, willValidate: {},
                beforePublish: { try dependencies.operation?.beginPublication() })
    }

    func run(archivePath: String, destinationPath: String, options: ExtractionOptions,
             validateManifest: ([ArchiveEntry]) throws -> Void,
             willValidate: () -> Void, beforePublish: () throws -> Void) throws -> ExitCode {
        let archive = try Self.requireReadableArchive(archivePath)

        let detection = try FormatDetector.detect(archiveURL: archive, subject: archivePath)
        if detection.extensionMismatch {
            reporter.warning(archivePath,
                             "file extension does not match the file content; using detected format \(detection.displayName)")
        }

        let provider = EngineProvider(dependencies: dependencies)
        try provider.preflight(for: detection)
        let engine = try provider.makeEngine(for: detection, archive: archive)

        var entries: [ArchiveEntry] = []
        try dependencies.operation?.checkCancellation()
        try engine.listEntries(archive: archive, password: options.password) { [dependencies] entry in
            try dependencies.operation?.checkCancellation()
            entries.append(entry)
        }

        let nameViolations = PathSafetyValidator.checkEntries(entries)
        if !nameViolations.isEmpty {
            throw Self.unsafeError(archive: archive, violations: nameViolations)
        }
        try validateManifest(entries)

        let destination = PathUtilities.absolute(destinationPath)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            var isDirectory: ObjCBool = false
            fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory)
            guard isDirectory.boolValue else {
                throw OrzipError(.ioError, subject: destinationPath,
                                 message: "destination exists and is not a directory")
            }
        }

        let publisher = Publisher(destination: destination,
                                  policy: options.conflict,
                                  stripAuxiliary: options.stripAuxiliary,
                                  isDiskImage: engine is DiskImageEngine,
                                  reporter: reporter)

        // Empty archives: create the destination and report an all-zero summary without
        // invoking extraction tools (which warn about "empty zipfile" and exit 1).
        if entries.isEmpty {
            try beforePublish()
            try publisher.prepare()
            reporter.data(ExtractionSummary().line)
            return .ok
        }

        // Engines are never allowed to write into the destination directly.
        let staging = try StagingManager.shared.createStagingDirectory(near: destination)
        do {
            try engine.extract(archive: archive, to: staging, entries: entries, password: options.password)

            try dependencies.operation?.checkCancellation()
            willValidate()
            let treeViolations = PathSafetyValidator.validateExtractedTree(at: staging)
            if !treeViolations.isEmpty {
                throw Self.unsafeError(archive: archive, violations: treeViolations)
            }

            try beforePublish()
            try publisher.prepare()
            let summary = publisher.publish(entries: entries, staging: staging)
            StagingManager.shared.removeDirectory(staging)
            if summary.failed > 0 {
                // FR-38: if not a single entry could be published this is an I/O failure, not a
                // partial result (AC-24.1 = extracted>0/failed=1 → 9; AC-24.2 = 0/n → 7).
                if summary.extracted == 0 {
                    throw OrzipError(.ioError,
                                     subject: destinationPath,
                                     message: "none of the \(summary.failed) entries could be published; check destination permissions and free space")
                }
                reporter.data(summary.line)
                return .partial
            }
            reporter.data(summary.line)
            return .ok
        } catch {
            StagingManager.shared.removeDirectory(staging)
            throw error
        }
    }

    static func requireReadableArchive(_ archivePath: String) throws -> URL {
        let archive = PathUtilities.absolute(archivePath)
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: archive.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw OrzipError(.ioError, subject: archivePath,
                             message: "archive not found or is not a regular file (\(archive.path))")
        }
        guard fileManager.isReadableFile(atPath: archive.path) else {
            throw OrzipError(.ioError, subject: archivePath,
                             message: "archive is not readable (\(archive.path)); check permissions")
        }
        return archive
    }

    static func unsafeError(archive: URL, violations: [SafetyViolation]) -> OrzipError {
        let first = violations[0]
        var message = "rejected the whole archive; nothing was extracted: \(first.description)"
        if violations.count > 1 {
            message += " (\(violations.count) violations in total; batch rejected)"
        }
        return OrzipError(.unsafePath, subject: archive.lastPathComponent, message: message)
    }
}

/// Conflict-aware publication of a validated staging tree into the destination directory.
final class Publisher {
    private let destination: URL
    private let policy: ConflictPolicy
    private let stripAuxiliary: Bool
    private let isDiskImage: Bool
    private let reporter: Reporter
    private let fileManager = FileManager.default

    private var directoryMappings: [String: String] = [:]

    private(set) var summary = ExtractionSummary()

    init(destination: URL, policy: ConflictPolicy, stripAuxiliary: Bool, isDiskImage: Bool = false, reporter: Reporter) {
        self.destination = destination
        self.policy = policy
        self.stripAuxiliary = stripAuxiliary
        self.isDiskImage = isDiskImage
        self.reporter = reporter
    }

    func prepare() throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw OrzipError(.ioError, subject: destination.lastPathComponent,
                                 message: "destination exists and is not a directory")
            }
        } else {
            do {
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            } catch {
                throw OrzipError(.ioError, subject: destination.lastPathComponent,
                                 message: "cannot create destination directory: \(error.localizedDescription)")
            }
        }
    }

    func publish(entries: [ArchiveEntry], staging: URL) -> ExtractionSummary {
        // Archives may legally contain the same path more than once (FR-31 "batch duplicates").
        // The staging tree only holds the last materialized entity, so a source that is still
        // referenced by a later entry must be copied instead of moved out of staging.
        var remainingReferences: [String: Int] = [:]
        for entry in entries {
            let path = entry.normalizedPath
            if !path.isEmpty {
                remainingReferences[path, default: 0] += 1
            }
        }

        let packages = Set(entries.compactMap { applicationRoot(for: $0, staging: staging) })
        var publishedPackages = Set<String>()
        for entry in entries {
            let path = entry.normalizedPath
            // Detect packages even when the manifest omits explicit directory records.
            if let package = packages.first(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                if publishedPackages.insert(package).inserted {
                    if stripAuxiliary && AuxiliaryFilter.shouldStrip(path: package) {
                        summary.skipped += 1
                    } else {
                        publishFile(entry: ArchiveEntry(path: package, kind: .directory),
                                    path: package, staging: staging, preserveSource: false,
                                    atomicPackage: true)
                    }
                }
                continue
            }
            if path.isEmpty {
                summary.skipped += 1
                continue
            }
            let preserveSource: Bool
            if let remaining = remainingReferences[path] {
                preserveSource = remaining > 1
                remainingReferences[path] = remaining - 1
            } else {
                preserveSource = false
            }
            if stripAuxiliary && (AuxiliaryFilter.shouldStrip(path: path) ||
                (isDiskImage && entry.kind == .file && AuxiliaryFilter.isDiskImageBackgroundFile(path))) {
                summary.skipped += 1
                continue
            }
            if entry.isDirectory {
                if let mapped = mapDirectory(path) {
                    summary.extracted += 1
                    let originalName = path.split(separator: "/").last.map(String.init) ?? path
                    let mappedName = mapped.split(separator: "/").last.map(String.init) ?? mapped
                    if originalName != mappedName { summary.renamed += 1 }
                }
            } else {
                publishFile(entry: entry, path: path, staging: staging, preserveSource: preserveSource)
            }
        }
        return summary
    }

    private func applicationRoot(for entry: ArchiveEntry, staging: URL) -> String? {
        let path = entry.normalizedPath
        var prefix = ""
        for component in path.split(separator: "/") {
            prefix = prefix.isEmpty ? String(component) : prefix + "/" + component
            if component.lowercased().hasSuffix(".app") {
                // A missing staged package must fail as a unit, never create an empty .app
                // and then attempt to publish its children separately.
                if prefix != path || entry.isDirectory { return prefix }
                let source = staging.appendingPathComponent(prefix)
                let attributes = try? fileManager.attributesOfItem(atPath: source.path)
                if attributes?[.type] as? FileAttributeType == .typeDirectory { return prefix }
            }
        }
        return nil
    }

    // MARK: - Files

    private func publishFile(entry: ArchiveEntry, path: String, staging: URL, preserveSource: Bool,
                             atomicPackage: Bool = false) {
        let parentPath: String
        if let slashIndex = path.lastIndex(of: "/") {
            parentPath = String(path[..<slashIndex])
        } else {
            parentPath = ""
        }
        let incomingName = path.split(separator: "/").last.map(String.init) ?? path

        let parentMapped: String
        if parentPath.isEmpty {
            parentMapped = ""
        } else if let mapped = mapDirectory(parentPath) {
            parentMapped = mapped
        } else {
            return
        }

        let resolution = resolve(name: incomingName, isDirectory: false, parent: parentMapped)
        let targetName: String
        var replaceExisting = false
        switch resolution {
        case .create(let name):
            targetName = name
        case .replace(let name):
            targetName = name
            replaceExisting = true
        case .rename(let name):
            targetName = name
        case .merge:
            targetName = incomingName
        case .skip:
            summary.skipped += 1
            return
        }

        let targetRelative = parentMapped.isEmpty ? targetName : parentMapped + "/" + targetName
        let targetURL = destination.appendingPathComponent(targetRelative)
        let sourceURL = staging.appendingPathComponent(path)
        do {
            if atomicPackage {
                try PackageTransfer.publish(source: sourceURL, target: targetURL, overwrite: replaceExisting)
            } else {
                try placeItem(source: sourceURL,
                              target: targetURL,
                              replaceExisting: replaceExisting,
                              preserveSource: preserveSource)
            }
            summary.extracted += 1
            if case .rename = resolution { summary.renamed += 1 }
        } catch {
            summary.failed += 1
            let reason = (error as? OrzipError)?.message ?? error.localizedDescription
            reporter.warning(entry.normalizedPath, "publish failed: \(reason)")
        }
    }

    private func placeItem(source: URL, target: URL, replaceExisting: Bool, preserveSource: Bool) throws {
        // lstat-style check must come first: `fileExists` follows symlinks and the link target may
        // already have been published (and therefore moved out of staging).
        let sourceIsSymlink = (try? fileManager.destinationOfSymbolicLink(atPath: source.path)) != nil
        var sourceIsDirectory: ObjCBool = false
        if !sourceIsSymlink {
            guard fileManager.fileExists(atPath: source.path, isDirectory: &sourceIsDirectory) else {
                throw OrzipError(.ioError, subject: source.lastPathComponent,
                                 message: "staged entry is missing")
            }
        }
        let targetIsSymlink = (try? fileManager.destinationOfSymbolicLink(atPath: target.path)) != nil
        let targetExists = fileManager.fileExists(atPath: target.path) || targetIsSymlink
        if targetExists {
            if replaceExisting {
                try fileManager.removeItem(at: target)
            } else if policy == .overwrite {
                try fileManager.removeItem(at: target)
            } else {
                throw OrzipError(.ioError, subject: target.lastPathComponent,
                                 message: "destination already exists")
            }
        }
        if sourceIsSymlink {
            let linkTarget = try fileManager.destinationOfSymbolicLink(atPath: source.path)
            try fileManager.createSymbolicLink(atPath: target.path, withDestinationPath: linkTarget)
            return
        }
        if sourceIsDirectory.boolValue {
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            return
        }
        if preserveSource {
            // Keep the staged source for a later duplicate entry of the same archive path.
            try fileManager.copyItem(at: source, to: target)
            return
        }
        do {
            try fileManager.moveItem(at: source, to: target)
        } catch {
            try fileManager.copyItem(at: source, to: target)
            try? fileManager.removeItem(at: source)
        }
    }

    // MARK: - Directories

    /// Maps an archive directory path to its destination-relative path, creating merged/renamed
    /// directories as required by the conflict policy. A nil result has already been counted as skipped or failed.
    private func mapDirectory(_ archivePath: String) -> String? {
        if let mapped = directoryMappings[archivePath] { return mapped }
        let components = archivePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var archivePrefix = ""
        var mappedPrefix = ""
        for component in components {
            archivePrefix = archivePrefix.isEmpty ? component : archivePrefix + "/" + component
            if let mapped = directoryMappings[archivePrefix] {
                mappedPrefix = mapped
                continue
            }
            let parentMapped = mappedPrefix
            let resolution = resolve(name: component, isDirectory: true, parent: parentMapped)
            let targetName: String
            var replaceExisting = false
            switch resolution {
            case .create(let name):
                targetName = name
            case .replace(let name):
                targetName = name
                replaceExisting = true
            case .rename(let name):
                targetName = name
            case .merge:
                targetName = component
            case .skip:
                summary.skipped += 1
                return nil
            }
            let candidateRelative = parentMapped.isEmpty ? targetName : parentMapped + "/" + targetName
            let candidateURL = destination.appendingPathComponent(candidateRelative)
            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: candidateURL.path, isDirectory: &isDirectory)
            do {
                if exists && !isDirectory.boolValue {
                    if replaceExisting {
                        try fileManager.removeItem(at: candidateURL)
                        try fileManager.createDirectory(at: candidateURL, withIntermediateDirectories: false)
                    } else {
                        // rename produced a fresh name; create it.
                        try fileManager.createDirectory(at: candidateURL, withIntermediateDirectories: false)
                    }
                } else if !exists {
                    try fileManager.createDirectory(at: candidateURL, withIntermediateDirectories: false)
                }
            } catch {
                summary.failed += 1
                reporter.warning(archivePrefix, "cannot create destination directory: \(error.localizedDescription)")
                return nil
            }
            directoryMappings[archivePrefix] = candidateRelative
            mappedPrefix = candidateRelative
        }
        return directoryMappings[archivePath]
    }

    /// Ask the filesystem so candidate names follow the actual destination's case and Unicode rules.
    private func resolve(name: String, isDirectory: Bool, parent: String) -> ConflictResolution {
        let directory = parent.isEmpty ? destination : destination.appendingPathComponent(parent)
        return ConflictResolver(policy: policy).resolve(incomingName: name, isDirectory: isDirectory) { candidate in
            let path = directory.appendingPathComponent(candidate).path
            var kind: ObjCBool = false
            if self.fileManager.fileExists(atPath: path, isDirectory: &kind) { return kind.boolValue }
            // A dangling link also occupies its name.
            return (try? self.fileManager.destinationOfSymbolicLink(atPath: path)) == nil ? nil : false
        }
    }
}
