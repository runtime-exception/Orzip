import UniformTypeIdentifiers
import Foundation
import OrzipKit

struct ArchiveBrowserItem: Identifiable {
    var id: String { entry.normalizedPath }
    let entry: ArchiveEntry
    let name: String
    var sortSize: Int64 { entry.isDirectory ? -1 : (entry.size ?? -1) }
    var nameGroup: Int { BrowserProjection.isApplication(entry) ? 0 : (entry.isDirectory ? 1 : 2) }
    var fileExtension: String { (entry.basename as NSString).pathExtension.lowercased() }
    var contentType: UTType {
        if BrowserProjection.isApplication(entry) { return .applicationBundle }
        if entry.isDirectory { return .folder }
        return UTType(filenameExtension: fileExtension) ?? .data
    }
    var kind: String {
        if BrowserProjection.isApplication(entry) { return L10n.text("应用程序") }
        if entry.isDirectory { return L10n.text("文件夹") }
        if entry.kind == .symlink { return L10n.text("符号链接") }
        if fileExtension == "webloc" { return L10n.text("互联网快捷方式") }
        let type = contentType
        if type != .data, let description = type.localizedDescription { return description }
        return fileExtension.isEmpty ? L10n.text("文件") : L10n.format("%@ 文件", fileExtension.uppercased())
    }
    var sortDate: Date { entry.modified ?? .distantPast }

    init(entry: ArchiveEntry, displayName: String? = nil) {
        self.entry = entry
        self.name = displayName ?? entry.basename
    }

    static func selectedEntries(in items: [Self], selection: Set<String>) -> [ArchiveEntry] {
        items.filter { selection.contains($0.id) }.map(\.entry)
    }

    static func movedPath(in items: [Self], current: String?, delta: Int) -> String? {
        guard !items.isEmpty else { return nil }
        let index = items.firstIndex { $0.id == current } ?? (delta > 0 ? -1 : 0)
        return items[max(0, min(items.count - 1, index + delta))].id
    }

    static func selectionRange(in items: [Self], anchor: String, target: String) -> Set<String> {
        guard let start = items.firstIndex(where: { $0.id == anchor }),
              let end = items.firstIndex(where: { $0.id == target }) else { return [target] }
        return Set(items[min(start, end)...max(start, end)].map(\.id))
    }
}

struct BrowserSort: Equatable {
    enum Column: String, CaseIterable {
        case name = "名称", kind = "种类", size = "大小", modified = "修改日期"
    }

    private(set) var column = Column.name
    private(set) var order = SortOrder.forward

    mutating func select(_ next: Column) {
        order = column == next && order == .forward ? .reverse : .forward
        column = next
    }

    func sorted(_ items: [ArchiveBrowserItem]) -> [ArchiveBrowserItem] {
        let name = KeyPathComparator(\ArchiveBrowserItem.name, comparator: .localizedStandard)
        switch column {
        case .name:
            // Keep the projection's app/folder grouping when using localized display names.
            return items.sorted(using: [KeyPathComparator(\.nameGroup),
                KeyPathComparator(\.name, comparator: .localizedStandard, order: order)])
        case .kind:
            // Look up system type descriptions just once per file, outside the sort comparisons.
            let kinds = items.map { ($0, $0.kind) }
            return kinds.sorted { lhs, rhs in
                let result = lhs.1.localizedStandardCompare(rhs.1)
                if result == .orderedSame { return lhs.0.name.localizedStandardCompare(rhs.0.name) == .orderedAscending }
                return result == (order == .forward ? .orderedAscending : .orderedDescending)
            }.map(\.0)
        case .size: return items.sorted(using: [KeyPathComparator(\.sortSize, order: order), name])
        case .modified: return items.sorted(using: [KeyPathComparator(\.sortDate, order: order), name])
        }
    }
}
