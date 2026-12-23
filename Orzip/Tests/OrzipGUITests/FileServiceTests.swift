import AppKit
import XCTest
import OrzipKit
@testable import OrzipGUI

final class FileServiceTests: XCTestCase {
    func testAllServicesHaveUniqueActionsAndNames() {
        XCTAssertEqual(FileServiceAction.allCases.count, 6)
        XCTAssertEqual(Set(FileServiceAction.allCases.map(\.rawValue)).count, 6)
        XCTAssertEqual(Set(FileServiceAction.allCases.map(\.menuTitle)).count, 6)
    }

    func testPackagedServiceDeclarationsMatchHandlers() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("packaging/Services.plist"))
        let services = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]])
        XCTAssertEqual(services.count, FileServiceAction.allCases.count)
        for action in FileServiceAction.allCases {
            let service = try XCTUnwrap(services.first { $0["NSUserData"] as? String == action.rawValue })
            XCTAssertEqual((service["NSMenuItem"] as? [String: String])?["default"], action.menuTitle)
            XCTAssertEqual(service["NSMessage"] as? String, "performOrzipService")
            XCTAssertEqual(service["NSPortName"] as? String, "Orzip")
            XCTAssertNotNil(service["NSRequiredContext"])
            XCTAssertEqual(service["NSSendFileTypes"] as? [String], ["public.item"])
        }
    }

    func testExtractionValidatesEverySelectedFile() throws {
        let zip = URL(fileURLWithPath: "/tmp/a.zip")
        let text = URL(fileURLWithPath: "/tmp/b.txt")
        XCTAssertThrowsError(try FileServiceRequest(action: .extractHere, urls: [zip, text]))
        XCTAssertNoThrow(try FileServiceRequest(action: .extractHere, urls: [zip, URL(fileURLWithPath: "/tmp/b.tar.gz")]))
        XCTAssertThrowsError(try FileServiceRequest(action: .browseArchive, urls: [zip, zip]))
        XCTAssertThrowsError(try FileServiceRequest(action: .compressDefault, urls: []))
        XCTAssertThrowsError(try FileServiceRequest(action: .compressDefault, urls: [URL(string: "https://example.com/a.zip")!]))
    }

    @MainActor func testReceivesModernFileURLs() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let urls = [URL(fileURLWithPath: "/tmp/中文 文档.txt"), URL(fileURLWithPath: "/tmp/folder", isDirectory: true)]
        XCTAssertTrue(board.writeObjects(urls as [NSURL]))
        XCTAssertEqual(FileServices.fileURLs(from: board).map(\.path), urls.map(\.path))
    }

    @MainActor func testReceivesLegacyFinderFileListAndReportsBadRequests() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.declareTypes([NSPasteboard.PasteboardType("NSFilenamesPboardType")], owner: nil)
        board.setPropertyList(["/tmp/a.txt", "/tmp/b.txt"], forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        let provider = FileServices()
        var error: NSString?
        provider.performOrzipService(board, userData: "compressDefault", error: &error)
        XCTAssertNil(error)
        XCTAssertEqual(provider.requests.first?.urls.map(\.path), ["/tmp/a.txt", "/tmp/b.txt"])
        XCTAssertEqual(provider.requests.first?.action, .compressDefault)
        provider.performOrzipService(board, userData: "extractHere", error: &error)
        XCTAssertNotNil(error)
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertTrue(provider.responds(to: NSSelectorFromString("performOrzipService:userData:error:")))
    }

    func testQuickCompressionChoosesUnusedName() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("report.txt")
        try Data("content".utf8).write(to: input)
        try Data("existing archive".utf8).write(to: directory.appendingPathComponent("report.zip"))
        let output = try XCTUnwrap(FileServiceRequest.quickArchiveURL(for: [input]))
        XCTAssertEqual(output.lastPathComponent, "report (1).zip")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("report.zip"), encoding: .utf8), "existing archive")
    }

    @MainActor func testServiceOpenAndExtractCompletesOriginalRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("report.txt")
        try Data("service round trip".utf8).write(to: input)
        let archive = try XCTUnwrap(FileServiceRequest.quickArchiveURL(for: [input]))
        let dependencies = EngineDependencies(runner: ProcessRunner())
        let reporter = Reporter(stdout: StringOutput(), stderr: StringOutput())
        let code = try CreationPipeline(dependencies: dependencies, reporter: reporter)
            .run(outputPath: archive.path, inputs: [input.path], options: CreateOptions(level: 6))
        XCTAssertEqual(code, .ok)
        let model = ArchiveWorkbench()
        let destination = directory.appendingPathComponent("output")
        model.openAndExtract(url: archive, to: destination)
        let deadline = Date().addingTimeInterval(10)
        while model.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.status.hasPrefix("解压完成"), model.status)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("report.txt"), encoding: .utf8), "service round trip")
    }
}
