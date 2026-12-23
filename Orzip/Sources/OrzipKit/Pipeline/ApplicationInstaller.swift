import Darwin
import Foundation

/// Installs a validated application, replacing an existing package only after confirmation.
/// The caller chooses the destination and handles confirmation or permission failures.
public final class ApplicationInstaller {
    public enum Phase: Sendable { case verifying, installing }
    private let dependencies: EngineDependencies

    public init(dependencies: EngineDependencies = EngineDependencies(runner: ProcessRunner())) {
        self.dependencies = dependencies
    }

    @discardableResult
    public func install(archive: URL, applicationPath: String, destinationDirectory: URL,
                        password: String? = nil,
                        phaseChanged: (Phase) -> Void = { _ in },
                        confirmReplacement: ((ApplicationReplacement) -> Bool)? = nil,
                        copyProgress: ((ApplicationCopyProgress) -> Void)? = nil) throws -> URL {
        try dependencies.operation?.checkCancellation()
        let components = applicationPath.split(separator: "/", omittingEmptySubsequences: false)
        guard PathSafetyValidator.checkEntryName(applicationPath) == nil,
              !components.contains(""), !components.contains("."),
              !applicationPath.contains("\\"),
              applicationPath.lowercased().hasSuffix(".app") else {
            throw OrzipError(.unsafePath, subject: applicationPath, message: "select an exact relative .app directory path")
        }
        let fm = FileManager.default
        let requestedDestination = destinationDirectory.standardizedFileURL
        guard (try? fm.destinationOfSymbolicLink(atPath: requestedDestination.path)) == nil else {
            throw OrzipError(.unsafePath, subject: requestedDestination.path, message: "installation destination is a symbolic link")
        }
        // Canonicalize ancestors (including macOS /var -> /private/var) before writing, so
        // a parent alias cannot redirect the eventual package publication.
        let destination = requestedDestination.resolvingSymlinksInPath()
        let attributes = try fm.attributesOfItem(atPath: destination.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw OrzipError(.ioError, subject: destination.path, message: "installation destination must be an existing directory")
        }
        let target = destination.appendingPathComponent(String(components.last!))
        guard !PackageTransfer.exists(target) || confirmReplacement != nil else {
            throw OrzipError(.ioError, subject: target.lastPathComponent, message: "application already exists; choose another destination")
        }
        let temporary = try StagingManager.shared.createTemporaryDirectory(prefix: ".orzip-install-")
        defer { StagingManager.shared.removeDirectory(temporary) }
        let payload = temporary.appendingPathComponent("payload")
        let reporter = Reporter(stdout: StringOutput(), stderr: StringOutput())
        // Validate the entire manifest and materialized tree, including unrelated entries.
        // Engines currently extract complete archives; package selection happens after validation.
        let result = try ExtractionPipeline(dependencies: dependencies, reporter: reporter).run(
            archivePath: archive.path, destinationPath: payload.path,
            options: ExtractionOptions(conflict: .overwrite, password: password),
            validateManifest: { entries in
                guard entries.contains(where: {
                    ($0.normalizedPath == applicationPath && $0.isDirectory) ||
                    $0.normalizedPath.hasPrefix(applicationPath + "/")
                }) else {
                    throw OrzipError(.ioError, subject: applicationPath, message: "selected application is not in the archive manifest")
                }
            },
            willValidate: { phaseChanged(.verifying) },
            // This payload is private. Only the final rename into the chosen
            // destination must exclude cancellation.
            beforePublish: { try dependencies.operation?.checkCancellation() })
        try dependencies.operation?.checkCancellation()
        guard result == .ok else {
            throw OrzipError(.ioError, subject: archive.lastPathComponent, message: "archive could not be fully staged")
        }
        let application = payload.appendingPathComponent(applicationPath)
        try Self.validateApplication(at: application)
        // Validate again relative to the package itself: installing must not strand links that
        // point to other archive entries outside the selected app.
        let violations = PathSafetyValidator.validateExtractedTree(at: application)
        guard violations.isEmpty else {
            throw ExtractionPipeline.unsafeError(archive: archive, violations: violations)
        }
        try dependencies.operation?.checkCancellation()
        var approvedTarget: ApplicationTargetSnapshot?
        if PackageTransfer.exists(target) {
            guard let confirmReplacement else {
                throw OrzipError(.ioError, subject: target.lastPathComponent, message: "application already exists; choose another destination")
            }
            let snapshot = try ApplicationTargetSnapshot(target)
            let replacement = ApplicationReplacement(target: target, installedInfo: snapshot.info,
                incomingInfo: try Data(contentsOf: application.appendingPathComponent("Contents/Info.plist")))
            guard confirmReplacement(replacement) else { throw ApplicationInstallationCancelled.cancelled }
            approvedTarget = snapshot
        }
        try dependencies.operation?.checkCancellation()
        phaseChanged(.installing)
        try PackageTransfer.publish(source: application, target: target, overwrite: approvedTarget != nil,
                                    validateTarget: {
                                        try approvedTarget?.validate(target)
                                        try dependencies.operation?.beginPublication()
                                    },
                                    progress: copyProgress)
        return target
    }

