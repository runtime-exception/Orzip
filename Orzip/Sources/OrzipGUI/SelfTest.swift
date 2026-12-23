import Foundation
import OrzipKit
import AppKit

/// Headless smoke test for the packaged app (`Orzip.app/Contents/MacOS/Orzip --self-test`).
/// Exercises the bundled binary + OrzipKit: create ZIP -> detect -> list -> extract -> verify.
enum SelfTest {
    static func runAndExit() -> Never {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("orzip-gui-selftest-\(UUID().uuidString)", isDirectory: true)
        do {
            try verifyBrowserProjection()
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: root) }

            let source = root.appendingPathComponent("hello.txt")
            try "hello from OrzipGUI self-test".write(to: source, atomically: true, encoding: .utf8)

            let archive = root.appendingPathComponent("selftest.zip")
            let stdout = BufferOutput()
            let stderr = BufferOutput()
            let dependencies = EngineDependencies(runner: ProcessRunner(),
                                                  environment: ProcessInfo.processInfo.environment)
            let reporter = Reporter(stdout: stdout, stderr: stderr)

            let createCode = try CreationPipeline(dependencies: dependencies, reporter: reporter).run(
                outputPath: archive.path,
                inputs: [source.path],
                options: CreateOptions(level: 6)
            )
            guard createCode == .ok, fileManager.fileExists(atPath: archive.path) else {
                throw OrzipError(.internalError, subject: "self-test", message: "create failed (\(createCode.rawValue))")
            }

            let detection = try FormatDetector.detect(archiveURL: archive, subject: archive.path)
            let provider = EngineProvider(dependencies: dependencies)
            try provider.preflight(for: detection)
            let engine = try provider.makeEngine(for: detection, archive: archive)
            var entries: [ArchiveEntry] = []
            try engine.listEntries(archive: archive, password: nil) { entries.append($0) }
            guard entries.contains(where: { $0.basename == "hello.txt" }) else {
                throw OrzipError(.internalError, subject: "self-test", message: "list did not return hello.txt")
            }

            let destination = root.appendingPathComponent("out", isDirectory: true)
            let extractCode = try ExtractionPipeline(dependencies: dependencies, reporter: reporter).run(
                archivePath: archive.path,
                destinationPath: destination.path,
                options: ExtractionOptions(conflict: .rename, stripAuxiliary: true, password: nil)
            )
            guard extractCode == .ok else {
                throw OrzipError(.internalError, subject: "self-test", message: "extract failed (\(extractCode.rawValue))")
            }
            let extracted = try String(contentsOf: destination.appendingPathComponent("hello.txt"), encoding: .utf8)
            guard extracted == "hello from OrzipGUI self-test" else {
                throw OrzipError(.internalError, subject: "self-test", message: "extracted content mismatch")
            }

            print("SELF-TEST OK: package-aware browser + create/list/extract via OrzipKit")
            exit(0)
        } catch {
            FileHandle.standardError.write("SELF-TEST FAILED: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
    private static func verifyBrowserProjection() throws {
        let manifest = [
            ArchiveEntry(path: "移动办公.app/Contents/Info.plist"),
            ArchiveEntry(path: "移动办公.app/Contents/Frameworks/A.framework/Versions/A/lib"),
            ArchiveEntry(path: ".DS_Store"),
            ArchiveEntry(path: ".background/a.png"),
            ArchiveEntry(path: "Documents/readme.txt"),
        ]
        let root = BrowserProjection.items(manifest)
        guard root.count == 2,
              root.contains(where: { $0.basename == "移动办公.app" && BrowserProjection.isApplication($0) }),
              !root.contains(where: { $0.path.contains("Contents") }),
              BrowserProjection.items(manifest, directory: "Documents").map(\.basename) == ["readme.txt"],
              BrowserProjection.items(manifest, query: "Info.plist").isEmpty,
              BrowserProjection.applications(manifest).count == 1 else {
            throw OrzipError(.internalError, subject: "browser", message: "package projection regression")
        }
    }

    /// Validate a real signed installer image without installing into the user's Applications.
    static func verifyInstallerImage(_ path: String) -> Never {
        let fm = FileManager.default
        let destination = fm.temporaryDirectory.appendingPathComponent("orzip-install-check-" + UUID().uuidString)
        do {
            try verifyBrowserProjection()
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: destination) }
            let archive = URL(fileURLWithPath: path)
            let detection = try FormatDetector.detect(archiveURL: archive)
            let provider = EngineProvider(dependencies: EngineDependencies(runner: ProcessRunner()))
            try provider.preflight(for: detection)
            let engine = try provider.makeEngine(for: detection, archive: archive)
            var manifest: [ArchiveEntry] = []
            var icons: [String: NSImage] = [:]
            if let disk = engine as? DiskImageEngine {
                try disk.listEntries(archive: archive, password: nil, onMounted: { mount in
                    for name in (try? fm.contentsOfDirectory(atPath: mount.path)) ?? [] where name.hasSuffix(".app") {
                        icons[name] = ApplicationIconLoader.load(application: mount.appendingPathComponent(name))
                    }
                }, emit: { manifest.append($0) })
            } else {
                try engine.listEntries(archive: archive, password: nil) { manifest.append($0) }
            }
            for (name, icon) in icons {
                guard let raster = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    throw OrzipError(.internalError, subject: name, message: "icon unavailable after volume detach")
                }
                print("ICON_AFTER_DETACH: \(name) \(raster.width)x\(raster.height)")
            }
            let visible = BrowserProjection.items(manifest)
            print("FULL_MANIFEST_ENTRIES=\(manifest.count)")
            print("VISIBLE_ROOT_ITEMS=\(visible.count)")
            for item in visible { print("ROOT: " + item.normalizedPath) }
            guard let app = BrowserProjection.applications(manifest).first else {
                throw OrzipError(.internalError, subject: "installer", message: "no .app found")
            }
            let installed = try ApplicationInstaller().install(archive: archive,
                applicationPath: app.normalizedPath, destinationDirectory: destination)
            let signature = try ProcessRunner().run(executable: URL(fileURLWithPath: "/usr/bin/codesign"),
                arguments: ["--verify", "--deep", "--strict", installed.path])
            guard signature.status == 0 else {
                throw OrzipError(.internalError, subject: app.basename, message: signature.stderrText)
            }
            print("INSTALLER-CHECK OK: complete .app installed in isolated temporary directory; code signature verified")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("INSTALLER-CHECK FAILED: \(error)\n".utf8))
            exit(1)
        }
    }

}
