import Foundation

/// Registry of filesystem locations that must be removed on normal exit, fatal error or signal.
public final class CleanupRegistry {
    public static let shared = CleanupRegistry()

    private let lock = NSLock()
    private var items: [UUID: () -> Void] = [:]

    private init() {}

    @discardableResult
    public func add(_ cleanup: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        items[id] = cleanup
        lock.unlock()
        return id
    }

    public func remove(_ id: UUID) {
        lock.lock()
        items.removeValue(forKey: id)
        lock.unlock()
    }

    public func runAll() {
        lock.lock()
        let snapshot = Array(items.values)
        items.removeAll()
        lock.unlock()
        for cleanup in snapshot {
            cleanup()
        }
    }
}

/// Creates and tracks the extraction staging directories and creation temp locations (FR-35, NFR-03).
public final class StagingManager {
    public static let shared = StagingManager()

    private let fileManager: FileManager
    private let lock = NSLock()
    private var cleanupIDs: [String: UUID] = [:]

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Creates a unique `0700` staging directory on the destination volume.
    ///
    /// The directory is created next to the nearest existing ancestor of the destination so that
    /// publishing can use same-volume `rename`.
    public func createStagingDirectory(near destination: URL) throws -> URL {
        var ancestor = destination.standardizedFileURL.deletingLastPathComponent()
        while !fileManager.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            ancestor = parent
        }
        let staging = ancestor.appendingPathComponent(".orzip-\(UUID().uuidString.lowercased())")
        do {
            try fileManager.createDirectory(at: staging,
                                            withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw OrzipError(.ioError,
                             subject: staging.lastPathComponent,
                             message: "cannot create staging directory in \(ancestor.path): \(error.localizedDescription)")
        }
        track(staging)
        return staging
    }

    /// Temporary directory outside the destination volume (used for DMG/ISO mount points).
    @discardableResult
    public func createTemporaryDirectory(prefix: String) throws -> URL {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let directory = base.appendingPathComponent("\(prefix)\(UUID().uuidString.lowercased())")
        do {
            try fileManager.createDirectory(at: directory,
                                            withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw OrzipError(.ioError,
                             subject: directory.lastPathComponent,
                             message: "cannot create temporary directory: \(error.localizedDescription)")
        }
        track(directory)
        return directory
    }

    /// Registers an arbitrary cleanup closure (e.g. removal of partially written creation output).
    @discardableResult
    public func registerCleanup(_ cleanup: @escaping () -> Void) -> UUID {
        CleanupRegistry.shared.add(cleanup)
    }

    public func removeRegistration(_ id: UUID) {
        CleanupRegistry.shared.remove(id)
    }

    /// Stops automatic cleanup when a failed transaction retains the user's original package.
    func removeRegistrationForRetainedDirectory(_ directory: URL) {
        let path = directory.standardizedFileURL.path
        lock.lock()
        let id = cleanupIDs.removeValue(forKey: path)
        lock.unlock()
        if let id { CleanupRegistry.shared.remove(id) }
    }

    public func removeDirectory(_ directory: URL) {
        let path = directory.standardizedFileURL.path
        lock.lock()
        let id = cleanupIDs.removeValue(forKey: path)
        lock.unlock()
        if let id { CleanupRegistry.shared.remove(id) }
        try? fileManager.removeItem(at: directory)
    }

    private func track(_ directory: URL) {
        let path = directory.standardizedFileURL.path
        let id = CleanupRegistry.shared.add { [fileManager] in
            try? fileManager.removeItem(atPath: path)
        }
        lock.lock()
        cleanupIDs[path] = id
        lock.unlock()
    }
}

/// Installs SIGINT/SIGTERM handlers that kill children, remove temporary artifacts and exit 130/143.
public enum SignalTrap {
    private static var installed = false
    private static var sources: [DispatchSourceSignal] = []
    private static let lock = NSLock()
    private static var interruptedSignal: Int32?

    /// The signal number that interrupted this process, if any. `main` uses this to exit 128+signal
    /// even if the command's normal error path happens to unwind first.
    public static var interruptedSignalNumber: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return interruptedSignal
    }

    private static func recordInterrupt(_ signalNumber: Int32) {
        lock.lock()
        interruptedSignal = signalNumber
        lock.unlock()
    }

    public static func install() {
        guard !installed else { return }
        installed = true
        for signalNumber in [SIGINT, SIGTERM] {
            Darwin.signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global(qos: .userInitiated))
            source.setEventHandler {
                recordInterrupt(signalNumber)
                ProcessRegistry.shared.terminateAll()
                // Give the terminated child a moment to release its file descriptors/writes before
                // removing the staging tree (best effort; prevents zombies of temporary files).
                usleep(300_000)
                CleanupRegistry.shared.runAll()
                _exit(128 + signalNumber)
            }
            source.resume()
            sources.append(source)
        }
    }
}
