import Foundation

/// One foreground operation, including its child tools. Cancellation and publication
/// are mutually exclusive so a cancelled operation never starts writing to its destination.
public final class ArchiveOperationControl: @unchecked Sendable {
    private enum State { case running, cancelled, publishing }
    private let lock = NSLock()
    private var state = State.running
    private weak var child: Process?
    private let onPublishing: @Sendable () -> Void

    public init(onPublishing: @escaping @Sendable () -> Void = {}) {
        self.onPublishing = onPublishing
    }

    public var isCancelled: Bool { lock.withLock { state == .cancelled } }

    public func checkCancellation() throws {
        if isCancelled { throw CancellationError() }
    }

    @discardableResult
    public func cancel() -> Bool {
        lock.withLock {
            guard state == .running else { return false }
            state = .cancelled
            if let child, child.isRunning { child.terminate() }
            return true
        }
    }

    func track(_ process: Process) {
        lock.withLock {
            child = process
            if state == .cancelled, process.isRunning { process.terminate() }
        }
    }

    func beginPublication() throws {
        try lock.withLock {
            guard state == .running else { throw CancellationError() }
            state = .publishing
        }
        onPublishing()
    }
}
