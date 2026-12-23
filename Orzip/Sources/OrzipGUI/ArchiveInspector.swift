import SwiftUI
import OrzipKit

struct ArchiveInspector: View {
    let archive: URL?
    let format: String
    let entries: [ArchiveEntry]
    let totalCount: Int
    let icon: NSImage?
    let close: () -> Void

    private var entry: ArchiveEntry? { entries.count == 1 ? entries.first : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrzipDesign.Space.xl) {
                HStack {
                    Text(L10n.text("详细信息")).font(.headline)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }
                        .buttonStyle(OrzipButtonStyle())
                        .foregroundStyle(.secondary)
                        .help(L10n.text("关闭详情"))
                        .accessibilityLabel(L10n.text("关闭详情"))
                }
                if let entry {
                    HStack(alignment: .top, spacing: OrzipDesign.Space.sm) {
                        if let icon {
                            Image(nsImage: icon).resizable().scaledToFit()
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: entry.isDirectory ? "folder" : "doc")
                                .font(.title3).foregroundStyle(.secondary)
                        }
                        Text(entry.basename).font(.headline).textSelection(.enabled)
                    }
                    property("类型", value: ArchiveBrowserItem(entry: entry).kind)
                    property("大小", value: entry.size.map(Self.bytes) ?? "—")
                    if let date = entry.modified { property("修改时间", value: date.formatted(date: .abbreviated, time: .shortened)) }
                    property("加密", value: L10n.text(entry.isEncrypted ? "是" : "否"))
                    Divider()
                    Text(L10n.text("归档内路径")).font(OrzipDesign.TypeStyle.caption).foregroundStyle(.secondary)
                    Text(entry.normalizedPath).font(OrzipDesign.TypeStyle.body)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else if entries.count > 1 {
                    Text(L10n.format("已选择 %d 项", entries.count)).font(.headline)
                    property("文件夹", value: String(entries.filter(\.isDirectory).count))
                    property("文件", value: String(entries.filter { !$0.isDirectory }.count))
                } else if let archive {
                    Text(L10n.text("归档信息")).font(OrzipDesign.TypeStyle.control).foregroundStyle(.secondary)
                    property("格式", value: format.uppercased())
                    property("项目", value: String(totalCount))
                    let metadata = try? archive.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    if let size = metadata?.fileSize { property("大小", value: Self.bytes(Int64(size))) }
                    if let date = metadata?.contentModificationDate { property("修改时间", value: date.formatted(date: .abbreviated, time: .shortened)) }
                    Divider()
                    Text(L10n.text("所在位置")).font(OrzipDesign.TypeStyle.caption).foregroundStyle(.secondary)
                    Text(archive.deletingLastPathComponent().path).font(OrzipDesign.TypeStyle.body)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L10n.text("打开归档后查看详细信息")).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(OrzipDesign.Space.xl)
        }
        .font(OrzipDesign.TypeStyle.body)
        .modifier(OrzipFrostedSurface())
    }

    private func property(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: OrzipDesign.Space.xs) {
            Text(L10n.text(label)).font(OrzipDesign.TypeStyle.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private static func bytes(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}
