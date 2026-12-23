import Foundation

/// CLI entry point. Returns a stable exit code instead of terminating, so it can be driven
/// in-process by the test suite (AC-23) as well as by `main.swift`.
public enum OrzipCLI {
    public static let version = "0.3.10"

    public static func run(arguments: [String],
                           stdout: TextOutput,
                           stderr: TextOutput,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           runner: ProcessRunning? = nil) -> Int32 {
        do {
            let outcome = try ArgumentParser.parse(arguments: arguments)
            switch outcome {
            case .help:
                stdout.write(HelpText.usage + "\n")
                return ExitCode.ok.rawValue
            case .version:
                stdout.write("orzip \(version)\n")
                return ExitCode.ok.rawValue
            case .run(let invocation):
                return try execute(invocation: invocation,
                                   stdout: stdout,
                                   stderr: stderr,
                                   environment: environment,
                                   runner: runner)
            }
        } catch let error as OrzipError {
            let reporter = Reporter(stdout: stdout, stderr: stderr)
            reporter.error(error)
            return error.code.rawValue
        } catch {
            let reporter = Reporter(stdout: stdout, stderr: stderr)
            reporter.internalError("unexpected failure: \(error.localizedDescription)")
            return ExitCode.internalError.rawValue
        }
    }

    private static func execute(invocation: CLIInvocation,
                                stdout: TextOutput,
                                stderr: TextOutput,
                                environment: [String: String],
                                runner: ProcessRunning?) throws -> Int32 {
        let reporter = Reporter(stdout: stdout, stderr: stderr, verboseEnabled: invocation.verbose)
        let baseRunner = runner ?? ProcessRunner()
        let effectiveRunner: ProcessRunning
        if invocation.verbose {
            effectiveRunner = VerboseProcessRunner(base: baseRunner) { message in
                reporter.verbose(message)
            }
        } else {
            effectiveRunner = baseRunner
        }
        let dependencies = EngineDependencies(runner: effectiveRunner,
                                              sevenZipOverride: invocation.sevenZipOverride,
                                              environment: environment,
                                              diagnostic: { subject, message in
                                                  reporter.warning(subject, message)
                                              })

        switch invocation.command {
        case .list(let options):
            let code = try Commands.list(archivePath: options.archive,
                                         password: options.password,
                                         dependencies: dependencies,
                                         reporter: reporter)
            return code.rawValue

        case .extract(let options):
            let code = try Commands.extract(archivePath: options.archive,
                                            destinationPath: options.output,
                                            options: ExtractionOptions(conflict: options.conflict,
                                                                       stripAuxiliary: options.stripAuxiliary,
                                                                       password: options.password),
                                            dependencies: dependencies,
                                            reporter: reporter)
            return code.rawValue

        case .create(let options):
            let code = try Commands.create(outputPath: options.output,
                                           inputs: options.inputs,
                                           options: CreateOptions(level: options.level,
                                                                  password: options.password,
                                                                  splitMegabytes: options.splitMegabytes),
                                           dependencies: dependencies,
                                           reporter: reporter)
            return code.rawValue

        case .search(let options):
            let code = try Commands.search(archivePath: options.archive,
                                           query: options.query,
                                           password: options.password,
                                           dependencies: dependencies,
                                           reporter: reporter)
            return code.rawValue
        }
    }
}
