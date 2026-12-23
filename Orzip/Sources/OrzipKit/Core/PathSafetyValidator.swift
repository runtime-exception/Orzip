import Darwin
import Foundation

/// A security violation detected while validating an archive before/after extraction.
public enum SafetyViolation: Equatable, Sendable, CustomStringConvertible {
    case emptyName
    case containsNUL
    case absolutePath(String)
    case parentTraversal(String)
    case symlinkEscape(path: String, target: String)
    case hardlinkEscape(String)
    case specialFile(String)

    /// The offending archive entry name (for diagnostics).
    public var entryName: String {
        switch self {
        case .emptyName: return "<empty>"
        case .containsNUL: return "<name containing NUL>"
        case .absolutePath(let name): return name
        case .parentTraversal(let name): return name
        case .symlinkEscape(let path, _): return path
        case .hardlinkEscape(let path): return path
        case .specialFile(let path): return path
        }
    }

    public var reason: String {
        switch self {
        case .emptyName: return "empty entry name"
        case .containsNUL: return "entry name contains a NUL byte"
        case .absolutePath: return "absolute path"
        case .parentTraversal: return "parent directory traversal (..)"
        case .symlinkEscape(_, let target): return "symbolic link escapes the extraction root (target: \(target))"
        case .hardlinkEscape: return "hard link target escapes the extraction root"
        case .specialFile: return "device node / FIFO / socket is not allowed"
        }
    }

    public var description: String {
        "unsafe entry '\(entryName)': \(reason)"
    }
}

/// Depth-in-depth path safety (FR-33, NFR-01).
///
/// Phase 1: validate every entry name before the engine writes anything.
/// Phase 2: validate the materialized staging tree (links / special files) before publishing.
public enum PathSafetyValidator {
    // MARK: Phase 1 — entry names and static link targets

    public static func checkEntryName(_ raw: String) -> SafetyViolation? {
        if raw.isEmpty { return .emptyName }
        if raw.contains("\u{0}") { return .containsNUL }
        // Treat both separators when looking for Windows-style absolute paths and traversal.
        let candidate = raw.replacingOccurrences(of: "\\", with: "/")
        if candidate.hasPrefix("/") { return .absolutePath(raw) }
        if candidate.range(of: #"^[A-Za-z]:"#, options: .regularExpression) != nil {
            return .absolutePath(raw)
        }
        let components = candidate.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains("..") { return .parentTraversal(raw) }
        return nil
    }

    /// Full pre-flight over the archive entry list. Returns every violation found
    /// (the caller rejects the whole batch when the list is non-empty).
    public static func checkEntries(_ entries: [ArchiveEntry]) -> [SafetyViolation] {
        var violations: [SafetyViolation] = []
        for entry in entries {
            let name = entry.normalizedPath.isEmpty ? entry.path : entry.normalizedPath
            let checkedName = entry.path
            if let nameViolation = checkEntryName(checkedName) {
                violations.append(nameViolation)
            }
            switch entry.kind {
            case .special:
                violations.append(.specialFile(name))
            case .symlink:
                if let target = entry.linkTarget, isEscapingSymlinkTarget(path: name, target: target) {
                    violations.append(.symlinkEscape(path: name, target: target))
                }
            case .hardlink:
                if let target = entry.linkTarget, isEscapingRelativeTarget(target) {
                    violations.append(.hardlinkEscape(name))
                }
            default:
                break
            }
        }
        return violations
    }

