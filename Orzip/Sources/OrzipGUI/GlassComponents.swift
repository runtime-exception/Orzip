import SwiftUI
import AppKit

/// Native materials remain responsive to appearance and accessibility preferences.
struct OrzipWindowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        Group {
            if reduceTransparency { OrzipDesign.Palette.canvas }
            else { WindowMaterial().overlay(OrzipDesign.Palette.canvas.opacity(0.18)) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private struct WindowMaterial: NSViewRepresentable {
        func makeNSView(context: Context) -> Backdrop { Backdrop() }
        func updateNSView(_ view: Backdrop, context: Context) { }
        final class Backdrop: NSVisualEffectView {
            init() {
                super.init(frame: .zero)
                material = .underWindowBackground
                blendingMode = .behindWindow
                state = .active
            }
            required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                window?.isOpaque = false
                window?.backgroundColor = .clear
                window?.titlebarAppearsTransparent = true
            }
        }
    }
}

struct OrzipFrostedSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(OrzipDesign.Palette.chrome)
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 0))
        } else {
            content.background(.ultraThinMaterial)
        }
    }
}

/// Keeps neighboring Liquid Glass controls in one adaptation context so their
/// shapes and highlight treatments respond as a group.
struct OrzipGlassContainer<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder var body: some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

struct OrzipGlassSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var cornerRadius: CGFloat
    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(OrzipDesign.Palette.chrome, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

/// A single SwiftUI Button owns activation and keyboard focus; only its artwork changes.
struct OrzipButtonStyle: ButtonStyle {
    enum Emphasis { case prominent, standard, quiet, tile }
    var emphasis: Emphasis
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    init(_ emphasis: Emphasis = .quiet) { self.emphasis = emphasis }

    func makeBody(configuration: Configuration) -> some View {
        artwork(configuration.label
            .labelStyle(.titleAndIcon)
            .fontWeight(emphasis == .prominent ? .semibold : .regular)
            .padding(.horizontal, emphasis == .tile ? 0 : (emphasis == .quiet ? 6 : 14))
            .padding(.vertical, emphasis == .tile ? 0 : (emphasis == .quiet ? 5 : 8))
            .foregroundStyle(emphasis == .prominent ? Color.white : Color.primary)
            .contentShape(RoundedRectangle(cornerRadius: 10)))
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .modifier(OrzipHoverFeedback(prominent: emphasis == .prominent,
                                         cornerRadius: emphasis == .tile ? 12 : 10))
    }

    @ViewBuilder private func artwork<Label: View>(_ label: Label) -> some View {
        if emphasis == .quiet || emphasis == .tile {
            label
        } else if #available(macOS 26.0, *), !reduceTransparency {
            if emphasis == .prominent {
                label
                    .foregroundStyle(Color.white)
                    .glassEffect(.regular.tint(Color.accentColor).interactive(), in: .rect(cornerRadius: 10))
            } else {
                label.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 10))
            }
        } else {
            label
                .background(emphasis == .prominent ? Color.accentColor : OrzipDesign.Palette.secondary,
                            in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(OrzipDesign.Palette.separator, lineWidth: 0.5))
        }
    }
}

struct OrzipHoverFeedback: ViewModifier {
    var prominent = false
    var cornerRadius: CGFloat = 10
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    private var active: Bool { hovered && isEnabled }

    func body(content: Content) -> some View {
        content
            .background {
                if !prominent {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(Color.accentColor.opacity(active ? 0.10 : 0))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(prominent ? Color.white.opacity(active ? 0.40 : 0) : Color.accentColor.opacity(active ? 0.25 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .scaleEffect(active && !reduceMotion ? 1.025 : 1)
            .brightness(active && prominent ? 0.035 : 0)
            .shadow(color: Color.accentColor.opacity(active && prominent ? 0.20 : 0), radius: 6, y: 2)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: active)
            .background(OrzipPointerRegion { hovered = $0 }.allowsHitTesting(false))
    }
}

/// Glass-backed controls use AppKit tracking so pointer feedback also survives material layers.
/// This view never handles clicks or takes keyboard focus.
struct OrzipPointerRegion: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> TrackingView { TrackingView(changed: changed) }
    func updateNSView(_ view: TrackingView, context: Context) {
        view.changed = changed
        view.synchronizePointer()
    }
    final class TrackingView: NSView {
        var changed: (Bool) -> Void
        private var area: NSTrackingArea?
        private var hovered = false
        init(changed: @escaping (Bool) -> Void) { self.changed = changed; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(area)
            self.area = area
            synchronizePointer()
        }
        override func mouseEntered(with event: NSEvent) { publish(true) }
        override func mouseExited(with event: NSEvent) { publish(false) }
        func synchronizePointer() {
            guard let window, window.isVisible else { publish(false); return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            publish(bounds.contains(point))
        }
        private func publish(_ value: Bool) {
            guard hovered != value else { return }
            hovered = value
            // Tracking areas can be refreshed during a SwiftUI layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.hovered == value else { return }
                self.changed(value)
            }
        }
    }
}

/// Debounce only dismissal, so moving between the button and option cannot replay stale timers.
@MainActor
final class ExtractionOptionVisibility: ObservableObject {
    enum Region { case button, option }
    @Published private(set) var isVisible = false
    private var hovered: Set<Region> = []
    private var dismissal: Task<Void, Never>?

    func setHovered(_ value: Bool, in region: Region) {
        dismissal?.cancel()
        if value { hovered.insert(region); isVisible = true }
        else { hovered.remove(region) }
        guard hovered.isEmpty else { return }
        dismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(260)) }
            catch { return }
            guard let self, self.hovered.isEmpty else { return }
            self.isVisible = false
        }
    }

    func hide() {
        dismissal?.cancel()
        hovered.removeAll()
        isVisible = false
    }
    deinit { dismissal?.cancel() }
}
