import Foundation

public typealias DiagnosticHandler = (_ subject: String, _ message: String) -> Void

/// Engine abstraction (FR-66): engines only know how to enumerate an archive and materialize its
/// contents into a private staging directory. Publishing/security live in the pipeline.
public protocol ArchiveEngine: AnyObject {
    var name: String { get }
    func listEntries(archive: URL, password: String?, emit: @escaping (ArchiveEntry) throws -> Void) throws
    func extract(archive: URL, to staging: URL, entries: [ArchiveEntry], password: String?) throws
}

public struct EngineDependencies {
    let operation: ArchiveOperationControl?
    public let runner: ProcessRunning
    public let sevenZipOverride: String?
    public let environment: [String: String]
    public let diagnostic: DiagnosticHandler?

    public init(operation: ArchiveOperationControl) {
        self.operation = operation
        runner = ProcessRunner(operation: operation)
        sevenZipOverride = nil
        environment = ProcessInfo.processInfo.environment
        diagnostic = nil
    }

    public init(runner: ProcessRunning,
                sevenZipOverride: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                diagnostic: DiagnosticHandler? = nil) {
        self.operation = nil
        self.runner = runner
        self.sevenZipOverride = sevenZipOverride
        self.environment = environment
        self.diagnostic = diagnostic
    }
}

/// Builds the right engine for a detected format and performs tool availability checks.
public final class EngineProvider {
    public let dependencies: EngineDependencies

    public init(dependencies: EngineDependencies) {
        self.dependencies = dependencies
    }

    /// Throws `.toolMissing` before any staging directory is created (AC-18).
    public func preflight(for detection: FormatDetection) throws {
        switch detection.format {
        case .zip:
            try ToolLocator.require([.zip, .unzip, .zipinfo])
        case .tar:
            try ToolLocator.require([.tar])
        case .gzip:
            try ToolLocator.require([.gzip])
        case .bzip2:
            try ToolLocator.require([.bzip2])
        case .xz:
            _ = try resolveSevenZip()
        case .sevenZip, .rar:
            _ = try resolveSevenZip()
        case .dmg, .iso:
            try ToolLocator.require([.hdiutil])
        }
    }

    public func makeEngine(for detection: FormatDetection, archive: URL) throws -> ArchiveEngine {
        switch detection.format {
        case .zip:
            let tools = try ToolLocator.require([.zip, .unzip])
            return ZipEngine(runner: dependencies.runner,
                             zip: tools[.zip]!,
                             unzip: tools[.unzip]!,
                             diagnostic: dependencies.diagnostic)
        case .tar:
            let tools = try ToolLocator.require([.tar])
            return TarEngine(runner: dependencies.runner,
                             tar: tools[.tar]!,
                             diagnostic: dependencies.diagnostic)
        case .gzip:
            let tools = try ToolLocator.require([.gzip])
            return SingleStreamEngine(runner: dependencies.runner,
                                      tool: .gzip(tools[.gzip]!),
                                      diagnostic: dependencies.diagnostic)
        case .bzip2:
            let tools = try ToolLocator.require([.bzip2])
            return SingleStreamEngine(runner: dependencies.runner,
                                      tool: .bzip2(tools[.bzip2]!),
                                      diagnostic: dependencies.diagnostic)
        case .xz:
            return SingleStreamEngine(runner: dependencies.runner,
                                      tool: .sevenZip(try resolveSevenZip()),
                                      diagnostic: dependencies.diagnostic)
        case .sevenZip, .rar:
            return SevenZipEngine(runner: dependencies.runner,
                                  sevenZip: try resolveSevenZip(),
                                  diagnostic: dependencies.diagnostic)
        case .dmg, .iso:
            let tools = try ToolLocator.require([.hdiutil])
            return DiskImageEngine(runner: dependencies.runner,
                                   operation: dependencies.operation,
                                   hdiutil: tools[.hdiutil]!,
                                   format: detection.format,
                                   diagnostic: dependencies.diagnostic)
        }
    }

    private func resolveSevenZip() throws -> URL {
        try SevenZipLocator.require(cliOverride: dependencies.sevenZipOverride,
                                    environment: dependencies.environment,
                                    subject: "7zz")
    }
}
