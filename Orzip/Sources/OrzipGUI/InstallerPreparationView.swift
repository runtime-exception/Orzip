import SwiftUI
import OrzipKit

/// Keep every visible root item accessible. Multiple applications require the normal browser.
struct InstallerContents {
    let application: ArchiveBrowserItem
    let supportingItems: [ArchiveBrowserItem]

    init?(items: [ArchiveBrowserItem]) {
        let apps = items.filter { BrowserProjection.isApplication($0.entry) }
        guard apps.count == 1, let app = apps.first else { return nil }
        application = app
        supportingItems = items.filter { $0.id != app.id }
    }

    var name: String {
        application.name == application.entry.basename
            ? (application.name as NSString).deletingPathExtension : application.name
    }
}

struct InstallerPreparationView: View {
    let name: String
    let icon: NSImage?
    let selected: Bool
    let source: NativeArchiveDragSource
    let canAccept: (Data) -> Bool
    let install: (Data) -> Void
    let installAction: () -> Void
    @State private var targeted = false

    var body: some View {
        GeometryReader { geometry in
            let scale = max(0.1, min(1.25, geometry.size.width / 500, geometry.size.height / 350))
            let size = 128 * scale
            let distance = 258 * scale
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            VStack(spacing: 34 * scale) {
                ZStack {
                    HStack(spacing: distance - 166 * scale) {
                        VStack(spacing: 2) {
                            Image(nsImage: icon ?? NSWorkspace.shared.icon(for: .applicationBundle))
                                .resizable().interpolation(.high).scaledToFit()
                                .frame(width: size, height: size)
                            Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                                .foregroundStyle(selected ? OrzipDesign.Palette.violetText : Color.primary)
                        }
                        .frame(width: 166 * scale)
                        .contentShape(shape)
                        .modifier(OrzipHoverFeedback(cornerRadius: 16))
                        .overlay(source)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(name)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityAction { installAction() }

                        Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications")) } label: {
                            VStack(spacing: 2) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: "/Applications"))
                                    .resizable().interpolation(.high).scaledToFit()
                                    .frame(width: size, height: size)
                                    .overlay(alignment: .bottomLeading) {
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 14 * scale, weight: .bold))
                                            .frame(width: 24 * scale, height: 24 * scale)
                                            .background(.regularMaterial, in: Circle())
                                            .shadow(color: .black.opacity(0.14), radius: 2, y: 2)
                                            .padding(9 * scale)
                                    }
                                Text(verbatim: "Applications")
                            }
                            .frame(width: 166 * scale)
                            .background(OrzipDesign.Palette.brand.opacity(targeted ? 0.13 : 0), in: shape)
                            .overlay(shape.strokeBorder(OrzipDesign.Palette.violetText.opacity(targeted ? 1 : 0), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text("将应用拖到这里安装；点击可在访达中打开"))
                        .accessibilityLabel(L10n.text("Applications 安装目标"))
                        .accessibilityHint(L10n.text("将应用拖到这里安装；点击可在访达中打开"))
                        .overlay(NativeApplicationDropTarget(canAccept: canAccept, install: install,
                                                             targeted: { targeted = $0 }))
                    }
                    .font(.system(size: 18 * scale, weight: .semibold))
                    HStack(spacing: 0) {
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 1))
                            path.addLine(to: CGPoint(x: 79 * scale, y: 1))
                        }
                        .stroke(style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, dash: [5 * scale, 6 * scale]))
                        .frame(width: 79 * scale, height: 2)
                        Image(systemName: "arrowtriangle.right.fill").font(.system(size: 12 * scale))
                    }
                    .foregroundStyle(OrzipDesign.Palette.violetText)
                    .offset(y: -10 * scale).accessibilityHidden(true).allowsHitTesting(false)
                }
                Text(L10n.format("将「%@」拖到 Applications 文件夹即可安装", name))
                    .font(.system(size: max(13, 15 * scale), weight: .medium))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .lineLimit(2).padding(.horizontal, 20)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipped()
    }
}
