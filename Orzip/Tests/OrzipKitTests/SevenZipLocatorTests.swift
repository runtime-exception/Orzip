import Foundation
import XCTest
@testable import OrzipKit

final class SevenZipLocatorTests: XCTestCase {
    private var workspace: TestWorkspace!
    override func setUpWithError() throws { workspace = try TestWorkspace() }
    override func tearDownWithError() throws { workspace = nil }

    private func executable(_ path: String) throws -> URL {
        try workspace.write(path, "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path(path))
        return workspace.url(path)
    }

    func testBundledEngineWorksWithFinderPathAndWinsOverPath() throws {
        let bundled = try executable("app/7zz")
        _ = try executable("bin/7zz")
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: nil, environment: ["PATH": "/usr/bin:/bin"], bundledCandidates: [bundled], fallbackDirectories: []), .found(bundled))
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: nil, environment: ["PATH": workspace.path("bin")], bundledCandidates: [bundled], fallbackDirectories: []), .found(bundled))
    }

    func testExplicitOverridesStillWinAndInvalidOverrideIsNotHidden() throws {
        let bundled = try executable("app/7zz"), configured = try executable("configured/7zz"), cli = try executable("cli/7zz")
        let environment = ["ORZIP_7ZZ": configured.path, "PATH": "/usr/bin:/bin"]
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: nil, environment: environment, bundledCandidates: [bundled], fallbackDirectories: []), .found(configured))
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: cli.path, environment: environment, bundledCandidates: [bundled], fallbackDirectories: []), .found(cli))
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: "/missing/7zz", environment: environment, bundledCandidates: [bundled], fallbackDirectories: []), .invalidOverride("/missing/7zz"))
    }

    func testCommonInstallationDirectoryIsFoundWithoutShellPath() throws {
        let fallback = try executable("homebrew/bin/7zz")
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: nil, environment: ["PATH": "/usr/bin:/bin"], bundledCandidates: [], fallbackDirectories: [fallback.deletingLastPathComponent()]), .found(fallback))
    }

    func testUnusableBundledCandidateDoesNotPreventFallback() throws {
        try workspace.mkdir("app/7zz")
        let fallback = try executable("bin/7zz")
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: nil, environment: ["PATH": workspace.path("bin")], bundledCandidates: [workspace.url("app/7zz")], fallbackDirectories: []), .found(fallback))
        try workspace.write("not-executable", "not a tool")
        XCTAssertEqual(SevenZipLocator.resolve(cliOverride: nil, environment: ["PATH": "/nonexistent"], bundledCandidates: [workspace.url("not-executable")], fallbackDirectories: []), .notConfigured)
    }
}
