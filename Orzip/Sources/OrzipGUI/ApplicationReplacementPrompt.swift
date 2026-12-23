import SwiftUI
import AppKit
import OrzipKit

@MainActor
enum ApplicationReplacementPrompt {
    static func isSameVersion(_ replacement: ApplicationReplacement) -> Bool {
        replacement.incomingVersion.comparison(to: replacement.installedVersion) == .orderedSame
    }

    static func message(for replacement: ApplicationReplacement) -> String {
        let action: String
        switch replacement.incomingVersion.comparison(to: replacement.installedVersion) {
        case .orderedDescending?: action = "升级到较新版本"
        case .orderedAscending?: action = "降级到较旧版本"
        case .orderedSame?: action = "重新安装相同版本"
        case nil: action = "版本信息不完整或格式无法比较，请确认后决定是否安装"
        }
        var message = "已安装：\(replacement.installedVersion.displayText)\n待安装：\(replacement.incomingVersion.displayText)\n\n本次操作：\(action)。"
        if let old = replacement.installedBundleIdentifier, let new = replacement.incomingBundleIdentifier, old != new {
            message += "\n\n两个应用的标识不同，可能不是同一款应用。\n已安装：\(old)\n待安装：\(new)"
        }
        message += "\n\n应用数据是否保留取决于应用自身设置。"
        return message
    }

    static func confirm(_ replacement: ApplicationReplacement) -> Bool {
        let panel = ReplacementPromptPanel(contentRect: .zero,
                                           styleMask: [.borderless],
                                           backing: .buffered,
                                           defer: false)
        var response = false
        let finish: (Bool) -> Void = { value in
            response = value
            NSApp.stopModal(withCode: value ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        }
        panel.contentView = NSHostingView(rootView: ApplicationReplacementPromptView(
            replacement: replacement,
            cancel: { finish(false) },
            reinstall: { finish(true) }
        ))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .modalPanel
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        let owner = NSApp.keyWindow ?? NSApp.mainWindow
        let frame = owner?.frame ?? NSRect(x: 0, y: 0, width: 980, height: 640)
        panel.setFrame(frame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        _ = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return response
    }
}

private final class ReplacementPromptPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        NSApp.stopModal(withCode: .alertSecondButtonReturn)
    }
}

private struct ApplicationReplacementPromptView: View {
    let replacement: ApplicationReplacement
    let cancel: () -> Void
    let reinstall: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sameVersion: Bool {
        ApplicationReplacementPrompt.isSameVersion(replacement)
    }

    private var title: String {
        if sameVersion { return L10n.text("已安装相同版本") }
        return L10n.text("检测到已安装应用")
    }

    private var subtitle: String {
        L10n.format("检测到 %@ 已存在", replacement.target.lastPathComponent)
    }

    private var operationText: String {
        switch replacement.incomingVersion.comparison(to: replacement.installedVersion) {
        case .orderedDescending: return L10n.text("重新安装会升级当前应用。")
        case .orderedAscending: return L10n.text("重新安装会降级当前应用。")
        case .orderedSame: return L10n.text("重新安装会覆盖当前应用。")
        case nil: return L10n.text("请确认是否替换当前应用。")
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(scheme == .dark ? 0.34 : 0.18).ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: replacement.target.path))
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width: 58, height: 58)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(OrzipDesign.Palette.text)
                        Text(subtitle)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(OrzipDesign.Palette.detail)
                    }
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 13) {
                    versionRow(label: L10n.text("已安装版本"), value: replacement.installedVersion.displayText)
                    versionRow(label: L10n.text("安装包版本"), value: replacement.incomingVersion.displayText)
                    HStack {
                        Spacer()
                        Text(sameVersion ? L10n.text("版本相同") : L10n.text("版本不同"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(sameVersion ? OrzipDesign.Palette.violetText : OrzipDesign.Palette.detail)
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(OrzipDesign.Palette.brand.opacity(0.23), in: Capsule())
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 15)
                .background(OrzipDesign.Palette.selection.opacity(scheme == .dark ? 0.5 : 0.72),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.top, 20)

                Text(operationText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OrzipDesign.Palette.text)
                    .padding(.top, 18)
                Text(L10n.text("应用数据是否保留取决于应用自身设置。"))
                    .font(.system(size: 13))
                    .foregroundStyle(OrzipDesign.Palette.detail)
                    .padding(.top, 8)

                HStack(spacing: 12) {
                    Button(action: cancel) {
                        Text(L10n.text("取消安装"))
                    }
                    .buttonStyle(ReplacementPromptButtonStyle())
                    .keyboardShortcut(.cancelAction)

                    Button(action: reinstall) {
                        Text(sameVersion ? L10n.text("重新安装") : L10n.text("继续安装"))
                    }
                    .buttonStyle(ReplacementPromptButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 20)
            }
            .padding(26)
            .frame(width: 520)
            .background {
                if reduceTransparency {
                    OrzipDesign.Palette.chrome
                } else {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.regularMaterial)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(scheme == .dark ? 0.16 : 0.72), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.24), radius: 26, y: 13)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(title)
    }

    private func versionRow(label: String, value: String) -> some View {
        HStack(spacing: 16) {
            Text(label).frame(width: 112, alignment: .leading)
            Text(value).fontWeight(.medium)
            Spacer(minLength: 0)
        }
        .font(.system(size: 14))
        .foregroundStyle(OrzipDesign.Palette.text)
    }
}

private struct ReplacementPromptButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(primary ? Color.white : OrzipDesign.Palette.text)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background {
                if primary {
                    shape.fill(LinearGradient(colors: [Color(red: 0.59, green: 0.29, blue: 1), OrzipDesign.Palette.violet],
                                              startPoint: .top, endPoint: .bottom))
                } else {
                    shape.fill(OrzipDesign.Palette.chrome)
                }
            }
            .overlay { shape.strokeBorder(primary ? .clear : OrzipDesign.Palette.separator, lineWidth: 0.8) }
            .opacity(isEnabled ? 1 : 0.45)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