    private static func validateApplication(at application: URL) throws {
        let fm = FileManager.default
        func invalid(_ message: String) -> OrzipError {
            OrzipError(.ioError, subject: application.lastPathComponent, message: message)
        }
        guard (try? fm.attributesOfItem(atPath: application.path)[.type]) as? FileAttributeType == .typeDirectory else {
            throw invalid("selected application is not a regular directory")
        }
        let contents = application.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundlePackageType"] as? String == "APPL",
              let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty, executableName != ".", executableName != "..",
              !executableName.contains("/"), !executableName.contains("\\"), !executableName.contains("\0") else {
            throw invalid("application requires a valid Contents/Info.plist with CFBundlePackageType APPL and CFBundleExecutable")
        }
        let executable = contents.appendingPathComponent("MacOS").appendingPathComponent(executableName)
        var statInfo = stat()
        guard lstat(executable.path, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFREG,
              statInfo.st_mode & 0o111 != 0, fm.isExecutableFile(atPath: executable.path) else {
            throw invalid("CFBundleExecutable must name a regular executable file under Contents/MacOS")
        }
    }
}

public struct ApplicationCopyProgress: Equatable, Sendable {
    public let copiedBytes: Int64
    public let totalBytes: Int64

    public init(copiedBytes: Int64, totalBytes: Int64) {
        self.totalBytes = max(0, totalBytes)
        self.copiedBytes = max(0, min(copiedBytes, self.totalBytes))
    }

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(copiedBytes) / Double(totalBytes)
    }
}

/// Copy into a private sibling first, then rename whole packages. Existing apps are backed up
/// until the replacement is in place; a failed commit restores the complete previous package.
enum PackageTransfer {
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) ||
            (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func publish(source: URL, target: URL, overwrite: Bool,
                        validateTarget: () throws -> Void = {},
                        commit: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) },
                        progress: ((ApplicationCopyProgress) -> Void)? = nil) throws {
        let fm = FileManager.default
        let transaction = try StagingManager.shared.createStagingDirectory(near: target)
        let incoming = transaction.appendingPathComponent("incoming.app")
        let backup = transaction.appendingPathComponent("previous.app")
        var keepBackup = false
        defer { if !keepBackup { StagingManager.shared.removeDirectory(transaction) } }
        let totalBytes = byteCount(at: source)
        let progressMonitor = PackageCopyProgressMonitor(destination: incoming, totalBytes: totalBytes,
                                                         progress: progress)
        progressMonitor.start()
        do {
            try fm.copyItem(at: source, to: incoming)
            progressMonitor.finish(completed: true)
        } catch {
            progressMonitor.finish(completed: false)
            throw error
        }
        try validateTarget()
        var backedUp = false
        if exists(target) {
            guard overwrite else {
                throw OrzipError(.ioError, subject: target.lastPathComponent, message: "application already exists; choose another destination")
            }
            // Once this directory holds the original, generic signal cleanup must
            // never delete it. Normal success/rollback still cleans it in defer.
            StagingManager.shared.removeRegistrationForRetainedDirectory(transaction)
            try fm.moveItem(at: target, to: backup)
            backedUp = true
        }
        do {
            // moveItem refuses an existing target, including one created during the copy.
            try commit(incoming, target)
        } catch {
            if backedUp {
                do { try fm.moveItem(at: backup, to: target) }
                catch {
                    keepBackup = true
                    StagingManager.shared.removeRegistrationForRetainedDirectory(transaction)
                    throw OrzipError(.ioError, subject: target.lastPathComponent,
                                     message: "replacement failed and original could not be restored; original retained at \(backup.path): \(error.localizedDescription)")
                }
            }
            throw error
        }
    }

    private static func byteCount(at root: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root,
                                                              includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            total += max(0, Int64(size))
        }
        return total
    }
}

/// Samples bytes that have appeared in the private incoming package. Extraction stages do not
/// report a percentage; this monitor only describes the package copy that has actually started.
private final class PackageCopyProgressMonitor {
    private let destination: URL
    private let totalBytes: Int64
    private let progress: ((ApplicationCopyProgress) -> Void)?
    private let queue = DispatchQueue(label: "com.orzip.package-copy-progress", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastReportedBytes: Int64 = -1

    init(destination: URL, totalBytes: Int64, progress: ((ApplicationCopyProgress) -> Void)?) {
        self.destination = destination
        self.totalBytes = totalBytes
        self.progress = progress
    }

    func start() {
        report(0)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(40),
                       repeating: .milliseconds(60),
                       leeway: .milliseconds(15))
        timer.setEventHandler { [weak self] in self?.sample() }
        self.timer = timer
        timer.resume()
    }

    func finish(completed: Bool) {
        queue.sync {
            timer?.cancel()
            timer = nil
            report(completed ? totalBytes : Self.byteCount(at: destination))
        }
    }

    private func sample() {
        report(Self.byteCount(at: destination))
    }

    private func report(_ bytes: Int64) {
        let value = ApplicationCopyProgress(copiedBytes: max(lastReportedBytes, bytes), totalBytes: totalBytes)
        guard value.copiedBytes != lastReportedBytes else { return }
        lastReportedBytes = value.copiedBytes
        progress?(value)
    }

    private static func byteCount(at root: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root,
                                                              includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            total += max(0, Int64(size))
        }
        return total
    }
}
