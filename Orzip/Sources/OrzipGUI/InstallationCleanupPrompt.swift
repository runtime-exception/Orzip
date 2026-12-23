import SwiftUI
import AppKit

/// A focused post-install prompt that distinguishes the installer image from the installed app.
struct InstallationCleanupPrompt: View {
    let source: URL
    let keep: () -> Void
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sourceName: String { source.lastPathComponent }
    private var sourceIcon: NSImage { NSWorkspace.shared.icon(forFile: source.path) }

    var body: some View {
        ZStack {
            Color.black.opacity(scheme == .dark ? 0.34 : 0.18)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.text("移除安装包？"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(OrzipDesign.Palette.text)
                    .padding(.bottom, 18)

                HStack(spacing: 14) {
                    Image(nsImage: sourceIcon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: sourceName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(OrzipDesign.Palette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(L10n.text("磁盘映像"))
                            .font(.system(size: 13))
                            .foregroundStyle(OrzipDesign.Palette.detail)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .background(OrzipDesign.Palette.selection.opacity(scheme == .dark ? 0.5 : 0.72),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.format("%@ 已安装完成。", sourceName))
                    Text(L10n.text("是否将安装包移到废纸篓？"))
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(OrzipDesign.Palette.text)
                .padding(.top, 17)

                Text(L10n.text("完成后将关闭 Orzip，安装包仍可从废纸篓中恢复。"))
                    .font(.system(size: 12))
                    .foregroundStyle(OrzipDesign.Palette.detail)
                    .padding(.top, 10)

                HStack(spacing: 12) {
                    Button(action: keep) {
                        Text(L10n.text("保留安装包"))
                    }
                    .buttonStyle(InstallationCleanupButtonStyle())
                    .keyboardShortcut(.cancelAction)

                    Button(action: remove) {
                        Text(L10n.text("移到废纸篓"))
                    }
                    .buttonStyle(InstallationCleanupButtonStyle(destructive: true))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 20)
            }
            .padding(24)
            .frame(width: 500)
            .background {
                if reduceTransparency {
                    OrzipDesign.Palette.chrome
                } else {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.regularMaterial)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(scheme == .dark ? 0.16 : 0.7), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .zIndex(100)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(L10n.text("移除安装包？"))
    }
}

private struct InstallationCleanupButtonStyle: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(destructive ? Color(nsColor: .systemRed) : OrzipDesign.Palette.text)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background {
                if #available(macOS 26.0, *) {
                    shape.fill(.regularMaterial)
                } else {
                    shape.fill(OrzipDesign.Palette.chrome)
                }
            }
            .overlay {
                shape.strokeBorder(destructive ? Color(nsColor: .systemRed).opacity(0.78) : OrzipDesign.Palette.separator,
                                   lineWidth: destructive ? 1.1 : 0.8)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
