import Foundation

/// The UI chooses a parent directory; the extraction pipeline still receives a concrete destination.
enum ExtractionLayout {
    case namedFolder, direct

    func destination(for archive: URL, in directory: URL) -> URL {
        guard self == .namedFolder else { return directory }
        let filename = archive.lastPathComponent
        let suffixes = [".tar.gz", ".tar.bz2", ".tar.xz"]
        let stem = suffixes.first(where: { filename.lowercased().hasSuffix($0) })
            .map { String(filename.dropLast($0.count)) } ?? archive.deletingPathExtension().lastPathComponent
        let name = stem.isEmpty || stem == "." || stem == ".." ? "Archive" : stem
        var result = directory.appendingPathComponent(name, isDirectory: true)
        var index = 2
        // Keep each extraction separate, including dangling symlinks and existing non-directories.
        while FileManager.default.fileExists(atPath: result.path) ||
                (try? FileManager.default.destinationOfSymbolicLink(atPath: result.path)) != nil {
            result = directory.appendingPathComponent("\(name) (\(index))", isDirectory: true)
            index += 1
        }
        return result
    }
}

struct ArchiveOperationCompletion: Identifiable, Equatable {
    enum Kind { case extraction, installation }
    let id = UUID()
    let source: URL
    let destination: URL
    let kind: Kind
    let sourceSnapshot: ArchiveSourceSnapshot
}

/// Refuse to trash a different/replaced archive after a long-running operation.
struct ArchiveSourceSnapshot: Equatable {
    private let device: UInt64
    private let inode: UInt64
    private let size: UInt64
    private let modified: Date

    init(_ source: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular || type == .typeSymbolicLink,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        self.device = device.uint64Value
        self.inode = inode.uint64Value
        self.size = size.uint64Value
        self.modified = modified
    }

    func validate(_ source: URL) throws {
        guard self == (try ArchiveSourceSnapshot(source)) else {
            throw NSError(domain: "com.orzip.completion", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.text("源文件已发生变化，已保留该文件。")])
        }
    }
}
