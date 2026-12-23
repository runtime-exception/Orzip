import Foundation
import XCTest
@testable import OrzipKit

final class FormatDetectorTests: XCTestCase {
    private var workspace: TestWorkspace!

    override func setUpWithError() throws {
        workspace = try TestWorkspace()
    }

    override func tearDownWithError() throws {
        workspace = nil
    }

    private func assertDetected(_ name: String,
                                _ data: Data,
                                format: ArchiveFormat,
                                compression: StreamCompression? = nil,
                                mismatch: Bool = false,
                                file: StaticString = #filePath,
                                line: UInt = #line) throws {
        try workspace.writeData(name, data)
        let detection = try FormatDetector.detect(archivePath: workspace.path(name))
        XCTAssertEqual(detection.format, format, file: file, line: line)
        XCTAssertEqual(detection.compression, compression, file: file, line: line)
        XCTAssertEqual(detection.extensionMismatch, mismatch, file: file, line: line)
        XCTAssertTrue(detection.detectedByMagic, file: file, line: line)
    }

    func testZipMagic() throws {
        try assertDetected("weird.dat", Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00]), format: .zip)
        try assertDetected("empty.dat", Data([0x50, 0x4B, 0x05, 0x06, 0x00, 0x00]), format: .zip)
    }

    func testSevenZipAndRarMagic() throws {
        try assertDetected("a.bin", Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 0]), format: .sevenZip)
        try assertDetected("a.bin", Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00, 0x00]), format: .rar)
        try assertDetected("a.bin", Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]), format: .rar)
    }

    func testTarMagicAt257() throws {
        var data = Data(repeating: 0, count: 512)
        data.replaceSubrange(257..<262, with: Array("ustar".utf8))
        try assertDetected("payload.dat", data, format: .tar)
    }

    func testStreamMagic() throws {
        try assertDetected("x.bin", Data([0x1F, 0x8B, 0x08, 0x00]), format: .gzip)
        try assertDetected("x.bin", Data([0x42, 0x5A, 0x68, 0x39]), format: .bzip2)
        try assertDetected("x.bin", Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]), format: .xz)
    }

    func testDmgAndIsoMagic() throws {
        var dmg = Data(repeating: 0xAB, count: 1024)
        dmg.replaceSubrange(512..<516, with: Array("koly".utf8))
        try assertDetected("disc.bin", dmg, format: .dmg)

        var iso = Data(repeating: 0, count: 0x8001 + 5)
        iso.replaceSubrange(0x8001..<0x8006, with: Array("CD001".utf8))
        try assertDetected("disc.bin", iso, format: .iso)
    }

    func testDmgContainerWinsOverCompressedPayloadSignature() throws {
        for prefix in [Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]), Data([0x1F, 0x8B]), Data([0x42, 0x5A, 0x68])] {
            var image = Data(repeating: 0, count: 1024)
            image.replaceSubrange(0..<prefix.count, with: prefix)
            image.replaceSubrange(512..<516, with: Array("koly".utf8))
            try assertDetected("installer.dmg", image, format: .dmg)
            try assertDetected("installer.bin", image, format: .dmg)
            try assertDetected("installer.xz", image, format: .dmg, mismatch: true)
        }
    }

    func testXzWithoutDmgTrailerIsStillAStreamEvenWhenNamedDmg() throws {
        var stream = Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00])
        stream.append(Data(repeating: 0, count: 1018))
        try assertDetected("misnamed.dmg", stream, format: .xz, mismatch: true)
    }

    func testTarGzDetectionByExtension() throws {
        var data = Data([0x1F, 0x8B, 0x08, 0x00])
        data.append(Data(repeating: 0, count: 20))
        try assertDetected("backup.tar.gz", data, format: .tar, compression: .gzip)
        try assertDetected("backup.tgz", data, format: .tar, compression: .gzip)
    }

    func testTarBz2AndTarXzDetection() throws {
        var bz2 = Data([0x42, 0x5A, 0x68, 0x39])
        bz2.append(Data(repeating: 0, count: 20))
        try assertDetected("backup.tar.bz2", bz2, format: .tar, compression: .bzip2)
        var xz = Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00])
        xz.append(Data(repeating: 0, count: 20))
        try assertDetected("backup.tar.xz", xz, format: .tar, compression: .xz)
    }

    func testExtensionMismatchMagicWins() throws {
        var tarData = Data(repeating: 0, count: 512)
        tarData.replaceSubrange(257..<262, with: Array("ustar".utf8))
        try assertDetected("fake.zip", tarData, format: .tar, mismatch: true)
    }

    func testSingleStreamExtension() throws {
        let gz = Data([0x1F, 0x8B, 0x08, 0x00])
        try assertDetected("notes.txt.gz", gz, format: .gzip)
        let bz2 = Data([0x42, 0x5A, 0x68, 0x39])
        try assertDetected("notes.txt.bz2", bz2, format: .bzip2)
    }

    func testExtensionFallbackWhenMagicUnknown() throws {
        try workspace.writeData("legacy.zip", Data("not a real zip".utf8))
        let detection = try FormatDetector.detect(archivePath: workspace.path("legacy.zip"))
        XCTAssertEqual(detection.format, .zip)
        XCTAssertFalse(detection.detectedByMagic)
        XCTAssertFalse(detection.extensionMismatch)
    }

    func testUnsupportedGarbage() throws {
        try workspace.writeData("x.bin", Data("garbage".utf8))
        XCTAssertThrowsError(try FormatDetector.detect(archivePath: workspace.path("x.bin"))) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .unsupportedFormat)
        }
    }

    func testMissingArchiveIsIOError() {
        XCTAssertThrowsError(try FormatDetector.detect(archivePath: workspace.path("missing.zip"))) { error in
            XCTAssertEqual((error as? OrzipError)?.code, .ioError)
        }
    }

    func testExtensionClassifier() {
        XCTAssertEqual(FormatDetector.classifyExtension("a.TAR.GZ")?.format, .tar)
        XCTAssertEqual(FormatDetector.classifyExtension("a.TAR.GZ")?.compression, .gzip)
        XCTAssertEqual(FormatDetector.classifyExtension("a.tgz")?.compression, .gzip)
        XCTAssertEqual(FormatDetector.classifyExtension("a.tar.bz2")?.compression, .bzip2)
        XCTAssertEqual(FormatDetector.classifyExtension("a.tar.xz")?.compression, .xz)
        XCTAssertEqual(FormatDetector.classifyExtension("a.zip")?.format, .zip)
        XCTAssertEqual(FormatDetector.classifyExtension("a.dmg")?.format, .dmg)
        XCTAssertEqual(FormatDetector.classifyExtension("a.iso")?.format, .iso)
        XCTAssertNil(FormatDetector.classifyExtension("a.unknown"))
    }
}
