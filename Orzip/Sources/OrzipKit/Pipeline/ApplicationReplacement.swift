import Darwin
import Foundation

public struct ApplicationVersion: Equatable, Sendable {
    public let version: String?
    public let build: String?

    public init(version: String?, build: String?) {
        self.version = Self.nonempty(version)
        self.build = Self.nonempty(build)
    }

    init(info: Data?) {
        let dictionary = info.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        self.init(version: dictionary?["CFBundleShortVersionString"] as? String,
                  build: dictionary?["CFBundleVersion"] as? String)
    }

    public var displayText: String {
        let name = version ?? "版本未知"
        return build.map { "\(name)（构建号 \($0)）" } ?? name
    }

    public func comparison(to installed: ApplicationVersion) -> ComparisonResult? {
        guard let version, let old = installed.version,
              let comparison = Self.compareNumbers(version, old) else { return nil }
        if comparison != .orderedSame { return comparison }
        switch (build, installed.build) {
        case (nil, nil): return .orderedSame
        case (let new?, let old?): return Self.compareNumbers(new, old)
        default: return nil
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func compareNumbers(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        let left = lhs.components(separatedBy: "."), right = rhs.components(separatedBy: ".")
        guard (left + right).allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : "0"
            let b = index < right.count ? right[index] : "0"
            let result = a.compare(b, options: .numeric)
            if result != .orderedSame { return result }
        }
        return .orderedSame
    }
}

public struct ApplicationReplacement: Sendable {
    public let target: URL
    public let installedVersion: ApplicationVersion
    public let incomingVersion: ApplicationVersion
    public let installedBundleIdentifier: String?
    public let incomingBundleIdentifier: String?

    init(target: URL, installedInfo: Data?, incomingInfo: Data?) {
        self.target = target
        installedVersion = ApplicationVersion(info: installedInfo)
        incomingVersion = ApplicationVersion(info: incomingInfo)
        func identifier(_ info: Data?) -> String? {
            guard let info, let dictionary = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any] else { return nil }
            return dictionary["CFBundleIdentifier"] as? String
        }
        installedBundleIdentifier = identifier(installedInfo)
        incomingBundleIdentifier = identifier(incomingInfo)
    }
}

public enum ApplicationInstallationCancelled: Error { case cancelled }

/// Recheck the exact destination and its displayed version after confirmation and
/// after copying the incoming package, immediately before the backup/rename step.
struct ApplicationTargetSnapshot: Equatable {
    let device: Int32
    let inode: UInt64
    let modified: Int
    let modifiedNanos: Int
    let changed: Int
    let changedNanos: Int
    let info: Data?

    init(_ target: URL) throws {
        var value = stat()
        guard lstat(target.path, &value) == 0, value.st_mode & S_IFMT == S_IFDIR else {
            throw OrzipError(.ioError, subject: target.lastPathComponent, message: "目标位置不是普通应用文件夹，无法替换。")
        }
        device = value.st_dev; inode = value.st_ino
        modified = value.st_mtimespec.tv_sec; modifiedNanos = value.st_mtimespec.tv_nsec
        changed = value.st_ctimespec.tv_sec; changedNanos = value.st_ctimespec.tv_nsec
        info = try? Data(contentsOf: target.appendingPathComponent("Contents/Info.plist"))
    }

    func validate(_ target: URL) throws {
        guard self == (try ApplicationTargetSnapshot(target)) else {
            throw OrzipError(.ioError, subject: target.lastPathComponent, message: "目标应用在确认期间发生变化，已停止替换。请重新安装并确认版本。")
        }
    }
}
