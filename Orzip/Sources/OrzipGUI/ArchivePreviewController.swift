import AppKit
import QuickLookUI
import OrzipKit

struct PreparedArchivePreview {
    let id = UUID()
    let url: URL
    let title: String
    let session: ArchiveMemberSession
}

@MainActor
final class ArchivePreviewController: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: PreviewPanel?
    private var prepared: PreparedArchivePreview?

    func show(_ item: PreparedArchivePreview) {
        close()
        let panel = PreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = item.title
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let preview = QLPreviewView(frame: panel.contentView!.bounds, style: .normal)!
        preview.autoresizingMask = [.width, .height]
        preview.autostarts = false
        preview.previewItem = item.url as NSURL
        panel.contentView = preview
        self.prepared = item
        self.panel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.close() }
    func windowWillClose(_ notification: Notification) {
        if let preview = panel?.contentView as? QLPreviewView { preview.close() }
        panel = nil
        prepared = nil
    }

    private final class PreviewPanel: NSPanel {
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 49 || event.keyCode == 53 { close() }
            else { super.keyDown(with: event) }
        }
    }
}
