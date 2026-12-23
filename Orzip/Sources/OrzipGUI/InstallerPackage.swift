import AppKit
import OrzipKit

enum InstallerPackage {
    typealias Launcher = @MainActor (URL, @escaping @MainActor (Error?) -> Void) -> Void

    @MainActor private static var openPackages: [URL: (NSRunningApplication, NSKeyValueObservation)] = [:]

    static func matches(_ entry: ArchiveEntry, in archive: URL?) -> Bool {
        guard let archive, ["dmg", "iso"].contains(archive.pathExtension.lowercased()),
              entry.kind == .file || entry.isDirectory else { return false }
        return ["pkg", "mpkg"].contains((entry.basename as NSString).pathExtension.lowercased())
    }

    static func stage(_ entry: ArchiveEntry, from session: ArchiveMemberSession) throws -> URL {
        let directory = try StagingManager.shared.createTemporaryDirectory(prefix: "orzip-installer-")
        let package = directory.appendingPathComponent(entry.basename)
        do {
            try session.writeMember(entry.normalizedPath, to: package)
            return package
        } catch {
            StagingManager.shared.removeDirectory(directory)
            throw error
        }
    }

    @MainActor static func open(_ package: URL, completion: @escaping @MainActor (Error?) -> Void) {
        let installer = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app", isDirectory: true)
        NSWorkspace.shared.open([package], withApplicationAt: installer, configuration: .init()) { application, error in
            DispatchQueue.main.async {
                guard let application, error == nil else {
                    discard(package)
                    completion(error ?? CocoaError(.fileReadUnknown))
                    return
                }
                let observation = application.observe(\.isTerminated, options: [.initial, .new]) { application, _ in
                    guard application.isTerminated else { return }
                    DispatchQueue.main.async {
                        if openPackages.removeValue(forKey: package) != nil { discard(package) }
                    }
                }
                openPackages[package] = (application, observation)
                completion(nil)
            }
        }
    }

    private static func discard(_ package: URL) {
        DispatchQueue.global(qos: .utility).async {
            StagingManager.shared.removeDirectory(package.deletingLastPathComponent())
        }
    }
}
