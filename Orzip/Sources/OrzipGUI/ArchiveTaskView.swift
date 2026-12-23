import SwiftUI
import UniformTypeIdentifiers

struct ArchiveTaskView: View {
    let progress: ArchiveTaskProgress
    let applicationIcon: NSImage?
    let cancel: () -> Void
    let dismiss: () -> Void
    let retry: () -> Void
    let openApplication: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { geometry in
            let scale = min(1.18, max(0.76, geometry.size.height / 440))
            VStack(spacing: 0) {
                artwork(size: 150 * scale)
                Text(progress.title)
                    .font(.system(size: 25 * scale, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.top, 22 * scale)
                Text(verbatim: progress.subtitle)
                    .font(.system(size: max(14, 17 * scale), weight: .medium))
                    .foregroundStyle(Color.primary.opacity(scheme == .dark ? 0.7 : 0.57))
                    .lineLimit(1).truncationMode(.middle).help(progress.subtitle)
                    .padding(.top, 7 * scale)
                if progress.isResult {
                    resultActions
                } else {
                    progressBar
                        .frame(maxWidth: 364 * scale)
                        .padding(.top, 30 * scale)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if let detail = progress.detail(at: ProcessInfo.processInfo.systemUptime) {
                            Text(detail)
                                .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                    .frame(height: max(32, 34 * scale))
                    ZStack {
                        Color.clear.frame(height: 30).allowsHitTesting(false)
                        if progress.state == .running {
                            Button(L10n.text("取消"), action: cancel)
                                .keyboardShortcut(.cancelAction)
                                .buttonStyle(ArchiveActionStyle())
                        }
                    }
                    .frame(height: 30)
                }
            }
            .frame(maxWidth: 540 * scale)
            .padding(.horizontal, 24)
            .padding(.bottom, 22 * scale)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipped()
    }

    private var appImage: Image {
        Image(nsImage: applicationIcon ?? NSWorkspace.shared.icon(for: .applicationBundle))
            .resizable().interpolation(.high)
    }

    private func artwork(size: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if progress.phase == .installing || progress.isResult {
                appImage.scaledToFit().frame(width: size, height: size)
            } else {
                // The bundled icon includes an opaque white margin around the tile.
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: size, height: size)
                    .frame(width: size * 0.82, height: size * 0.82)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.205, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 3)
                    .shadow(color: OrzipDesign.Palette.brand.opacity(0.28), radius: 9, y: 6)
                    .frame(width: size, height: size)
            }
            switch progress.state {
            case .installed:
                resultBadge("checkmark.circle.fill", tint: .green, size: size)
            case .failed:
                resultBadge("exclamationmark.circle.fill", tint: .red, size: size)
            default:
                if progress.installation != nil, progress.phase != .installing {
                    appImage.scaledToFit().frame(width: size * 0.26, height: size * 0.26)
                        .background(.white, in: RoundedRectangle(cornerRadius: size * 0.065))
                        .shadow(color: .black.opacity(0.22), radius: 3, y: 2)
                        .padding(size * 0.035)
                }
            }
        }
        .background {
            if !reduceTransparency { BrandGlow().frame(width: size * 2.5, height: size * 2.5) }
        }
        .accessibilityHidden(true)
    }

    private func resultBadge(_ symbol: String, tint: Color, size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.28, weight: .semibold))
            .symbolRenderingMode(.palette).foregroundStyle(.white, tint)
            .background(.white, in: Circle()).shadow(color: .black.opacity(0.18), radius: 3, y: 2)
            .padding(size * 0.025)
    }

    @ViewBuilder private var resultActions: some View {
        if case .failed(let reason) = progress.state {
            ScrollView {
                Text(verbatim: reason).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: 62).padding(.top, 16)
            HStack(spacing: 12) {
                Button(L10n.text("返回"), action: dismiss).buttonStyle(ArchiveActionStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("重试"), action: retry).buttonStyle(ArchiveActionStyle(primary: true))
            }
        } else {
            HStack(spacing: 12) {
                Button(L10n.text("完成"), action: dismiss).buttonStyle(ArchiveActionStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("打开应用"), action: openApplication)
                    .buttonStyle(ArchiveActionStyle(primary: true))
            }
            .padding(.top, 36)
        }
    }

    private var progressBar: some View {
        HStack(spacing: 12) {
            GeometryReader { geometry in
                Capsule().fill(.primary.opacity(scheme == .dark ? 0.16 : 0.075))
                    .overlay(alignment: .leading) {
                        if let fraction = progress.fraction {
                            Capsule().fill(LinearGradient(
                                colors: [Color(red: 0.81, green: 0.54, blue: 1), OrzipDesign.Palette.violet],
                                startPoint: .leading, endPoint: .trailing))
                                .frame(width: geometry.size.width * min(1, max(0, fraction)))
                                .animation(reduceMotion ? nil : .linear(duration: 0.1), value: fraction)
                        } else {
                            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                                let t = context.date.timeIntervalSinceReferenceDate
                                let center = reduceMotion ? 0.5 : 0.5 + 0.46 * sin(t * 2.6)
                                LinearGradient(colors: [.clear, OrzipDesign.Palette.violet, .clear],
                                               startPoint: UnitPoint(x: center - 0.25, y: 0.5),
                                               endPoint: UnitPoint(x: center + 0.25, y: 0.5))
                            }
                            .clipShape(Capsule())
                        }
                    }
            }
            .frame(height: 9)
            if let fraction = progress.fraction {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 15, weight: .bold)).monospacedDigit()
                    .foregroundStyle(OrzipDesign.Palette.violetText).frame(minWidth: 45, alignment: .leading)
            }
        }
        .frame(height: 20)
        .accessibilityRepresentation {
            ProgressView(value: progress.fraction) { Text(progress.title) }
        }
    }
}

struct BrandGlow: View {
    var body: some View {
        RadialGradient(colors: [Color(red: 0.66, green: 0.37, blue: 1).opacity(0.22), .clear],
                       center: .center, startRadius: 0, endRadius: 185)
            .allowsHitTesting(false)
    }
}

struct ArchiveActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .frame(minWidth: 46, minHeight: 30).padding(.horizontal, 15)
            .background {
                if primary {
                    shape.fill(LinearGradient(colors: [Color(red: 0.59, green: 0.29, blue: 1), OrzipDesign.Palette.violet],
                                              startPoint: .top, endPoint: .bottom))
                } else {
                    shape.fill(OrzipDesign.Palette.secondary)
                        .overlay(shape.strokeBorder(.primary.opacity(0.18), lineWidth: 0.7))
                }
            }
            .contentShape(shape)
            .modifier(OrzipHoverFeedback(prominent: primary, cornerRadius: 8))
            .shadow(color: .black.opacity(0.08), radius: 2, y: 2)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.45)
    }
}
