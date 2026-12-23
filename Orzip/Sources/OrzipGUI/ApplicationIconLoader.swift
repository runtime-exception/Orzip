import AppKit

enum ApplicationIconLoader {
    static func displayName(application: URL) -> String? {
        let contents = application.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        let info = resourceDictionary(contents.appendingPathComponent("Info.plist"), within: application)
        let languages = (try? FileManager.default.contentsOfDirectory(atPath: resources.path))?.compactMap { name in
            name.hasSuffix(".lproj") ? String(name.dropLast(".lproj".count)) : nil
        } ?? []
        let preferred = Bundle.preferredLocalizations(from: languages)
        let development = (info?["CFBundleDevelopmentRegion"] as? String).map { [$0] } ?? []
        for language in preferred + development where languages.contains(language) {
            let strings = resources.appendingPathComponent(language + ".lproj/InfoPlist.strings")
            if let name = displayName(in: resourceDictionary(strings, within: application)) { return name }
        }
        return displayName(in: info)
    }

    /// Read the declared resource directly. Workspace icons may be placeholders for unregistered
    /// apps, and file-backed image representations must not outlive an unmounted volume.
    static func load(application: URL) -> NSImage? {
        let contents = application.appendingPathComponent("Contents")
        guard let info = resourceDictionary(contents.appendingPathComponent("Info.plist"), within: application) else { return nil }
        var names = [String]()
        if let name = info["CFBundleIconFile"] as? String { names.append(name) }
        names += info["CFBundleIconFiles"] as? [String] ?? []
        let resources = contents.appendingPathComponent("Resources")
        // A few bundles omit CFBundleIconFile but ship one conventional icon resource.
        if names.isEmpty,
           let files = try? FileManager.default.contentsOfDirectory(atPath: resources.path) {
            let icons = files.filter { $0.lowercased().hasSuffix(".icns") }
            if icons.count == 1 { names = icons }
        }
        for name in names where !name.isEmpty && name == URL(fileURLWithPath: name).lastPathComponent {
            let candidates = (name as NSString).pathExtension.isEmpty ? [name + ".icns", name] : [name]
            for candidate in candidates {
                guard let data = resourceData(resources.appendingPathComponent(candidate), within: application),
                      let image = NSImage(data: data),
                      let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                return NSImage(cgImage: raster, size: NSSize(width: raster.width, height: raster.height))
            }
        }
        return nil
    }

    private static func displayName(in info: [String: Any]?) -> String? {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = info?[key] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        }
        return nil
    }

    private static func resourceDictionary(_ url: URL, within application: URL) -> [String: Any]? {
        guard let data = resourceData(url, within: application) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func resourceData(_ url: URL, within application: URL) -> Data? {
        let resolved = url.resolvingSymlinksInPath()
        let root = application.resolvingSymlinksInPath().path + "/"
        guard resolved.path.hasPrefix(root),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 20_000_000 else { return nil }
        return try? Data(contentsOf: resolved)
    }
}
