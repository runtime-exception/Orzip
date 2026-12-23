import Foundation
import XCTest
import OrzipKit
@testable import OrzipGUI

final class BrowserPresentationTests: XCTestCase {
    func testNaturalSortingAndSelectionRemainAttachedToPaths() {
        let items = ["文件10.txt", "文件2.txt", "a folder/long filename.txt"].map {
            ArchiveBrowserItem(entry: ArchiveEntry(path: $0))
        }
        let order = [KeyPathComparator(\ArchiveBrowserItem.name, comparator: .localizedStandard)]
        let sorted = items.sorted(using: order)
        XCTAssertLessThan(sorted.firstIndex { $0.name == "文件2.txt" }!, sorted.firstIndex { $0.name == "文件10.txt" }!)
        let selected = ArchiveBrowserItem.selectedEntries(in: sorted, selection: ["文件10.txt", "a folder/long filename.txt"])
        XCTAssertEqual(Set(selected.map(\.normalizedPath)), ["文件10.txt", "a folder/long filename.txt"])
        XCTAssertEqual(items.last?.name, "long filename.txt")
    }

    func testSizeAndDateSortingHandleMissingMetadata() {
        let items = [
            ArchiveBrowserItem(entry: ArchiveEntry(path: "large", size: 200, modified: Date(timeIntervalSince1970: 200))),
            ArchiveBrowserItem(entry: ArchiveEntry(path: "unknown")),
            ArchiveBrowserItem(entry: ArchiveEntry(path: "small", size: 2, modified: Date(timeIntervalSince1970: 20)))
        ]
        XCTAssertEqual(items.sorted(using: [KeyPathComparator(\.sortSize)]).map(\.name), ["unknown", "small", "large"])
        XCTAssertEqual(items.sorted(using: [KeyPathComparator(\.sortDate, order: .reverse)]).map(\.name), ["large", "small", "unknown"])
    }

    func testKeyboardRangeKeepsAdvancingWhenMultipleItemsAreSelected() throws {
        let items = ["a", "b", "c", "d"].map { ArchiveBrowserItem(entry: ArchiveEntry(path: $0)) }
        let first = try XCTUnwrap(ArchiveBrowserItem.movedPath(in: items, current: "a", delta: 1))
        XCTAssertEqual(ArchiveBrowserItem.selectionRange(in: items, anchor: "a", target: first), ["a", "b"])
        let next = try XCTUnwrap(ArchiveBrowserItem.movedPath(in: items, current: first, delta: 1))
        XCTAssertEqual(ArchiveBrowserItem.selectionRange(in: items, anchor: "a", target: next), ["a", "b", "c"])
        XCTAssertEqual(ArchiveBrowserItem.movedPath(in: items, current: "d", delta: 10), "d")
        XCTAssertNil(ArchiveBrowserItem.movedPath(in: [], current: nil, delta: 1))
    }

    func testListAndIconsShareOrderAndSelectionAcrossSortChanges() {
        let app = ArchiveBrowserItem(entry: ArchiveEntry(path: "Tabbit.app", kind: .directory), displayName: "页问")
        let link = ArchiveBrowserItem(entry: ArchiveEntry(path: "FAQ.webloc", size: 254))
        let items = [link, app]
        var sort = BrowserSort()
        XCTAssertEqual(sort.sorted(items).map(\.id), ["Tabbit.app", "FAQ.webloc"])
        XCTAssertEqual(link.kind, L10n.text("互联网快捷方式"))
        XCTAssertEqual(app.kind, L10n.text("应用程序"))
        sort.select(.kind)
        let ascending = sort.sorted(items)
        sort.select(.kind)
        XCTAssertEqual(sort.sorted(items).map(\.id), ascending.reversed().map(\.id))
        sort.select(.size)
        XCTAssertEqual(sort.order, .forward)
        XCTAssertEqual(sort.sorted(items).first?.id, app.id)
        sort.select(.size)
        XCTAssertEqual(sort.sorted(items).first?.id, link.id)
        XCTAssertEqual(ArchiveBrowserItem.selectedEntries(in: sort.sorted(items), selection: [app.id]), [app.entry])
        XCTAssertEqual(InstallerContents(items: sort.sorted(items))?.application.id, app.id)
    }

    func testInspectorNarrowingPreservesFilenameAndSize() {
        XCTAssertEqual(BrowserColumns(width: 720).visible, [.name, .kind, .size, .modified])
        XCTAssertEqual(BrowserColumns(width: 460).visible, [.name, .kind, .size])
        XCTAssertEqual(BrowserColumns(width: 400).visible, [.name, .size])
    }

    @MainActor func testBrowserRowsFollowDirectoryFilterAndNameChanges() async {
        let model = ArchiveWorkbench()
        model.allEntries = [ArchiveEntry(path: "Folder/File.txt"), ArchiveEntry(path: "Example.app", kind: .directory)]
        let sort = BrowserSort()
        XCTAssertEqual(model.browserRows(sortedBy: sort).map(\.name), ["Example.app", "Folder"])
        model.diskImageDisplayNames["Example.app"] = "示例"
        XCTAssertEqual(model.browserRows(sortedBy: sort).first?.name, "示例")
        model.currentDirectory = "Folder"
        XCTAssertEqual(model.browserRows(sortedBy: sort).map(\.name), ["File.txt"])
        model.searchText = "示例"
        XCTAssertEqual(model.browserRows(sortedBy: sort).map(\.id), ["Example.app"])
        model.allEntries = []
        XCTAssertTrue(model.browserRows(sortedBy: sort).isEmpty)
    }
}
