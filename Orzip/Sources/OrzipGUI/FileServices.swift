import AppKit
import Combine
import OrzipKit

enum FileServiceAction: String, CaseIterable {
    case browseArchive, extractHere, extractTo, compressDefault, compressConfigured, sendToOrzip

    var menuTitle: String {
        switch self {
        case .browseArchive: return "用 Orzip 浏览"
        case .extractHere: return "Orzip：快速解压到当前目录"
        case .extractTo: return "Orzip：快速解压到指定目录…"
        case .compressDefault: return "Orzip：快速压缩（使用默认设置）"
        case .compressConfigured: return "Orzip：压缩为…"
        case .sendToOrzip: return "发送到 Orzip"
        }
    }
}

struct FileServiceRequest {
    let action: FileServiceAction
    let urls: [URL]
    let destination: URL?

    init(action: FileServiceAction, urls: [URL], destination: URL? = nil) throws {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else {
            throw OrzipError(.usage, subject: "服务", message: "请先选择本地文件或文件夹。")
        }
        if action == .browseArchive || action == .extractHere || action == .extractTo {
            guard urls.allSatisfy(Self.isArchive), action != .browseArchive || urls.count == 1 else {
                throw OrzipError(.usage, subject: "服务", message: action == .browseArchive ? "请选择一个支持的压缩包或磁盘映像。" : "解压服务只接受压缩包或磁盘映像。")
            }
        }
        self.action = action
        self.urls = urls
        self.destination = destination
    }

    static func isArchive(_ url: URL) -> Bool {
        guard !url.hasDirectoryPath else { return false }
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue { return false }
        return FormatDetector.classifyExtension(url.lastPathComponent) != nil
    }

    static func quickArchiveURL(for urls: [URL]) -> URL? {
        guard let first = urls.first else { return nil }
        let parent = first.deletingLastPathComponent()
        let name = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "归档"
        var output = parent.appendingPathComponent(name + ".zip")
        var index = 1
        while FileManager.default.fileExists(atPath: output.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: output.path)) != nil {
            output = parent.appendingPathComponent("\(name) (\(index)).zip")
            index += 1
        }
        return output
    }
}

/// The queue exists before AppKit advertises this provider, so launch-time service requests
/// are retained until the SwiftUI window is ready. File operations run in ArchiveWorkbench.
@MainActor
final class FileServices: NSObject, ObservableObject {
    static let shared = FileServices()
    @Published private(set) var requests: [FileServiceRequest] = []

    @objc func performOrzipService(_ pasteboard: NSPasteboard, userData: String,
                                  error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        error.pointee = nil
        do {
            guard let action = FileServiceAction(rawValue: userData) else {
                throw OrzipError(.usage, subject: "服务", message: "无法识别这项 Orzip 服务。")
            }
            requests.append(try FileServiceRequest(action: action, urls: Self.fileURLs(from: pasteboard)))
        } catch let failure {
            error.pointee = ((failure as? OrzipError)?.message ?? failure.localizedDescription) as NSString
        }
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls
        }
        // Finder-compatible file managers may still send the legacy filenames property list.
        let names = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] ?? []
        return names.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
    }

    func takeNext() -> FileServiceRequest? {
        requests.isEmpty ? nil : requests.removeFirst()
    }

    func prepend(_ pending: [FileServiceRequest]) {
        requests.insert(contentsOf: pending, at: 0)
    }
}
