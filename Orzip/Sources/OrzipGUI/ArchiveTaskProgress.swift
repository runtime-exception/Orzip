import Foundation
import OrzipKit

struct ArchiveTaskProgress {
    enum Phase: String {
        case diskImage = "正在读取磁盘映像"
        case parsing = "正在解析压缩文件"
        case extracting = "正在解压文件"
        case compressing = "正在压缩文件"
        case verifying = "正在验证文件完整性"
        case unpackingApp = "正在解压安装包"
        case checkingApp = "正在校验安装包"
        case installing = "正在安装应用"

        static func opening(_ format: ArchiveFormat?) -> Self {
            format == .dmg || format == .iso ? .diskImage : .parsing
        }
    }

    enum State: Equatable {
        case running, cancelling, publishing
        case installed(URL)
        case failed(String)
    }

    struct Installation {
        let entry: ArchiveEntry
        let name: String
        let directory: URL
    }

    struct Transfer {
        let bytes: Int64
        let total: Int64
        let start: TimeInterval

        var fraction: Double { min(1, Double(bytes) / Double(max(total, 1))) }
    }

    var phase: Phase
    let filename: String
    var installation: Installation?
    var fraction: Double?
    var entries: Int?
    var transfer: Transfer?
    var state: State = .running
    var start = ProcessInfo.processInfo.systemUptime

    static func opening(_ url: URL) -> Self {
        let hint = FormatDetector.classifyExtension(url.lastPathComponent)
        return Self(phase: .opening(hint?.format), filename: url.lastPathComponent, fraction: 0)
    }

    var title: String {
        switch state {
        case .running: L10n.text(phase.rawValue)
        case .cancelling: L10n.text("正在取消…")
        case .publishing: L10n.text(installation == nil ? "正在保存文件" : "正在完成安装")
        case .installed: L10n.text("安装完成")
        case .failed: L10n.text("安装失败")
        }
    }

    var subtitle: String {
        if let installation, phase == .installing || isResult { return installation.name }
        return filename
    }

    var isResult: Bool {
        switch state {
        case .installed, .failed: true
        default: false
        }
    }

    func detail(at now: TimeInterval) -> String? {
        let elapsed = now - start
        guard elapsed >= 3, state == .running else { return nil }
        var parts: [String] = []
        if let transfer, transfer.bytes > 0 {
            let bytes = ByteCountFormatter.string(fromByteCount: transfer.bytes, countStyle: .file)
            parts.append(L10n.format("已处理 %@", bytes))
            let duration = now - transfer.start
            if transfer.bytes < transfer.total, duration >= 1 {
                let speed = Double(transfer.bytes) / duration
                let rate = ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file)
                let remaining = Double(transfer.total - transfer.bytes) / speed
                parts.insert(L10n.format("%@/秒", rate), at: 0)
                parts.append(L10n.format("本阶段剩余约 %@", Self.time(remaining.rounded(.up))))
                return parts.joined(separator: "  ·  ")
            }
        }
        if let entries, entries > 0 { parts.append(L10n.format("已扫描 %d 项", entries)) }
        parts.append(L10n.format("已用时 %@", Self.time(elapsed.rounded(.down))))
        return parts.joined(separator: "  ·  ")
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
