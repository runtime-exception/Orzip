import AppKit
import UniformTypeIdentifiers
import OrzipKit

/// The provider strongly owns its delegate via userInfo: AppKit's delegate property is weak.
final class ArchiveFilePromise: NSFilePromiseProvider {
    var applicationData: Data?
    private var internalDropObserver: NSObjectProtocol?
    private static let internalDropAccepted = Notification.Name("com.orzip.internalDropAccepted")

    deinit {
        if let internalDropObserver { NotificationCenter.default.removeObserver(internalDropObserver) }
    }

    @MainActor static func acceptInternalDrop(_ offerID: UUID) {
        NotificationCenter.default.post(name: internalDropAccepted, object: offerID)
    }

    static func finishDrag(_ providers: [ArchiveFilePromise], operation: NSDragOperation) {
        // A successful external drop may start its writes after the dragging session ends.
        if operation != .copy { providers.forEach { $0.finishOffering() } }
    }

    private static let applicationType = NSPasteboard.PasteboardType("com.orzip.archive-application")

    /// Cancelled/internal drags must not wait for a Finder write that will never arrive.
    func finishOffering() { (userInfo as? ArchivePromiseWriter)?.finishOffering() }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        let types = super.writableTypes(for: pasteboard)
        return applicationData == nil ? types : types + [Self.applicationType]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == Self.applicationType { return applicationData }
        return super.pasteboardPropertyList(forType: type)
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        if type == Self.applicationType { return [] }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    @MainActor static func makeProviders(entries: [ArchiveEntry], session: ArchiveMemberSession, offerID: UUID = UUID(),
                                        applicationData: (ArchiveEntry) -> Data?,
                                        onError: @escaping (Error) -> Void) -> [ArchiveFilePromise] {
        var usedNames = Set<String>()
        return ArchiveMemberSession.topLevelPaths(entries.map(\.normalizedPath)).compactMap { path in
            guard let entry = entries.first(where: { $0.normalizedPath == path }) else { return nil }
            var name = entry.basename
            let ext = (name as NSString).pathExtension
            let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
            var suffix = 2
            while !usedNames.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                name = "\(stem) (\(suffix))" + (ext.isEmpty ? "" : ".\(ext)")
                suffix += 1
            }
            let writer = ArchivePromiseWriter(session: session, path: path, name: name, onError: onError)
            let type = entry.isDirectory ? UTType.directory : (UTType(filenameExtension: ext) ?? .data)
            let provider = ArchiveFilePromise(fileType: type.identifier, delegate: writer)
            provider.userInfo = writer
            provider.applicationData = applicationData(entry)
            // One token per drag: internal installation acknowledges every offer in that batch.
            // Weak capture avoids retaining a cancelled provider/cache through NotificationCenter.
            provider.internalDropObserver = NotificationCenter.default.addObserver(forName: internalDropAccepted, object: nil, queue: .main) { [weak provider] notification in
                guard notification.object as? UUID == offerID else { return }
                provider?.finishOffering()
            }
            return provider
        }
    }
}

private final class ArchivePromiseWriter: NSObject, NSFilePromiseProviderDelegate {
    private let lifetime = ArchivePromiseActivity()
    let session: ArchiveMemberSession
    let path: String
    let name: String
    let onError: (Error) -> Void
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.orzip.file-promises"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    init(session: ArchiveMemberSession, path: String, name: String, onError: @escaping (Error) -> Void) {
        self.session = session; self.path = path; self.name = name; self.onError = onError
    }

    func finishOffering() { lifetime.finish() }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        let writing = ArchivePromiseActivity()
        defer { writing.finish(); lifetime.finish() }
        do {
            try session.writeMember(path, to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
            DispatchQueue.main.async { self.onError(error) }
        }
    }
}

/// Includes offered promises (before the receiver starts) and in-flight writes.
/// Explicit quit is deferred; closing the final window leaves the process alive until done.
final class ArchivePromiseActivity {
    private static let lock = NSLock()
    private static var count = 0
    private var finished = false
    static let drained = Notification.Name("com.orzip.filePromisesDrained")
    static var hasPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return count > 0
    }
    init() { Self.lock.lock(); Self.count += 1; Self.lock.unlock() }
    deinit { finish() }
    func finish() {
        Self.lock.lock()
        guard !finished else { Self.lock.unlock(); return }
        finished = true
        Self.count -= 1
        let drained = Self.count == 0
        Self.lock.unlock()
        if drained {
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.drained, object: nil) }
        }
    }
}
