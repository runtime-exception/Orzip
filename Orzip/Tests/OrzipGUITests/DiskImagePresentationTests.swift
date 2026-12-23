import AppKit
import XCTest
import OrzipKit
@testable import OrzipGUI

final class DiskImagePresentationTests: XCTestCase {
    func testInstallerLayoutSeparatesSupportingFilesAndRequiresOneApp() throws {
        let app = ArchiveBrowserItem(entry: ArchiveEntry(path: "Tabbit.app", kind: .directory), displayName: "页问")
        let other = ArchiveBrowserItem(entry: ArchiveEntry(path: "Other.app", kind: .directory))
        let faq = ArchiveBrowserItem(entry: ArchiveEntry(path: "FAQ.webloc"))
        let folder = ArchiveBrowserItem(entry: ArchiveEntry(path: "Notes", kind: .directory))
        let layout = try XCTUnwrap(InstallerContents(items: [faq, app, folder]))
        XCTAssertEqual(layout.name, "页问")
        XCTAssertEqual(layout.application.id, "Tabbit.app")
        XCTAssertEqual(layout.supportingItems.map(\.id), ["FAQ.webloc", "Notes"])
        XCTAssertEqual(InstallerContents(items: [other])?.name, "Other")
        XCTAssertNil(InstallerContents(items: [faq]))
        XCTAssertNil(InstallerContents(items: [app, other, faq]))
    }

    func testDeclaredIconRemainsReadableAfterVolumeDisappears() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIconFile": "CustomIcon"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for offset in stride(from: 0, to: bitmap.bytesPerRow * bitmap.pixelsHigh, by: 4) {
            bitmap.bitmapData![offset] = 255
            bitmap.bitmapData![offset + 1] = 0
            bitmap.bitmapData![offset + 2] = 0
            bitmap.bitmapData![offset + 3] = 255
        }
        try bitmap.representation(using: .png, properties: [:])!.write(to: resources.appendingPathComponent("CustomIcon.icns"))
        let icon = try XCTUnwrap(ApplicationIconLoader.load(application: app))
        try FileManager.default.removeItem(at: root)
        let rendered = try XCTUnwrap(icon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(rendered.width, 32)
        let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: rendered).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(pixel.redComponent, 0.9)
        XCTAssertLessThan(pixel.blueComponent, 0.1)
    }

    func testIconCannotReadOutsideApplicationPackage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIconFile": "../../outside"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertNil(ApplicationIconLoader.load(application: app))
    }

    @MainActor func testDragOnlyAcceptsCurrentArchiveApplication() throws {
        let model = ArchiveWorkbench()
        let app = ArchiveEntry(path: "Example.app", kind: .directory)
        model.allEntries = [app, ArchiveEntry(path: "notes.txt")]
        model.archiveURL = URL(fileURLWithPath: "/tmp/first.dmg")
        let payload = try XCTUnwrap(model.applicationDragData(for: app))
        XCTAssertEqual(model.applicationForDrop(payload), app)
        XCTAssertNil(model.applicationDragData(for: ArchiveEntry(path: "notes.txt")))
        XCTAssertNil(ArchiveWorkbench().applicationForDrop(payload))
        XCTAssertNil(model.applicationForDrop(Data("Example.app".utf8)))
        model.archiveURL = URL(fileURLWithPath: "/tmp/second.dmg")
        XCTAssertNil(model.applicationForDrop(payload))
    }

    @MainActor func testDragCannotStartWhileBusyOrForNonDiskImage() {
        let model = ArchiveWorkbench()
        let app = ArchiveEntry(path: "Example.app", kind: .directory)
        model.allEntries = [app]
        model.archiveURL = URL(fileURLWithPath: "/tmp/first.zip")
        XCTAssertNil(model.applicationDragData(for: app))
        model.archiveURL = URL(fileURLWithPath: "/tmp/first.dmg")
        model.busy = true
        XCTAssertNil(model.applicationDragData(for: app))
    }

    @MainActor func testDragProviderDeliversAcceptedApplication() async throws {
        let model = ArchiveWorkbench()
        let app = ArchiveEntry(path: "Example.app", kind: .directory)
        model.allEntries = [app]
        model.archiveURL = URL(fileURLWithPath: "/tmp/first.dmg")
        let provider = model.applicationDragProvider(for: app)
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(ArchiveWorkbench.applicationDragType))
        let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            provider.loadDataRepresentation(forTypeIdentifier: ArchiveWorkbench.applicationDragType) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? NSError(domain: "drag-test", code: 1)) }
            }
        }
        XCTAssertEqual(model.applicationForDrop(data), app)
    }
}
