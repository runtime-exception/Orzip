import Foundation

/// Command implementations: thin glue between the CLI, the engines and the pipelines.
public enum Commands {
    public static func list(archivePath: String,
                            password: String?,
                            dependencies: EngineDependencies,
                            reporter: Reporter) throws -> ExitCode {
        let archive = try ExtractionPipeline.requireReadableArchive(archivePath)
        let detection = try FormatDetector.detect(archiveURL: archive, subject: archivePath)
        if detection.extensionMismatch {
            reporter.warning(archivePath,
                             "file extension does not match the file content; using detected format \(detection.displayName)")
        }
        let provider = EngineProvider(dependencies: dependencies)
        try provider.preflight(for: detection)
        let engine = try provider.makeEngine(for: detection, archive: archive)

        var escapedCount = 0
        try engine.listEntries(archive: archive, password: password) { entry in
            var displayPath = entry.normalizedPath.isEmpty ? entry.path : entry.normalizedPath
            if entry.isDirectory && !displayPath.hasSuffix("/") {
                displayPath += "/"
            }
            if EntryFormatter.needsEscaping(displayPath) {
                escapedCount += 1
            }
            reporter.data(EntryFormatter.tsvLine(for: entry))
        }
        if escapedCount > 0 {
            reporter.warning(archivePath,
                             "escaped control characters in \(escapedCount) entry name(s) so that each entry stays one TSV line")
        }
        return .ok
    }

    public static func search(archivePath: String,
                              query: String,
                              password: String?,
                              dependencies: EngineDependencies,
                              reporter: Reporter) throws -> ExitCode {
        guard !query.isEmpty else {
            throw OrzipError(.usage, subject: archivePath, message: "search query must not be empty")
        }
        let archive = try ExtractionPipeline.requireReadableArchive(archivePath)
        let detection = try FormatDetector.detect(archiveURL: archive, subject: archivePath)
        if detection.extensionMismatch {
            reporter.warning(archivePath,
                             "file extension does not match the file content; using detected format \(detection.displayName)")
        }
        let provider = EngineProvider(dependencies: dependencies)
        try provider.preflight(for: detection)
        let engine = try provider.makeEngine(for: detection, archive: archive)
        try engine.listEntries(archive: archive, password: password) { entry in
            let basename = entry.basename
            guard !basename.isEmpty else { return }
            if basename.range(of: query, options: [.caseInsensitive]) != nil {
                reporter.data(EntryFormatter.escapeField(entry.normalizedPath))
            }
        }
        return .ok
    }

    public static func extract(archivePath: String,
                               destinationPath: String,
                               options: ExtractionOptions,
                               dependencies: EngineDependencies,
                               reporter: Reporter) throws -> ExitCode {
        let pipeline = ExtractionPipeline(dependencies: dependencies, reporter: reporter)
        return try pipeline.run(archivePath: archivePath,
                                destinationPath: destinationPath,
                                options: options)
    }

    public static func create(outputPath: String,
                              inputs: [String],
                              options: CreateOptions,
                              dependencies: EngineDependencies,
                              reporter: Reporter) throws -> ExitCode {
        let pipeline = CreationPipeline(dependencies: dependencies, reporter: reporter)
        return try pipeline.run(outputPath: outputPath, inputs: inputs, options: options)
    }
}
