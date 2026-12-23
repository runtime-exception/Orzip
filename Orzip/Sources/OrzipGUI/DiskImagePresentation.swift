import AppKit
import ImageIO
import OrzipKit

enum DiskImagePresentation {
    static func background(in mount: URL, rootNames: [String]) -> NSImage? {
        let fm = FileManager.default
        var candidates = rootNames.sorted().filter(AuxiliaryFilter.isDiskImageBackgroundFile)
            .map { mount.appendingPathComponent($0) }
        let directory = mount.appendingPathComponent(".background", isDirectory: true)
        if (try? fm.attributesOfItem(atPath: directory.path)[.type]) as? FileAttributeType == .typeDirectory,
           let names = try? fm.contentsOfDirectory(atPath: directory.path) {
            candidates += names.sorted().filter { ["png", "jpg", "jpeg"].contains(($0 as NSString).pathExtension.lowercased()) }
                .map { directory.appendingPathComponent($0) }
        }
        for file in candidates {
            guard let attributes = try? fm.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber, bytes.intValue <= 20_000_000,
                  let data = try? Data(contentsOf: file),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2400,
                  ] as CFDictionary) else { continue }
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        return nil
    }
}
