import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// AppKit tracks the press through to a click or a file-promise dragging session.
struct NativeArchiveDragSource: NSViewRepresentable {
    let providers: () -> [ArchiveFilePromise]
    let preview: () -> NSImage?
    let select: (NSEvent.ModifierFlags, Bool) -> Void
    let open: () -> Void
    var openOnClick = false

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.providers = providers; view.preview = preview; view.select = select; view.open = open
        view.openOnClick = openOnClick
    }

    final class DragView: NSView, NSDraggingSource {
        var providers: (() -> [ArchiveFilePromise])?
        var preview: (() -> NSImage?)?
        var select: ((NSEvent.ModifierFlags, Bool) -> Void)?
        var open: (() -> Void)?
        var openOnClick = false
        private var activeProviders: [ArchiveFilePromise] = []
        private var pendingMouseDown: NSEvent?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { if !openOnClick { open?() }; return }
            select?(event.modifierFlags, true)
            // Returning from mouseDown keeps AppKit's normal event loop alive. The previous
            // synchronous nextEvent loop held the main thread while waiting for movement and
            // made every drag begin with a visible stall.
            pendingMouseDown = event
        }

        override func mouseDragged(with event: NSEvent) {
            guard pendingMouseDown != nil else { return }
            pendingMouseDown = nil
            let promises = providers?() ?? []
            guard !promises.isEmpty else { return }
            activeProviders = promises
            let point = convert(event.locationInWindow, from: nil)
            let image = preview?() ?? NSWorkspace.shared.icon(for: .data)
            let items = promises.enumerated().map { index, provider in
                let item = NSDraggingItem(pasteboardWriter: provider)
                let offset = CGFloat(index * 4)
                item.setDraggingFrame(
                    NSRect(x: point.x + offset, y: point.y - 20 + offset, width: 40, height: 40),
                    contents: image)
                return item
            }
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = false
            session.draggingFormation = .pile
        }

        override func mouseUp(with event: NSEvent) {
            let clicked = pendingMouseDown != nil && bounds.contains(convert(event.locationInWindow, from: nil))
            pendingMouseDown = nil
            if clicked && event.modifierFlags.intersection([.shift, .command]).isEmpty {
                if openOnClick { open?() }
                else { select?(event.modifierFlags, false) }
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            return .copy
        }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            ArchiveFilePromise.finishDrag(activeProviders, operation: operation)
            activeProviders = []
        }
    }
}

/// Space from a browser, but never from a search field, password field or another window.
struct ArchivePreviewKeyHandler: NSViewRepresentable {
    let preview: () -> Void
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.preview = preview }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stopMonitoring() }

    final class KeyView: NSView {
        var preview: (() -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, event.keyCode == 49,
                      self.window?.attachedSheet == nil,
                      !(self.window?.firstResponder is NSTextView), !(self.window?.firstResponder is NSTextField),
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
                self.preview?()
                return nil
            }
        }
        func stopMonitoring() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Read the same native pasteboard written by NSFilePromiseProvider. Bridging that
/// provider through SwiftUI's NSItemProvider drop API can lose the custom payload.
struct NativeApplicationDropTarget: NSViewRepresentable {
    let canAccept: (Data) -> Bool
    let install: (Data) -> Void
    let targeted: (Bool) -> Void

    func makeNSView(context: Context) -> DropView { DropView() }
    func updateNSView(_ view: DropView, context: Context) {
        view.canAccept = canAccept; view.install = install; view.targeted = targeted
    }

    final class DropView: NSView {
        private let applicationType = NSPasteboard.PasteboardType(ArchiveWorkbench.applicationDragType)
        var canAccept: ((Data) -> Bool)?
        var install: ((Data) -> Void)?
        var targeted: ((Bool) -> Void)?
        private var payloadCache = DragPayloadCache()
        private var lastTargeted: Bool?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([applicationType])
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func mouseDown(with event: NSEvent) {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
        }

        func payload(_ pasteboard: NSPasteboard) -> Data? {
            payloadCache.value(changeCount: pasteboard.changeCount) {
                pasteboard.pasteboardItems?.compactMap { $0.data(forType: applicationType) }
                    .first(where: { canAccept?($0) == true })
            }
        }

        func updateTargeted(_ accepted: Bool) {
            guard lastTargeted != accepted else { return }
            lastTargeted = accepted
            targeted?(accepted)
        }

        func receiveData(_ data: Data) -> Bool {
            guard canAccept?(data) == true, let install else { return false }
            install(data)
            payloadCache.reset()
            return true
        }

        func receive(_ pasteboard: NSPasteboard) -> Bool {
            guard let data = payload(pasteboard) else { return false }
            return receiveData(data)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let accepted = sender.draggingSourceOperationMask.contains(.copy) && payload(sender.draggingPasteboard) != nil
            updateTargeted(accepted)
            return accepted ? .copy : []
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
        override func draggingExited(_ sender: NSDraggingInfo?) { updateTargeted(false) }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            payload(sender.draggingPasteboard) != nil
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { updateTargeted(false) }
            return receive(sender.draggingPasteboard)
        }
        override func concludeDragOperation(_ sender: NSDraggingInfo?) { updateTargeted(false) }
    }
}

struct DragPayloadCache {
    private var changeCount: Int?
    private var payload: Data?

    mutating func value(changeCount current: Int, load: () -> Data?) -> Data? {
        if changeCount == current { return payload }
        changeCount = current
        payload = load()
        return payload
    }

    mutating func reset() {
        changeCount = nil
        payload = nil
    }
}
