import Foundation

/// Tracks live child processes so the SIGINT/SIGTERM handler can terminate them before cleanup.
public final class ProcessRegistry {
    public static let shared = ProcessRegistry()

    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    private init() {}

    public func register(_ process: Process) {
        lock.lock()
        processes[ObjectIdentifier(process)] = process
        lock.unlock()
    }

    public func unregister(_ process: Process) {
        lock.lock()
        processes.removeValue(forKey: ObjectIdentifier(process))
        lock.unlock()
    }

    public func terminateAll() {
        lock.lock()
        let snapshot = Array(processes.values)
        lock.unlock()
        for process in snapshot where process.isRunning {
            process.terminate()
        }
    }
}

/// `Process` + argv based runner. Never touches a shell (FR-65).
public final class ProcessRunner: ProcessRunning {
    private let operation: ArchiveOperationControl?

    public init(operation: ArchiveOperationControl? = nil) {
        self.operation = operation
    }

    public func run(executable: URL,
                    arguments: [String],
                    currentDirectory: URL? = nil,
                    environment: [String: String]? = nil,
                    stdoutFile: URL? = nil,
                    timeout: TimeInterval? = nil) throws -> ProcessResult {
        try execute(executable: executable,
                    arguments: arguments,
                    currentDirectory: currentDirectory,
                    environment: environment,
                    stdoutFile: stdoutFile,
                    timeout: timeout,
                    onStdout: nil)
    }

    public func runStreaming(executable: URL,
                             arguments: [String],
                             currentDirectory: URL? = nil,
                             environment: [String: String]? = nil,
                             timeout: TimeInterval? = nil,
                             onStdout: @escaping (Data) -> Void) throws -> ProcessResult {
        try execute(executable: executable,
                    arguments: arguments,
                    currentDirectory: currentDirectory,
                    environment: environment,
                    stdoutFile: nil,
                    timeout: timeout,
                    onStdout: onStdout)
    }

    private func execute(executable: URL,
                         arguments: [String],
                         currentDirectory: URL?,
                         environment: [String: String]?,
                         stdoutFile: URL?,
                         timeout: TimeInterval?,
                         onStdout: ((Data) -> Void)?) throws -> ProcessResult {
        // Leave mount lifecycle to DiskImageEngine. Interrupting attach can
        // strand a volume, and detach must run even after cancellation.
        let control = executable == SystemTool.hdiutil.url ? nil : operation
        try control?.checkCancellation()
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable.path) else {
            throw OrzipError(.toolMissing,
                             subject: executable.lastPathComponent,
                             message: "external tool not found or not executable at \(executable.path); install Xcode Command Line Tools or use --7zz for 7-Zip formats")
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        var mergedEnvironment = ProcessInfo.processInfo.environment
        if let environment {
            for (key, value) in environment { mergedEnvironment[key] = value }
        }
        process.environment = mergedEnvironment
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        var outputFileHandle: FileHandle?

        if let stdoutFile {
            let created = fm.createFile(atPath: stdoutFile.path, contents: nil)
            guard created, let handle = FileHandle(forWritingAtPath: stdoutFile.path) else {
                throw OrzipError(.ioError, subject: stdoutFile.lastPathComponent,
                                 message: "cannot create output file at \(stdoutFile.path)")
            }
            outputFileHandle = handle
            process.standardOutput = handle
        } else {
            process.standardOutput = stdoutPipe
        }
        process.standardError = stderrPipe

        let lock = NSLock()
        var stdoutData = Data()
        var stderrData = Data()
        var timedOut = false
        let group = DispatchGroup()

        do {
            try process.run()
        } catch {
            throw OrzipError(.ioError,
                             subject: executable.lastPathComponent,
                             message: "failed to launch external tool: \(error.localizedDescription)")
        }

        // The parent must drop its copy of the pipe write ends so readers get EOF when the child exits.
        stdoutPipe.fileHandleForWriting.closeFile()
        stderrPipe.fileHandleForWriting.closeFile()

        if onStdout == nil, outputFileHandle == nil {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = stdoutPipe.fileHandleForReading
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    lock.lock()
                    stdoutData.append(data)
                    lock.unlock()
                }
                group.leave()
            }
        } else if let onStdout {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = stdoutPipe.fileHandleForReading
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    onStdout(data)
                }
                group.leave()
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = stderrPipe.fileHandleForReading
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                lock.lock()
                stderrData.append(data)
                lock.unlock()
            }
            group.leave()
        }

        var timeoutWorkItem: DispatchWorkItem?
        if let timeout, timeout > 0 {
            let item = DispatchWorkItem {
                guard process.isRunning else { return }
                lock.lock()
                timedOut = true
                lock.unlock()
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                    if process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
            }
            timeoutWorkItem = item
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: item)
        }

        control?.track(process)
        ProcessRegistry.shared.register(process)
        process.waitUntilExit()
        ProcessRegistry.shared.unregister(process)
        group.wait()
        timeoutWorkItem?.cancel()
        try? outputFileHandle?.close()
        try control?.checkCancellation()

        lock.lock()
        let result = ProcessResult(status: process.terminationStatus,
                                   stdout: stdoutData,
                                   stderr: stderrData,
                                   timedOut: timedOut)
        lock.unlock()
        return result
    }
}