    /// A symlink target is unsafe when absolute (Unix or Windows) or when resolving it relative
    /// to the entry's parent directory escapes the archive root.
    public static func isEscapingSymlinkTarget(path: String, target: String) -> Bool {
        let candidate = target.replacingOccurrences(of: "\\", with: "/")
        if candidate.hasPrefix("/") { return true }
        if candidate.range(of: #"^[A-Za-z]:"#, options: .regularExpression) != nil { return true }
        var depth = path.split(separator: "/", omittingEmptySubsequences: true).dropLast().count
        for component in candidate.split(separator: "/", omittingEmptySubsequences: false) {
            switch component {
            case "", ".":
                continue
            case "..":
                depth -= 1
                if depth < 0 { return true }
            default:
                depth += 1
            }
        }
        return false
    }

    /// Hard link targets are archive-relative paths; absolute or `..`-escaping targets are unsafe.
    public static func isEscapingRelativeTarget(_ target: String) -> Bool {
        let candidate = target.replacingOccurrences(of: "\\", with: "/")
        if candidate.isEmpty { return true }
        if candidate.hasPrefix("/") { return true }
        if candidate.range(of: #"^[A-Za-z]:"#, options: .regularExpression) != nil { return true }
        var depth = 0
        for component in candidate.split(separator: "/", omittingEmptySubsequences: false) {
            switch component {
            case "", ".":
                continue
            case "..":
                depth -= 1
                if depth < 0 { return true }
            default:
                depth += 1
            }
        }
        return false
    }

    // MARK: Phase 2 — materialized staging tree

    /// Walks `root` without following symlinks and verifies:
    /// - every symlink resolves inside `root`
    /// - no regular file has a hard link outside `root`
    /// - no device node / FIFO / socket exists
    public static func validateExtractedTree(at root: URL) -> [SafetyViolation] {
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path
        let realRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        var violations: [SafetyViolation] = []
        var inodes: [String: (nlink: Int, count: Int, path: String)] = [:]

        func relative(_ path: String) -> String {
            guard path.hasPrefix(rootPath) else { return path }
            var rel = String(path.dropFirst(rootPath.count))
            while rel.hasPrefix("/") { rel.removeFirst() }
            return rel
        }

        func walk(_ directory: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return }
            for name in names {
                let child = directory + "/" + name
                var info = stat()
                guard lstat(child, &info) == 0 else { continue }
                let mode = info.st_mode & S_IFMT
                switch mode {
                case S_IFLNK:
                    if let target = try? fm.destinationOfSymbolicLink(atPath: child) {
                        let resolved = URL(fileURLWithPath: child)
                            .resolvingSymlinksInPath()
                            .standardizedFileURL.path
                        let inside = resolved == realRoot || resolved.hasPrefix(realRoot + "/") || realRoot == "/"
                        if !inside {
                            violations.append(.symlinkEscape(path: relative(child), target: target))
                        }
                    }
                case S_IFREG:
                    let key = "\(info.st_dev):\(info.st_ino)"
                    var record = inodes[key] ?? (nlink: Int(info.st_nlink), count: 0, path: relative(child))
                    record.count += 1
                    inodes[key] = record
                case S_IFCHR, S_IFBLK, S_IFIFO, S_IFSOCK:
                    violations.append(.specialFile(relative(child)))
                case S_IFDIR:
                    walk(child)
                default:
                    break
                }
            }
        }

        if let names = try? fm.contentsOfDirectory(atPath: rootPath) {
            for name in names {
                let child = rootPath + "/" + name
                var info = stat()
                guard lstat(child, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    walk(child)
                case S_IFLNK:
                    if let target = try? fm.destinationOfSymbolicLink(atPath: child) {
                        let resolved = URL(fileURLWithPath: child).resolvingSymlinksInPath().standardizedFileURL.path
                        if !(resolved == realRoot || resolved.hasPrefix(realRoot + "/")) {
                            violations.append(.symlinkEscape(path: name, target: target))
                        }
                    }
                case S_IFREG:
                    let key = "\(info.st_dev):\(info.st_ino)"
                    var record = inodes[key] ?? (nlink: Int(info.st_nlink), count: 0, path: name)
                    record.count += 1
                    inodes[key] = record
                case S_IFCHR, S_IFBLK, S_IFIFO, S_IFSOCK:
                    violations.append(.specialFile(name))
                default:
                    break
                }
            }
        }

        for (_, record) in inodes where record.count < record.nlink {
            violations.append(.hardlinkEscape(record.path))
        }
        return violations
    }
}
