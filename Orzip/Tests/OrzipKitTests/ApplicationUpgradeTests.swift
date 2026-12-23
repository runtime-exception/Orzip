import Foundation
import XCTest
@testable import OrzipKit

final class ApplicationUpgradeTests: XCTestCase {
    private var workspace: TestWorkspace!
    override func setUpWithError() throws { workspace = try TestWorkspace() }
    override func tearDownWithError() throws { workspace = nil }

    private func application(_ path: String, version: String, build: String, marker: String) throws {
        try workspace.mkdir(path + "/Contents/MacOS")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: workspace.url(path + "/Contents/MacOS/Fixture"))
        let info = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture", "CFBundleIdentifier": "test.orzip.upgrade",
                    "CFBundleShortVersionString": version, "CFBundleVersion": build]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: workspace.url(path + "/Contents/Info.plist"))
        try workspace.write(path + "/Contents/marker.txt", marker)
    }

    private func archive() throws -> URL {
        try application("source/Fixture.app", version: "2.0", build: "20", marker: "new")
        let archive = workspace.url("fixture.tar")
        let result = try TestTools.run("/usr/bin/tar", ["-cf", archive.path, "-C", workspace.path("source"), "."])
        XCTAssertEqual(result.status, 0, result.stderr)
        return archive
    }

    func testNumericVersionsBuildNumbersAndUnknownMetadata() {
        let cases: [(String?, String?, String?, String?, ComparisonResult?)] = [
            ("1.10", "1", "1.9", "99", .orderedDescending),
            ("1.2", "5", "1.2.0", "5", .orderedSame),
            ("1.2.0", "10", "1.2", "9", .orderedDescending),
            ("1.0", "999", "2.0", "1", .orderedAscending),
            (nil, "1", "1.0", "1", nil),
            ("2.0-beta", "1", "2.0", "1", nil),
            ("1.0", nil, "1.0", nil, .orderedSame),
            ("1.0", nil, "1.0", "2", nil),
        ]
        for (incoming, build, installed, oldBuild, expected) in cases {
            XCTAssertEqual(ApplicationVersion(version: incoming, build: build).comparison(to: ApplicationVersion(version: installed, build: oldBuild)), expected)
        }
    }

    func testConfirmedUpgradeDowngradeAndReinstallReplaceWholePackage() throws {
        let archive = try archive()
        try workspace.write("user-data/keep.txt", "personal data")
        for (index, version, relation) in [(0, "1.0", ComparisonResult.orderedDescending), (1, "3.0", .orderedAscending), (2, "2.0", .orderedSame)] {
            let directory = "destination\(index)"
            try application(directory + "/Fixture.app", version: version, build: "20", marker: "old")
            try workspace.write(directory + "/Fixture.app/obsolete.txt", "remove with old bundle")
            var prompts = 0
            try ApplicationInstaller().install(archive: archive, applicationPath: "Fixture.app", destinationDirectory: workspace.url(directory), confirmReplacement: { replacement in
                prompts += 1
                XCTAssertEqual(replacement.installedVersion.version, version)
                XCTAssertEqual(replacement.incomingVersion.version, "2.0")
                XCTAssertEqual(replacement.incomingVersion.comparison(to: replacement.installedVersion), relation)
                XCTAssertEqual(self.workspace.contents(directory + "/Fixture.app/Contents/marker.txt"), "old")
                return true
            })
            XCTAssertEqual(prompts, 1)
            XCTAssertEqual(workspace.contents(directory + "/Fixture.app/Contents/marker.txt"), "new")
            XCTAssertFalse(workspace.exists(directory + "/Fixture.app/obsolete.txt"))
        }
        XCTAssertEqual(workspace.contents("user-data/keep.txt"), "personal data")
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }

    func testCancellationWhileVerifyingOrCopyingNeverReplacesTheInstalledApp() throws {
        let archive = try archive()
        try application("destination/Fixture.app", version: "1.0", build: "1", marker: "old")
        for duringCopy in [false, true] {
            let control = ArchiveOperationControl()
            let installer = ApplicationInstaller(dependencies: EngineDependencies(operation: control))
            var phases: [ApplicationInstaller.Phase] = []
            var confirmed = false
            XCTAssertThrowsError(try installer.install(
                archive: archive, applicationPath: "Fixture.app", destinationDirectory: workspace.url("destination"),
                phaseChanged: { phase in
                    phases.append(phase)
                    if phase == .verifying && !duringCopy { XCTAssertTrue(control.cancel()) }
                }, confirmReplacement: { _ in
                    confirmed = true
                    return true
                }, copyProgress: { progress in
                    if duringCopy && progress.copiedBytes == 0 { XCTAssertTrue(control.cancel()) }
                })) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(phases, duringCopy ? [.verifying, .installing] : [.verifying])
            XCTAssertEqual(confirmed, duringCopy)
            XCTAssertEqual(workspace.contents("destination/Fixture.app/Contents/marker.txt"), "old")
            XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
        }
    }

    func testDecliningReplacementPreservesBothApplicationsAndCleansStaging() throws {
        let archive = try archive()
        let before = try Data(contentsOf: archive)
        try application("destination/Fixture.app", version: "1.0", build: "1", marker: "old")
        XCTAssertThrowsError(try ApplicationInstaller().install(archive: archive, applicationPath: "Fixture.app", destinationDirectory: workspace.url("destination"), confirmReplacement: { _ in false })) { error in
            XCTAssertTrue(error is ApplicationInstallationCancelled)
        }
        XCTAssertEqual(workspace.contents("destination/Fixture.app/Contents/marker.txt"), "old")
        XCTAssertEqual(try Data(contentsOf: archive), before)
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }

    func testTargetChangedDuringConfirmationIsNotOverwritten() throws {
        let archive = try archive()
        try application("destination/Fixture.app", version: "1.0", build: "1", marker: "old")
        XCTAssertThrowsError(try ApplicationInstaller().install(archive: archive, applicationPath: "Fixture.app", destinationDirectory: workspace.url("destination"), confirmReplacement: { _ in
            try! FileManager.default.moveItem(at: self.workspace.url("destination/Fixture.app"), to: self.workspace.url("destination/Previous.app"))
            try! self.application("destination/Fixture.app", version: "4.0", build: "40", marker: "another installer")
            return true
        }))
        XCTAssertEqual(workspace.contents("destination/Fixture.app/Contents/marker.txt"), "another installer")
        XCTAssertTrue(workspace.orzipArtifacts().isEmpty)
    }
}
