@preconcurrency import AppKit
import XCTest
import ImageIO
import OrzipKit
@preconcurrency @testable import OrzipGUI

final class ArchiveMemberInteractionTests: XCTestCase {
    @MainActor func testArchiveThumbnailLoadsImageMember() async throws {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let file = root.appendingPathComponent("photo.png")
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
        let archive = root.appendingPathComponent("image.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-j", archive.path, file.path]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let model = ArchiveWorkbench()
        model.open(url: archive)
        try await wait(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.allEntries.map(\.normalizedPath), ["photo.png"])
        XCTAssertFalse(model.allEntries[0].isEncrypted)
        XCTAssertEqual(model.allEntries[0].kind, .file)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        XCTAssertNotNil(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary))
        let session = try ArchiveMemberSession(archive: archive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try session.fileURL(for: "photo.png").path))
        model.loadThumbnails()
        for _ in 0..<200 where model.diskImageIcons["photo.png"] == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(model.diskImageIcons["photo.png"])
    }
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orzip-interaction-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func archive(password: String? = nil) throws -> URL {
        let file = root.appendingPathComponent("hello.txt")
        try Data("preview payload".utf8).write(to: file)
        let archive = root.appendingPathComponent("fixture.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-j"] + (password.map { ["-P", $0] } ?? []) + [archive.path, file.path]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    @MainActor private func wait(_ model: ArchiveWorkbench) async throws {
        for _ in 0..<300 {
            if !model.busy { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("member operation timed out")
    }

    @MainActor func testMissingSevenZipShowsChineseRecoveryWithoutExitCode() async throws {
        let previous = ProcessInfo.processInfo.environment["ORZIP_7ZZ"]
        setenv("ORZIP_7ZZ", "/nonexistent/orzip-test-7zz", 1)
        defer {
            if let previous { setenv("ORZIP_7ZZ", previous, 1) } else { unsetenv("ORZIP_7ZZ") }
        }
        let url = root.appendingPathComponent("fixture.7z")
        try Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 0]).write(to: url)
        let model = ArchiveWorkbench()
        model.open(url: url)
        try await wait(model)
        XCTAssertEqual(model.errorTitle, "解压引擎不可用")
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertTrue(message.contains("重新安装完整的最新版 Orzip"))
        XCTAssertFalse(message.contains("退出码"))
        XCTAssertFalse(message.contains("7zz not"))
    }

    @MainActor func testExtractSelectionRetriesWithPasswordAndKeepsBrowserOpen() async throws {
        let model = ArchiveWorkbench()
        model.open(url: try archive(password: "secret"))
        try await wait(model)
        model.extractSelection(["hello.txt"], to: root)
        try await wait(model)
        XCTAssertTrue(model.passwordPrompt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("hello (1).txt").path))
        model.passwordInput = "secret"
        model.submitPassword()
        try await wait(model)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("hello (1).txt"), encoding: .utf8), "preview payload")
        XCTAssertNil(model.taskProgress)
        XCTAssertNil(model.completedOperation)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.status, "解压完成")
    }

    @MainActor func testPreviewPasswordRetryProducesContentWithoutCompletionOrSourceDeletion() async throws {
        let url = try archive(password: "secret")
        let model = ArchiveWorkbench()
        model.open(url: url)
        try await wait(model)
        let entry = ArchiveEntry(path: "hello.txt", isEncrypted: true)
        model.preview(entry)
        try await wait(model)
        XCTAssertTrue(model.passwordPrompt)
        XCTAssertNil(model.preparedPreview)
        model.passwordInput = "secret"
        model.submitPassword()
        try await wait(model)
        let preview = try XCTUnwrap(model.preparedPreview)
        XCTAssertEqual(try String(contentsOf: preview.url, encoding: .utf8), "preview payload")
        XCTAssertNil(model.completedOperation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor func testFilePromisesWriteActualContentAndPreserveInternalApplicationType() async throws {
        let session = try ArchiveMemberSession(archive: archive())
        let entry = ArchiveEntry(path: "hello.txt")
        let payload = Data("internal drag".utf8)
        let provider = ArchiveFilePromise.makeProviders(entries: [entry], session: session,
            applicationData: { _ in payload }, onError: { _ in XCTFail("unexpected promise error") })[0]
        XCTAssertEqual(provider.pasteboardPropertyList(forType: NSPasteboard.PasteboardType(ArchiveWorkbench.applicationDragType)) as? Data, payload)
        let delegate = try XCTUnwrap(provider.delegate)
        XCTAssertFalse(delegate.operationQueue?(for: provider) === OperationQueue.main)
        let output = root.appendingPathComponent("received.txt")
        let done = expectation(description: "promise write")
        delegate.operationQueue?(for: provider).addOperation {
            delegate.filePromiseProvider(provider, writePromiseTo: output) { error in
                XCTAssertNil(error)
                done.fulfill()
            }
        }
        await fulfillment(of: [done], timeout: 10)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "preview payload")
    }

    @MainActor func testNativeInstallationTargetReceivesInternalApplicationPayload() throws {
        let model = ArchiveWorkbench()
        let app = ArchiveEntry(path: "Example.app", kind: .directory)
        model.archiveURL = root.appendingPathComponent("fixture.dmg")
        model.allEntries = [app]
        let offerID = UUID()
        let payload = try XCTUnwrap(model.applicationDragData(for: app, offerID: offerID))
        let providers = ArchiveFilePromise.makeProviders(entries: [app], session: try ArchiveMemberSession(archive: archive()), offerID: offerID,
            applicationData: { _ in payload }, onError: { _ in XCTFail("unexpected error") })
        let target = NativeApplicationDropTarget.DropView()
        target.canAccept = { model.applicationForDrop($0) != nil }
        var accepted: ArchiveEntry?
        target.install = { accepted = model.acceptApplicationDrop($0) }
        XCTAssertTrue(target.registeredDraggedTypes.contains(
            NSPasteboard.PasteboardType(ArchiveWorkbench.applicationDragType)))
        XCTAssertTrue(target.receiveData(payload))
        XCTAssertEqual(accepted, app)
        XCTAssertFalse(ArchivePromiseActivity.hasPending)
        model.busy = true
        XCTAssertFalse(target.receiveData(payload))
        XCTAssertEqual(providers.count, 1)
    }

    @MainActor func testInstallationTargetCoalescesRepeatedHighlightUpdates() {
        let target = NativeApplicationDropTarget.DropView()
        var updates: [Bool] = []
        target.targeted = { updates.append($0) }
        target.updateTargeted(true)
        target.updateTargeted(true)
        target.updateTargeted(true)
        target.updateTargeted(false)
        target.updateTargeted(false)
        XCTAssertEqual(updates, [true, false])
    }

    func testDragPayloadDecodesOncePerPasteboardChange() {
        let payload = Data("accepted".utf8)
        var loads = 0
        var cache = DragPayloadCache()
        XCTAssertEqual(cache.value(changeCount: 42, load: {
            loads += 1
            return payload
        }), payload)
        XCTAssertEqual(cache.value(changeCount: 42, load: {
            loads += 1
            return Data("different".utf8)
        }), payload)
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(cache.value(changeCount: 43, load: {
            loads += 1
            return Data("next drag".utf8)
        }), Data("next drag".utf8))
        XCTAssertEqual(loads, 2)
    }

    @MainActor func testDragMouseDownReturnsToTheNormalEventLoop() throws {
        let source = NativeArchiveDragSource.DragView()
        var preparedDrag = false
        source.select = { _, preparing in preparedDrag = preparing }
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        source.mouseDown(with: event)
        XCTAssertTrue(preparedDrag, "mouseDown must return without waiting synchronously for mouseDragged")
    }

    @MainActor func testPromiseNamesDisambiguateSameBasenamesAndCollapseNestedSelections() throws {
        let session = try ArchiveMemberSession(archive: archive())
        let entries = [ArchiveEntry(path: "a", kind: .directory), ArchiveEntry(path: "a/file.txt"),
                       ArchiveEntry(path: "b/file.txt"), ArchiveEntry(path: "c/file.txt")]
        let providers = ArchiveFilePromise.makeProviders(entries: entries, session: session,
            applicationData: { _ in nil }, onError: { _ in })
        let names = providers.map { $0.delegate!.filePromiseProvider($0, fileNameForType: $0.fileType) }
        XCTAssertEqual(names, ["a", "file.txt", "file (2).txt"])
    }

    @MainActor func testPasswordRetryRejectsArchiveReplacedWhilePromptIsOpen() async throws {
        let url = try archive(password: "secret")
        let model = ArchiveWorkbench()
        model.open(url: url)
        try await wait(model)
        model.preview(ArchiveEntry(path: "hello.txt", isEncrypted: true))
        try await wait(model)
        XCTAssertTrue(model.passwordPrompt)
        try FileManager.default.removeItem(at: url)
        _ = try archive(password: "secret")
        model.passwordInput = "secret"
        model.submitPassword()
        try await wait(model)
        XCTAssertNil(model.preparedPreview)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor func testCancelledPromiseDoesNotBlockQuitWhilePasteboardStillRetainsProvider() throws {
        let appDelegate = AppDelegate()
        let session = try ArchiveMemberSession(archive: archive())
        let provider = ArchiveFilePromise.makeProviders(entries: [ArchiveEntry(path: "hello.txt")],
            session: session, applicationData: { _ in nil }, onError: { _ in })[0]
        XCTAssertFalse(appDelegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        provider.finishOffering()
        XCTAssertTrue(appDelegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        XCTAssertNotNil(provider.delegate)
    }

    @MainActor func testAcceptedExternalDragRemainsPendingUntilWriterFinishes() throws {
        let session = try ArchiveMemberSession(archive: archive())
        let providers = ArchiveFilePromise.makeProviders(entries: [ArchiveEntry(path: "hello.txt")],
            session: session, applicationData: { _ in nil }, onError: { _ in XCTFail("unexpected error") })
        ArchiveFilePromise.finishDrag(providers, operation: .copy)
        XCTAssertTrue(ArchivePromiseActivity.hasPending)
        let provider = providers[0]
        let delegate = try XCTUnwrap(provider.delegate)
        delegate.filePromiseProvider(provider, writePromiseTo: root.appendingPathComponent("copied.txt")) { XCTAssertNil($0) }
        XCTAssertFalse(ArchivePromiseActivity.hasPending)
    }

    @MainActor func testInternalDropAcknowledgesEntireBatchWithoutFinishingAnotherDrag() throws {
        let session = try ArchiveMemberSession(archive: archive())
        let firstID = UUID(), secondID = UUID()
        let first = ArchiveFilePromise.makeProviders(entries: [ArchiveEntry(path: "one.app", kind: .directory), ArchiveEntry(path: "hello.txt")],
            session: session, offerID: firstID, applicationData: { _ in Data("app".utf8) }, onError: { _ in })
        let second = ArchiveFilePromise.makeProviders(entries: [ArchiveEntry(path: "hello.txt")],
            session: session, offerID: secondID, applicationData: { _ in nil }, onError: { _ in })
        ArchiveFilePromise.finishDrag(first, operation: .copy)
        ArchiveFilePromise.finishDrag(second, operation: .copy)
        ArchiveFilePromise.acceptInternalDrop(firstID)
        XCTAssertTrue(ArchivePromiseActivity.hasPending)
        ArchiveFilePromise.acceptInternalDrop(firstID)
        XCTAssertTrue(ArchivePromiseActivity.hasPending)
        ArchiveFilePromise.acceptInternalDrop(secondID)
        XCTAssertFalse(ArchivePromiseActivity.hasPending)
        XCTAssertEqual(first.count + second.count, 3)
    }

    @MainActor func testRejectedInternalDropStillReleasesOffersFromAnotherWindow() throws {
        let source = ArchiveWorkbench(), target = ArchiveWorkbench()
        source.archiveURL = root.appendingPathComponent("source.dmg")
        target.archiveURL = source.archiveURL
        let application = ArchiveEntry(path: "Example.app", kind: .directory)
        source.allEntries = [application]
        target.allEntries = [application]
        let offerID = UUID()
        let payload = try XCTUnwrap(source.applicationDragData(for: application, offerID: offerID))
        let session = try ArchiveMemberSession(archive: archive())
        let providers = ArchiveFilePromise.makeProviders(entries: [application], session: session, offerID: offerID,
            applicationData: { _ in payload }, onError: { _ in })
        ArchiveFilePromise.finishDrag(providers, operation: .copy)
        XCTAssertTrue(ArchivePromiseActivity.hasPending)
        XCTAssertNil(target.acceptApplicationDrop(payload))
        XCTAssertFalse(ArchivePromiseActivity.hasPending)
    }

    @MainActor func testOutstandingPromisePreventsLastWindowTerminationUntilReleased() throws {
        let appDelegate = AppDelegate()
        XCTAssertTrue(appDelegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        let session = try ArchiveMemberSession(archive: archive())
        var providers: [ArchiveFilePromise]? = ArchiveFilePromise.makeProviders(entries: [ArchiveEntry(path: "hello.txt")],
            session: session, applicationData: { _ in nil }, onError: { _ in })
        XCTAssertEqual(providers?.count, 1)
        XCTAssertFalse(appDelegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        providers = nil
        XCTAssertTrue(appDelegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
}
