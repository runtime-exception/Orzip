import Foundation
import XCTest
import OrzipKit
@testable import OrzipGUI

final class ExtractionWorkflowTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    private func archive() throws -> URL {
        let input = root.appendingPathComponent("report.txt")
        try Data("round trip".utf8).write(to: input)
        let archive = root.appendingPathComponent("报告.zip")
        let reporter = Reporter(stdout: StringOutput(), stderr: StringOutput())
        _ = try CreationPipeline(dependencies: EngineDependencies(runner: ProcessRunner()), reporter: reporter)
            .run(outputPath: archive.path, inputs: [input.path], options: CreateOptions(level: 6))
        return archive
    }
    @MainActor private func wait(_ model: ArchiveWorkbench) async throws {
        let deadline = Date().addingTimeInterval(20)
        while model.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.busy, "operation timed out")
    }

    @MainActor func testScanPresentationEndsOnSuccessAndFailure() async throws {
        let url = try archive()
        let model = ArchiveWorkbench()
        model.open(url: url)
        XCTAssertEqual(model.taskProgress?.phase, .parsing)
        XCTAssertEqual(model.taskProgress?.filename, url.lastPathComponent)
        XCTAssertEqual(model.taskProgress?.fraction, 0)
        try await wait(model)
        XCTAssertNil(model.taskProgress)
        XCTAssertEqual(model.archiveURL, url)

        let invalid = root.appendingPathComponent("invalid.zip")
        try Data("invalid".utf8).write(to: invalid)
        model.open(url: invalid)
        XCTAssertNotNil(model.taskProgress)
        try await wait(model)
        XCTAssertNil(model.taskProgress)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor func testCancelOpenKeepsPreviousArchiveAndDoesNotStartQueuedExtraction() async throws {
        let model = ArchiveWorkbench()
        let original = try archive()
        model.open(url: original)
        try await wait(model)
        let next = root.appendingPathComponent("新文件.zip")
        try fm.copyItem(at: original, to: next)
        let destination = root.appendingPathComponent("output")
        model.openAndExtract(url: next, to: destination)
        XCTAssertEqual(model.taskProgress?.filename, next.lastPathComponent)
        model.cancelTask()
        XCTAssertEqual(model.taskProgress?.state, .cancelling)
        try await wait(model)
        XCTAssertEqual(model.archiveURL, original)
        XCTAssertEqual(model.status, "已取消")
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.taskProgress)
        XCTAssertNil(model.completedOperation)
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        model.open(url: next)
        try await wait(model)
        XCTAssertEqual(model.archiveURL, next)
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
    }

    @MainActor func testCreationAndExtractionPresentTheirOwnFilenames() async throws {
        let model = ArchiveWorkbench()
        let input = root.appendingPathComponent("note.txt")
        try Data("example".utf8).write(to: input)
        let output = root.appendingPathComponent("result.zip")
        model.create(output: output, inputs: [input])
        XCTAssertEqual(model.taskProgress?.phase, .compressing)
        XCTAssertEqual(model.taskProgress?.filename, "result.zip")
        XCTAssertNil(model.taskProgress?.fraction)
        try await wait(model)
        XCTAssertNil(model.taskProgress)
        XCTAssertTrue(fm.fileExists(atPath: output.path))
        model.archiveURL = output
        model.extract(to: root)
        XCTAssertEqual(model.taskProgress?.phase, .extracting)
        XCTAssertEqual(model.taskProgress?.filename, "result.zip")
        try await wait(model)
        XCTAssertNil(model.taskProgress)
        XCTAssertNotNil(model.completedOperation)
    }

    func testTaskDetailsAreDelayedAndUseOnlyTheCurrentBytePass() throws {
        let url = root.appendingPathComponent("installer.ISO")
        var progress = ArchiveTaskProgress.opening(url)
        XCTAssertEqual(progress.phase, .diskImage)
        progress.start = 10
        progress.transfer = .init(bytes: 10_000_000, total: 40_000_000, start: 10)
        XCTAssertNil(progress.detail(at: 12.99))
        let reading = try XCTUnwrap(progress.detail(at: 14))
        XCTAssertTrue(reading.contains("0:12"))
        progress.transfer = .init(bytes: 40_000_000, total: 40_000_000, start: 10)
        progress.entries = 300
        let scanning = try XCTUnwrap(progress.detail(at: 16))
        XCTAssertTrue(scanning.contains("300"))
        XCTAssertFalse(scanning.contains("/"))
        progress.state = .cancelling
        XCTAssertNil(progress.detail(at: 17))
    }

    @MainActor func testDefaultExtractionCreatesArchiveNamedFolder() async throws {
        let archive = try archive()
        let destination = root.appendingPathComponent("output")
        let model = ArchiveWorkbench()
        model.archiveURL = archive
        model.extract(to: destination)
        try await wait(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("报告/report.txt"), encoding: .utf8), "round trip")
        XCTAssertFalse(fm.fileExists(atPath: destination.appendingPathComponent("report.txt").path))
        XCTAssertEqual(model.completedOperation?.destination, destination.appendingPathComponent("报告", isDirectory: true))
        XCTAssertEqual(model.completedOperation?.kind, .extraction)
        XCTAssertEqual(model.completedOperation?.source, archive)
    }

    @MainActor func testDirectExtractionAndKeepNeverRecycleSource() async throws {
        let archive = try archive()
        let before = try Data(contentsOf: archive)
        let model = ArchiveWorkbench()
        model.archiveURL = archive
        let output = root.appendingPathComponent("direct")
        model.extract(to: output, layout: .direct)
        try await wait(model)
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("report.txt"), encoding: .utf8), "round trip")
        XCTAssertEqual(model.completedOperation?.destination, output)
        XCTAssertTrue(model.resolveCompletion(deleteSource: false, recycle: { _ in XCTFail("keep must not recycle") }))
        XCTAssertNil(model.completedOperation)
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    func testCompoundNamesAndExistingFoldersAndDanglingLinks() throws {
        let archive = root.appendingPathComponent("报告.TAR.GZ")
        let desired = root.appendingPathComponent("报告", isDirectory: true)
        XCTAssertEqual(ExtractionLayout.namedFolder.destination(for: archive, in: root), desired)
        try fm.createDirectory(at: desired, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("报告 (2)").path, withDestinationPath: "/nonexistent-orzip-test")
        XCTAssertEqual(ExtractionLayout.namedFolder.destination(for: archive, in: root).lastPathComponent, "报告 (3)")
        XCTAssertEqual(ExtractionLayout.direct.destination(for: archive, in: root), root)
    }

    @MainActor func testDeletionOnlyRecyclesVerifiedSourceAndFailureDoesNotFinish() throws {
        let archive = try archive()
        let model = ArchiveWorkbench()
        model.completedOperation = ArchiveOperationCompletion(source: archive, destination: root, kind: .extraction,
                                                             sourceSnapshot: try ArchiveSourceSnapshot(archive))
        var recycled: URL?
        XCTAssertTrue(model.resolveCompletion(deleteSource: true, recycle: { recycled = $0 }))
        XCTAssertEqual(recycled, archive)
        XCTAssertNil(model.completedOperation)
        model.completedOperation = ArchiveOperationCompletion(source: archive, destination: root, kind: .extraction,
                                                             sourceSnapshot: try ArchiveSourceSnapshot(archive))
        XCTAssertFalse(model.resolveCompletion(deleteSource: true, recycle: { _ in throw CocoaError(.fileWriteNoPermission) }))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(fm.fileExists(atPath: archive.path))
    }

    @MainActor func testChangedSourceIsKeptAndFailedExtractionNeverOffersDeletion() async throws {
        let archive = try archive()
        let model = ArchiveWorkbench()
        model.completedOperation = ArchiveOperationCompletion(source: archive, destination: root, kind: .extraction,
                                                             sourceSnapshot: try ArchiveSourceSnapshot(archive))
        try Data("replacement".utf8).write(to: archive)
        XCTAssertFalse(model.resolveCompletion(deleteSource: true, recycle: { _ in XCTFail("changed source must be kept") }))
        XCTAssertNotNil(model.errorMessage)
        model.errorMessage = nil
        model.archiveURL = archive
        model.extract(to: root)
        try await wait(model)
        XCTAssertNil(model.completedOperation)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(fm.fileExists(atPath: archive.path))
    }

    @MainActor func testPasswordRetryKeepsResolvedFolderWithoutDoubleNesting() async throws {
        let input = root.appendingPathComponent("secret.txt")
        try Data("protected".utf8).write(to: input)
        let archive = root.appendingPathComponent("protected.zip")
        try run("/usr/bin/zip", ["-q", "-j", "-P", "secret", archive.path, input.path])
        let model = ArchiveWorkbench()
        model.archiveURL = archive
        let output = root.appendingPathComponent("output")
        model.extract(to: output)
        try await wait(model)
        XCTAssertTrue(model.passwordPrompt)
        XCTAssertNil(model.completedOperation)
        model.passwordInput = "secret"
        model.submitPassword()
        try await wait(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.completedOperation?.destination.lastPathComponent, "protected")
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("protected/secret.txt"), encoding: .utf8), "protected")
        XCTAssertFalse(fm.fileExists(atPath: output.appendingPathComponent("protected/protected").path))
    }

    @MainActor func testDiskImageHandsInstallerPackageToLauncher() async throws {
        let payload = root.appendingPathComponent("payload")
        let component = root.appendingPathComponent("component")
        try fm.createDirectory(at: payload, withIntermediateDirectories: true)
        try fm.createDirectory(at: component, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: component.appendingPathComponent("readme.txt"))
        let package = payload.appendingPathComponent("Fixture.PKG")
        try run("/usr/bin/pkgbuild", ["--root", component.path, "--identifier", "test.orzip.workflow.installer", package.path])
        let archive = root.appendingPathComponent("fixture.dmg")
        try run("/usr/bin/hdiutil", ["create", "-quiet", "-format", "UDZO", "-volname", "Installer Fixture", "-srcfolder", payload.path, archive.path])

        var launchedPackage: URL?
        defer {
            if let launchedPackage { StagingManager.shared.removeDirectory(launchedPackage.deletingLastPathComponent()) }
        }
        let model = ArchiveWorkbench(launchInstallerPackage: { url, completion in
            launchedPackage = url
            completion(nil)
        })
        model.open(url: archive)
        try await wait(model)
        let entry = try XCTUnwrap(model.filteredEntries.first { $0.basename == package.lastPathComponent })
        XCTAssertTrue(InstallerPackage.matches(entry, in: model.archiveURL))
        XCTAssertFalse(InstallerPackage.matches(ArchiveEntry(path: "image.png"), in: archive))
        XCTAssertFalse(InstallerPackage.matches(ArchiveEntry(path: "link.pkg", kind: .symlink), in: archive))
        XCTAssertFalse(InstallerPackage.matches(entry, in: root.appendingPathComponent("fixture.zip")))

        model.openInstallerPackage(entry)
        try await wait(model)
        let stagedPackage = try XCTUnwrap(launchedPackage)
        XCTAssertEqual(stagedPackage.lastPathComponent, package.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: stagedPackage), try Data(contentsOf: package))
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.preparedPreview)
        XCTAssertTrue(fm.fileExists(atPath: archive.path))
    }

    @MainActor func testDiskImageInstallPublishesSameCompletionAndKeepsImage() async throws {
        let payload = root.appendingPathComponent("payload")
        let app = payload.appendingPathComponent("Fixture.app/Contents")
        try fm.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("MacOS/Fixture"))
        let info = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture", "CFBundleIdentifier": "test.orzip.workflow",
                    "CFBundleDisplayName": "Disk Image Fixture"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try fm.createSymbolicLink(atPath: payload.appendingPathComponent("应用程序").path, withDestinationPath: "/Applications")
        let background = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII="))
        try background.write(to: payload.appendingPathComponent(".background.png"))
        let archive = root.appendingPathComponent("fixture.dmg")
        try run("/usr/bin/hdiutil", ["create", "-quiet", "-format", "UDZO", "-volname", "WorkflowFixture", "-srcfolder", payload.path, archive.path])
        let output = root.appendingPathComponent("Applications")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let model = ArchiveWorkbench()
        model.open(url: archive)
        XCTAssertEqual(model.taskProgress?.phase, .diskImage)
        try await wait(model)
        XCTAssertEqual(model.applicationsShortcutName, "应用程序")
        XCTAssertEqual(model.diskImageDisplayNames["Fixture.app"], "Disk Image Fixture")
        XCTAssertNotNil(model.diskImageBackground)
        XCTAssertEqual(model.filteredEntries.map(\.normalizedPath), ["Fixture.app"])
        model.install(application: ArchiveEntry(path: "Fixture.app", kind: .directory), to: output)
        try await wait(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.completedOperation?.kind, .installation)
        XCTAssertEqual(model.completedOperation?.source, archive)
        XCTAssertEqual(model.completedOperation?.destination.resolvingSymlinksInPath(), output.resolvingSymlinksInPath())
        XCTAssertTrue(fm.fileExists(atPath: output.appendingPathComponent("Fixture.app/Contents/MacOS/Fixture").path))
        XCTAssertTrue(model.resolveCompletion(deleteSource: false))
        XCTAssertTrue(fm.fileExists(atPath: archive.path))
        model.install(application: ArchiveEntry(path: "Fixture.app", kind: .directory), to: output, confirmReplacement: { _ in false })
        try await wait(model)
        XCTAssertNil(model.completedOperation)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.installationCancelled)
    }

    private func upgradeFixture() throws -> (URL, URL) {
        let payload = root.appendingPathComponent("upgrade/Fixture.app/Contents")
        try fm.createDirectory(at: payload.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: payload.appendingPathComponent("MacOS/Fixture"))
        let info = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture", "CFBundleIdentifier": "test.orzip.upgrade",
                    "CFBundleShortVersionString": "2.0", "CFBundleVersion": "20"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: payload.appendingPathComponent("Info.plist"))
        try Data("new".utf8).write(to: payload.appendingPathComponent("marker.txt"))
        let archive = root.appendingPathComponent("upgrade.tar")
        try run("/usr/bin/tar", ["-cf", archive.path, "-C", root.appendingPathComponent("upgrade").path, "Fixture.app"])
        let destination = root.appendingPathComponent("Applications")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try fm.copyItem(at: payload.deletingLastPathComponent(), to: destination.appendingPathComponent("Fixture.app"))
        var oldInfo = info
        oldInfo["CFBundleShortVersionString"] = "1.0"
        oldInfo["CFBundleVersion"] = "10"
        let contents = destination.appendingPathComponent("Fixture.app/Contents")
        try PropertyListSerialization.data(fromPropertyList: oldInfo, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try Data("old".utf8).write(to: contents.appendingPathComponent("marker.txt"))
        return (archive, destination)
    }

    @MainActor func testInstallerFailureRetryAndDoneRetainSourceAndUseExactDestination() async throws {
        let (archive, _) = try upgradeFixture()
        let model = ArchiveWorkbench()
        let application = ArchiveEntry(path: "Fixture.app", kind: .directory)
        model.archiveURL = archive
        model.diskImageDisplayNames[application.normalizedPath] = "测试应用"
        let directory = root.appendingPathComponent("custom")
        model.install(application: application, to: directory)
        XCTAssertEqual(model.taskProgress?.phase, .unpackingApp)
        XCTAssertEqual(model.taskProgress?.subtitle, archive.lastPathComponent)
        XCTAssertNil(model.taskProgress?.fraction)
        try await wait(model)
        guard case .failed(let reason) = model.taskProgress?.state else { return XCTFail("Missing error page") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertNil(model.errorMessage, "The dedicated error page must not trigger a second alert")
        XCTAssertNil(model.completedOperation)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        model.retryInstallation()
        XCTAssertEqual(model.taskProgress?.state, .running)
        try await wait(model)
        let target = directory.appendingPathComponent("Fixture.app")
        guard case .installed(let url) = model.taskProgress?.state else { return XCTFail("Missing success page") }
        XCTAssertEqual(url.resolvingSymlinksInPath().path, target.resolvingSymlinksInPath().path)
        XCTAssertEqual(model.taskProgress?.subtitle, "测试应用")
        XCTAssertEqual(model.taskProgress?.fraction, 1)
        XCTAssertEqual(model.taskProgress?.phase, .installing)
        model.dismissInstallationResult()
        XCTAssertNil(model.taskProgress)
        XCTAssertNil(model.completedOperation)
        XCTAssertTrue(fm.fileExists(atPath: archive.path))
        XCTAssertTrue(fm.fileExists(atPath: target.path))
    }

    @MainActor func testCancelInstallationReturnsToArchiveWithoutExitOrError() async throws {
        let (archive, destination) = try upgradeFixture()
        let model = ArchiveWorkbench()
        model.archiveURL = archive
        model.install(application: ArchiveEntry(path: "Fixture.app", kind: .directory), to: destination,
                      confirmReplacement: { _ in XCTFail("Cancelled before confirmation"); return true })
        model.cancelTask()
        XCTAssertEqual(model.taskProgress?.state, .cancelling)
        try await wait(model)
        XCTAssertNil(model.taskProgress)
        XCTAssertFalse(model.installationCancelled)
        XCTAssertEqual(model.archiveURL, archive)
        XCTAssertNil(model.completedOperation)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Fixture.app/Contents/marker.txt"), encoding: .utf8), "old")
    }

    @MainActor func testConfirmedUpgradePublishesNewPackageAndCompletion() async throws {
        let (archive, destination) = try upgradeFixture()
        let model = ArchiveWorkbench()
        model.archiveURL = archive
        var asked = false
        model.install(application: ArchiveEntry(path: "Fixture.app", kind: .directory), to: destination, confirmReplacement: { replacement in
            asked = true
            XCTAssertEqual(replacement.installedVersion.version, "1.0")
            XCTAssertEqual(replacement.incomingVersion.version, "2.0")
            XCTAssertTrue(ApplicationReplacementPrompt.message(for: replacement).contains("升级"))
            return true
        })
        try await wait(model)
        XCTAssertTrue(asked)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.installationCancelled)
        let progress = try XCTUnwrap(model.operationProgress)
        XCTAssertGreaterThan(progress.totalBytes, 0)
        XCTAssertEqual(progress.copiedBytes, progress.totalBytes)
        XCTAssertEqual(model.completedOperation?.kind, .installation)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Fixture.app/Contents/marker.txt"), encoding: .utf8), "new")
    }

    @MainActor func testDeclinedUpgradeStaysInOrzipAndPreservesOriginal() async throws {
        let (archive, destination) = try upgradeFixture()
        let source = try Data(contentsOf: archive)
        let model = ArchiveWorkbench()
        model.archiveURL = archive
        model.install(application: ArchiveEntry(path: "Fixture.app", kind: .directory), to: destination, confirmReplacement: { _ in false })
        try await wait(model)
        XCTAssertFalse(model.installationCancelled)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.completedOperation)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Fixture.app/Contents/marker.txt"), encoding: .utf8), "old")
        XCTAssertEqual(try Data(contentsOf: archive), source)
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NSError(domain: "fixture", code: Int(process.terminationStatus)) }
    }
}
