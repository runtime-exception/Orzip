import Darwin
import Foundation
import XCTest
@testable import OrzipKit

final class ApplicationPackageTests: XCTestCase {
    private var workspace: TestWorkspace!
    private let fm = FileManager.default

    override func setUpWithError() throws { workspace = try TestWorkspace() }
    override func tearDownWithError() throws { workspace = nil }

    @discardableResult
    private func makeApplication(_ path: String = "source/Fixture.app", signed: Bool = false) throws -> URL {
        let app = workspace.url(path)
        try workspace.mkdir(path + "/Contents/MacOS")
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                        to: app.appendingPathComponent("Contents/MacOS/Fixture"))
        try fm.setAttributes([.posixPermissions: 0o751], ofItemAtPath: app.appendingPathComponent("Contents/MacOS/Fixture").path)
        let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture",
                                  "CFBundleIdentifier": "test.orzip.fixture", "CFBundleName": "Fixture",
                                  "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        for name in ["desktop.ini", ".DS_Store", ".background/image.png"] {
            try workspace.write(path + "/Contents/Resources/" + name, "signed payload: " + name)
        }
        let framework = path + "/Contents/Frameworks/Fixture.framework"
        try workspace.mkdir(framework + "/Versions/A/Resources")
        try workspace.write("framework.c", "int fixture(void) { return 42; }\n")
        let compile = try TestTools.run("/usr/bin/cc", ["-dynamiclib", workspace.path("framework.c"), "-o", workspace.path(framework + "/Versions/A/Fixture")])
        XCTAssertEqual(compile.status, 0, compile.stderr)
        let frameworkInfo: [String: Any] = ["CFBundlePackageType": "FMWK", "CFBundleExecutable": "Fixture",
                                           "CFBundleIdentifier": "test.orzip.fixture.framework", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: frameworkInfo, format: .xml, options: 0)
            .write(to: workspace.url(framework + "/Versions/A/Resources/Info.plist"))
        try workspace.symlink(framework + "/Versions/Current", to: "A")
        try workspace.symlink(framework + "/Fixture", to: "Versions/Current/Fixture")
        try workspace.symlink(framework + "/Resources", to: "Versions/Current/Resources")
        try fm.setAttributes([.posixPermissions: 0o711], ofItemAtPath: app.appendingPathComponent("Contents/Resources").path)
        let xattr = try TestTools.run("/usr/bin/xattr", ["-w", "test.orzip.directory", "preserve-me", app.appendingPathComponent("Contents/Resources").path])
        XCTAssertEqual(xattr.status, 0, xattr.stderr)
        if signed {
            let nestedSignature = try TestTools.run("/usr/bin/codesign", ["--force", "--sign", "-", workspace.path(framework)])
            XCTAssertEqual(nestedSignature.status, 0, nestedSignature.stderr)
            let signature = try TestTools.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
            XCTAssertEqual(signature.status, 0, signature.stderr)
            try verifySignature(app)
        }
        return app
    }

    private func verifySignature(_ app: URL) throws {
        let result = try TestTools.run("/usr/bin/codesign", ["--verify", "--strict", app.path])
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    private func assertIntact(_ app: URL) throws {
        for name in ["desktop.ini", ".DS_Store", ".background/image.png"] {
            XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("Contents/Resources/" + name), encoding: .utf8),
                           "signed payload: " + name)
        }
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: app.appendingPathComponent("Contents/Frameworks/Fixture.framework/Versions/Current").path), "A")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: app.appendingPathComponent("Contents/Frameworks/Fixture.framework/Fixture").path), "Versions/Current/Fixture")
        let permissions = try fm.attributesOfItem(atPath: app.appendingPathComponent("Contents/Resources").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o711)
        let xattr = try TestTools.run("/usr/bin/xattr", ["-p", "test.orzip.directory", app.appendingPathComponent("Contents/Resources").path])
        XCTAssertEqual(xattr.status, 0, xattr.stderr)
        XCTAssertEqual(xattr.stdout.trimmingCharacters(in: .newlines), "preserve-me")
    }

    private func manifest(_ app: URL, prefix: String = "Fixture.app") -> [ArchiveEntry] {
        var entries = [ArchiveEntry(path: prefix + "/", kind: .directory)]
        let enumerator = fm.enumerator(at: app, includingPropertiesForKeys: nil)!
        for case let child as URL in enumerator {
            let relative = String(child.path.dropFirst(app.path.count + 1))
            let type = try? fm.attributesOfItem(atPath: child.path)[.type] as? FileAttributeType
            let kind: EntryKind = type == .typeDirectory ? .directory : type == .typeSymbolicLink ? .symlink : .file
            entries.append(ArchiveEntry(path: prefix + "/" + relative, kind: kind))
        }
        return entries
    }

    func testPublisherKeepsSignedPackageResourcesAndMetadataWithStripAuxiliary() throws {
        let app = try makeApplication("staging/Fixture.app", signed: true)
        try workspace.write("staging/Fixture.app/Contents/Resources/._payload", "package resource")
        // Re-sign after adding the resource; hdiutil/tar fixture creation interprets `._*`
        // names as AppleDouble metadata, so that filename is covered directly here.
        let resign = try TestTools.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        XCTAssertEqual(resign.status, 0, resign.stderr)
        try workspace.write("staging/.background/image.png", "presentation")
        var entries = manifest(app)
        entries += [ArchiveEntry(path: ".background/", kind: .directory), ArchiveEntry(path: ".background/image.png", kind: .file)]
        let publisher = Publisher(destination: workspace.url("out"), policy: .rename, stripAuxiliary: true,
                                  reporter: Reporter(stdout: StringOutput(), stderr: StringOutput()))
        try publisher.prepare()
        let summary = publisher.publish(entries: entries, staging: workspace.url("staging"))
        XCTAssertEqual(summary.failed, 0)
        XCTAssertEqual(summary.extracted, 1)
        XCTAssertEqual(summary.skipped, 2)
        XCTAssertFalse(workspace.exists("out/.background"))
        XCTAssertEqual(workspace.contents("out/Fixture.app/Contents/Resources/._payload"), "package resource")
        try assertIntact(workspace.url("out/Fixture.app"))
        try verifySignature(workspace.url("out/Fixture.app"))
        try verifySignature(app)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testPackageRootRenameSkipAndOverwriteNeverMergeInteriors() throws {
        for policy in ConflictPolicy.allCases {
            let prefix = policy.rawValue
            let app = try makeApplication(prefix + "/staging/Fixture.app")
            try workspace.write(prefix + "/out/Fixture.app/Contents/old-only.txt", "old")
            let publisher = Publisher(destination: workspace.url(prefix + "/out"), policy: policy, stripAuxiliary: true,
                                      reporter: Reporter(stdout: StringOutput(), stderr: StringOutput()))
            try publisher.prepare()
            let result = publisher.publish(entries: manifest(app), staging: workspace.url(prefix + "/staging"))
            XCTAssertEqual(result.failed, 0)
            switch policy {
            case .rename:
                XCTAssertEqual(result.renamed, 1)
                XCTAssertTrue(workspace.exists(prefix + "/out/Fixture.app/Contents/old-only.txt"))
                XCTAssertFalse(workspace.exists(prefix + "/out/Fixture (1).app/Contents/old-only.txt"))
                try assertIntact(workspace.url(prefix + "/out/Fixture (1).app"))
            case .skip:
                XCTAssertEqual(result.skipped, 1)
                XCTAssertEqual(workspace.entries(prefix + "/out/Fixture.app/Contents"), ["old-only.txt"])
            case .overwrite:
                XCTAssertFalse(workspace.exists(prefix + "/out/Fixture.app/Contents/old-only.txt"))
                try assertIntact(workspace.url(prefix + "/out/Fixture.app"))
            }
        }
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testPackageCopyFailurePreservesExistingApplication() throws {
        try workspace.write("out/Fixture.app/Contents/original", "original")
        XCTAssertThrowsError(try PackageTransfer.publish(source: workspace.url("missing.app"),
                                                         target: workspace.url("out/Fixture.app"), overwrite: true))
        XCTAssertEqual(workspace.contents("out/Fixture.app/Contents/original"), "original")
        try workspace.mkdir("staging")
        let publisher = Publisher(destination: workspace.url("out"), policy: .overwrite, stripAuxiliary: true,
                                  reporter: Reporter(stdout: StringOutput(), stderr: StringOutput()))
        try publisher.prepare()
        let summary = publisher.publish(entries: [ArchiveEntry(path: "Fixture.app/", kind: .directory),
                                                   ArchiveEntry(path: "Fixture.app/Contents/MacOS/Fixture", kind: .file)],
                                        staging: workspace.url("staging"))
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(summary.extracted, 0)
        XCTAssertEqual(workspace.entries("out/Fixture.app/Contents"), ["original"])
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testPackageCommitFailureRestoresWholeOriginalApplication() throws {
        let original = try makeApplication("out/Fixture.app", signed: true)
        let incoming = try makeApplication("source/Fixture.app")
        try workspace.write("out/Fixture.app/Contents/Resources/old-only", "original marker")
        let resign = try TestTools.run("/usr/bin/codesign", ["--force", "--sign", "-", original.path])
        XCTAssertEqual(resign.status, 0, resign.stderr)
        var attemptedCommit = false
        XCTAssertThrowsError(try PackageTransfer.publish(source: incoming, target: original, overwrite: true,
                                                         commit: { _, target in
            attemptedCommit = true
            XCTAssertFalse(self.fm.fileExists(atPath: target.path), "original should be backed up before commit")
            throw NSError(domain: "InjectedCommitFailure", code: 1)
        }))
        XCTAssertTrue(attemptedCommit)
        XCTAssertEqual(workspace.contents("out/Fixture.app/Contents/Resources/old-only"), "original marker")
        try assertIntact(original)
        try verifySignature(original)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testPackageCopyReportsRealMonotonicByteProgress() throws {
        let incoming = try makeApplication("source/Fixture.app")
        let target = workspace.url("out/Fixture.app")
        try workspace.mkdir("out")
        var events: [ApplicationCopyProgress] = []
        try PackageTransfer.publish(source: incoming, target: target, overwrite: false,
                                    progress: { events.append($0) })
        let first = try XCTUnwrap(events.first)
        let last = try XCTUnwrap(events.last)
        XCTAssertEqual(first.copiedBytes, 0)
        XCTAssertGreaterThan(first.totalBytes, 0)
        XCTAssertEqual(last.copiedBytes, last.totalBytes)
        XCTAssertEqual(last.totalBytes, first.totalBytes)
        for pair in zip(events, events.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.1.copiedBytes, pair.0.copiedBytes)
        }
        try assertIntact(target)
    }

    func testCleanupDuringReplacementCannotDeleteOriginalBackup() throws {
        let original = try makeApplication("out/Fixture.app")
        let incoming = try makeApplication("source/Fixture.app")
        try workspace.write("out/Fixture.app/original.txt", "keep original")
        XCTAssertThrowsError(try PackageTransfer.publish(source: incoming, target: original, overwrite: true, commit: { _, _ in
            CleanupRegistry.shared.runAll()
            throw NSError(domain: "InterruptedCommit", code: 1)
        }))
        XCTAssertEqual(workspace.contents("out/Fixture.app/original.txt"), "keep original")
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }

    func testImplicitAppDirectoryAndNestedAppRemainAtomic() throws {
        let app = try makeApplication("staging/Folder/Fixture.app")
        try workspace.write("staging/Folder/Fixture.app/Contents/Helpers/Nested.app/Contents/desktop.ini", "nested")
        let entries = manifest(app, prefix: "Folder/Fixture.app").filter { !$0.isDirectory }
        let publisher = Publisher(destination: workspace.url("out"), policy: .rename, stripAuxiliary: true,
                                  reporter: Reporter(stdout: StringOutput(), stderr: StringOutput()))
        try publisher.prepare()
        let result = publisher.publish(entries: entries, staging: workspace.url("staging"))
        XCTAssertEqual(result.extracted, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(workspace.contents("out/Folder/Fixture.app/Contents/Helpers/Nested.app/Contents/desktop.ini"), "nested")
        try assertIntact(workspace.url("out/Folder/Fixture.app"))
    }

    func testInstallerFromTarPreservesSignatureAndSourceAndRefusesOverwrite() throws {
        let app = try makeApplication("Fixture.app", signed: true)
        try workspace.createTar("fixture.tar", entries: ["Fixture.app"])
        try workspace.mkdir("Applications")
        let archiveBefore = try Data(contentsOf: workspace.url("fixture.tar"))
        let installer = ApplicationInstaller()
        let installed = try installer.install(archive: workspace.url("fixture.tar"), applicationPath: "Fixture.app",
                                              destinationDirectory: workspace.url("Applications"))
        XCTAssertEqual(installed.resolvingSymlinksInPath().path, workspace.url("Applications/Fixture.app").resolvingSymlinksInPath().path)
        try assertIntact(installed)
        try verifySignature(installed)
        try assertIntact(app)
        try verifySignature(app)
        XCTAssertEqual(try Data(contentsOf: workspace.url("fixture.tar")), archiveBefore)
        XCTAssertThrowsError(try installer.install(archive: workspace.url("fixture.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications")))
        try verifySignature(installed)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testZIPExtractionPreservesSignedPackageAndFrameworkLinks() throws {
        let source = try makeApplication("Fixture.app", signed: true)
        try workspace.createZip("fixture.zip", entries: ["Fixture.app"], extraArguments: ["-y"])
        let result = runOrzip(["extract", workspace.path("fixture.zip"), "-o", workspace.path("out"), "--strip-aux"])
        XCTAssertEqual(result.code, 0, result.stderr)
        let output = workspace.url("out/Fixture.app")
        try verifySignature(output)
        try verifySignature(source)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("Contents/Resources/desktop.ini")),
                       try Data(contentsOf: source.appendingPathComponent("Contents/Resources/desktop.ini")))
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("Contents/Resources/.DS_Store")),
                       try Data(contentsOf: source.appendingPathComponent("Contents/Resources/.DS_Store")))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: output.appendingPathComponent("Contents/Frameworks/Fixture.framework/Versions/Current").path), "A")
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testInstallerRejectsInvalidBundlePathsExecutablesAndSymlinkDestination() throws {
        try makeApplication("Fixture.app")
        try workspace.mkdir("Applications")
        try workspace.symlink("redirect", to: workspace.path("Applications"))
        try workspace.createTar("fixture.tar", entries: ["Fixture.app"])
        let installer = ApplicationInstaller()
        for path in ["../Fixture.app", "/Fixture.app", "Fixture.app/", "./Fixture.app", "Fixture.app/../Fixture.app", "missing.app"] {
            XCTAssertThrowsError(try installer.install(archive: workspace.url("fixture.tar"), applicationPath: path,
                                                       destinationDirectory: workspace.url("Applications")), path)
        }
        XCTAssertThrowsError(try installer.install(archive: workspace.url("fixture.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("redirect")))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: workspace.path("Fixture.app/Contents/MacOS/Fixture"))
        try workspace.createTar("not-executable.tar", entries: ["Fixture.app"])
        XCTAssertThrowsError(try installer.install(archive: workspace.url("not-executable.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications")))
        try fm.setAttributes([.posixPermissions: 0o751], ofItemAtPath: workspace.path("Fixture.app/Contents/MacOS/Fixture"))
        try fm.moveItem(at: workspace.url("Fixture.app/Contents/MacOS/Fixture"), to: workspace.url("Fixture.app/Contents/MacOS/Real"))
        try workspace.symlink("Fixture.app/Contents/MacOS/Fixture", to: "Real")
        try workspace.createTar("symlink-executable.tar", entries: ["Fixture.app"])
        XCTAssertThrowsError(try installer.install(archive: workspace.url("symlink-executable.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications")))
        let wrongType: [String: Any] = ["CFBundlePackageType": "FMWK", "CFBundleExecutable": "Real"]
        try PropertyListSerialization.data(fromPropertyList: wrongType, format: .xml, options: 0)
            .write(to: workspace.url("Fixture.app/Contents/Info.plist"))
        try workspace.createTar("wrong-type.tar", entries: ["Fixture.app"])
        XCTAssertThrowsError(try installer.install(archive: workspace.url("wrong-type.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications")))
        try fm.removeItem(at: workspace.url("Fixture.app/Contents/Info.plist"))
        try workspace.createTar("no-info.tar", entries: ["Fixture.app"])
        XCTAssertThrowsError(try installer.install(archive: workspace.url("no-info.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications")))
        XCTAssertEqual(workspace.entries("Applications"), [])
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testInstallerRejectsUnrelatedAbsoluteLinkAndLinksOutsideSelectedPackage() throws {
        try makeApplication("Fixture.app")
        try workspace.mkdir("Applications")
        try workspace.symlink("应用程序", to: "/Applications")
        try workspace.createTar("malicious.tar", entries: ["Fixture.app", "应用程序"])
        let installer = ApplicationInstaller()
        XCTAssertThrowsError(try installer.install(archive: workspace.url("malicious.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications"))) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .unsafePath)
        }
        try workspace.write("outside.txt", "outside")
        try workspace.symlink("Fixture.app/Contents/Resources/outside", to: "../../../outside.txt")
        try workspace.createTar("outside-package.tar", entries: ["Fixture.app", "outside.txt"])
        XCTAssertThrowsError(try installer.install(archive: workspace.url("outside-package.tar"), applicationPath: "Fixture.app",
                                                   destinationDirectory: workspace.url("Applications")))
        XCTAssertEqual(workspace.entries("Applications"), [])
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testDiskImageShortcutAndFullApplicationCopy() throws {
        try makeApplication("disc/Fixture.app", signed: true)
        try workspace.symlink("disc/Applications", to: "/Applications")
        try workspace.write("disc/.background/image.png", "background")
        try workspace.write("disc/mnt/payload", "legitimate mnt directory")
        let create = try TestTools.run("/usr/bin/hdiutil", ["create", "-quiet", "-format", "UDZO", "-volname", "PackageFixture",
                                                            "-srcfolder", workspace.path("disc"), workspace.path("fixture.dmg")])
        XCTAssertEqual(create.status, 0, create.stderr)
        let listing = runOrzip(["list", workspace.path("fixture.dmg")])
        XCTAssertEqual(listing.code, 0, listing.stderr)
        XCTAssertFalse(tsvRows(listing.stdout).contains { $0.first == "Applications" })
        let extract = runOrzip(["extract", workspace.path("fixture.dmg"), "-o", workspace.path("out"), "--strip-aux"])
        XCTAssertEqual(extract.code, 0, extract.stderr)
        XCTAssertFalse(workspace.exists("out/Applications"))
        XCTAssertFalse(workspace.exists("out/.background"))
        XCTAssertEqual(workspace.contents("out/mnt/payload"), "legitimate mnt directory")
        try assertIntact(workspace.url("out/Fixture.app"))
        try verifySignature(workspace.url("out/Fixture.app"))
        try workspace.mkdir("Applications")
        let installed = try ApplicationInstaller().install(archive: workspace.url("fixture.dmg"), applicationPath: "Fixture.app",
                                                           destinationDirectory: workspace.url("Applications"))
        try assertIntact(installed)
        try verifySignature(installed)
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testDMGOmitsLocalizedRootShortcutsAndRejectsOtherEscapingLinks() throws {
        try makeApplication("disc/Fixture.app", signed: true)
        try workspace.symlink("disc/应用程序", to: "/Applications")
        try workspace.symlink("disc/アプリケーション", to: "/Applications")
        try workspace.write("disc/.background.png", "image data")
        try workspace.mkdir("disc/folder")
        try workspace.mkdir("Applications")
        var imageTrailer = Data("koly".utf8)
        imageTrailer.append(Data(count: 512 - imageTrailer.count))
        try workspace.writeData("fixture.dmg", imageTrailer)

        // Model a mounted volume without requiring Disk Arbitration in this regression test.
        let runner = FakeProcessRunner { call in
            guard call.arguments.first == "attach",
                  let mountOption = call.arguments.firstIndex(of: "-mountpoint") else {
                return ProcessResult(status: 0)
            }
            let mount = URL(fileURLWithPath: call.arguments[mountOption + 1], isDirectory: true)
            do {
                let items = try self.fm.contentsOfDirectory(at: self.workspace.url("disc"), includingPropertiesForKeys: nil)
                for item in items {
                    try self.fm.copyItem(at: item, to: mount.appendingPathComponent(item.lastPathComponent))
                }
                return ProcessResult(status: 0)
            } catch {
                XCTFail("Could not prepare simulated mount: \(error)")
                return ProcessResult(status: 1)
            }
        }
        let dependencies = EngineDependencies(runner: runner)
        let installer = ApplicationInstaller(dependencies: dependencies)
        let installed = try installer.install(archive: workspace.url("fixture.dmg"), applicationPath: "Fixture.app",
                                              destinationDirectory: workspace.url("Applications"))
        try assertIntact(installed)
        try verifySignature(installed)
        XCTAssertEqual(workspace.entries("Applications"), ["Fixture.app"])

        let reporter = Reporter(stdout: StringOutput(), stderr: StringOutput())
        let pipeline = ExtractionPipeline(dependencies: dependencies, reporter: reporter)
        XCTAssertEqual(try pipeline.run(archivePath: workspace.path("fixture.dmg"), destinationPath: workspace.path("out"),
                                        options: ExtractionOptions(stripAuxiliary: true)), .ok)
        XCTAssertFalse(workspace.isSymlink("out/应用程序"))
        XCTAssertFalse(workspace.isSymlink("out/アプリケーション"))
        XCTAssertFalse(workspace.exists("out/.background.png"))
        try verifySignature(workspace.url("out/Fixture.app"))
        XCTAssertEqual(try pipeline.run(archivePath: workspace.path("fixture.dmg"), destinationPath: workspace.path("raw"),
                                        options: ExtractionOptions()), .ok)
        XCTAssertEqual(workspace.contents("raw/.background.png"), "image data")

        try workspace.mkdir("rejected")
        try fm.removeItem(at: workspace.url("disc/应用程序"))
        let unsafeLinks = [("folder/应用程序", "/Applications"), ("other", "/tmp"), ("应用程序", "/Applications/Other.app")]
        for (path, target) in unsafeLinks {
            try workspace.symlink("disc/" + path, to: target)
            XCTAssertThrowsError(try installer.install(archive: workspace.url("fixture.dmg"), applicationPath: "Fixture.app",
                                                       destinationDirectory: workspace.url("rejected"))) { error in
                XCTAssertEqual((error as? OrzipError)?.code, .unsafePath, path)
            }
            XCTAssertThrowsError(try pipeline.run(archivePath: workspace.path("fixture.dmg"),
                                                  destinationPath: workspace.path("unsafe-out"), options: ExtractionOptions())) { error in
                XCTAssertEqual((error as? OrzipError)?.code, .unsafePath, path)
            }
            try fm.removeItem(at: workspace.url("disc/" + path))
        }
        XCTAssertEqual(workspace.entries("rejected"), [])
        XCTAssertFalse(workspace.exists("unsafe-out"))
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }

    func testDiskImageDoesNotExemptOtherAbsoluteLinks() throws {
        try workspace.write("disc/payload", "payload")
        try workspace.symlink("disc/Applications", to: "/tmp")
        try workspace.mkdir("disc/folder")
        try workspace.symlink("disc/folder/Applications", to: "/Applications")
        let create = try TestTools.run("/usr/bin/hdiutil", ["create", "-quiet", "-format", "UDZO", "-volname", "UnsafeFixture",
                                                            "-srcfolder", workspace.path("disc"), workspace.path("unsafe.dmg")])
        XCTAssertEqual(create.status, 0, create.stderr)
        let extract = runOrzip(["extract", workspace.path("unsafe.dmg"), "-o", workspace.path("out")])
        XCTAssertEqual(extract.code, ExitCode.unsafePath.rawValue, extract.stderr)
        XCTAssertFalse(workspace.exists("out"))
        XCTAssertEqual(workspace.orzipArtifacts(), [])
    }
}
