import Foundation
import OrzipKit

// Assembly only: install signal cleanup, run the CLI and exit with the stable code.
SignalTrap.install()

let exitCode = OrzipCLI.run(arguments: CommandLine.arguments,
                            stdout: FileHandleOutput(FileHandle.standardOutput),
                            stderr: FileHandleOutput(FileHandle.standardError))

// If SIGINT/SIGTERM arrived, prefer the conventional 128+signal exit code over the command's
// partial error code and make sure temporary artifacts are gone before exiting.
if let signalNumber = SignalTrap.interruptedSignalNumber {
    CleanupRegistry.shared.runAll()
    _exit(128 + signalNumber)
}

exit(exitCode)
