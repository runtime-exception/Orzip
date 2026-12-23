import SwiftUI
import AppKit

@main
struct OrzipGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        #if DEBUG
        // Isolated visual checks can open fixtures without affecting the user's file dialogs.
        if let path = ProcessInfo.processInfo.environment["ORZIP_UI_ARCHIVE"] {
            AppDelegate.pendingOpenURLs = [URL(fileURLWithPath: path)]
        }
        #endif
        if let index = CommandLine.arguments.firstIndex(of: "--verify-installer-image"), index + 1 < CommandLine.arguments.count {
            SelfTest.verifyInstallerImage(CommandLine.arguments[index + 1])
        }
        if CommandLine.arguments.contains("--self-test") {
            SelfTest.runAndExit()
        }
    }

    var body: some Scene {
        Window("Orzip", id: "main") {
            ContentView()
                .frame(minWidth: OrzipDesign.Size.minimumWindow.width, minHeight: OrzipDesign.Size.minimumWindow.height)
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(OrzipDesign.Size.defaultWindow)
        .windowResizability(.contentMinSize)
        .commands { OrzipCommands() }
    }
}

struct OrzipSceneActions {
    let open: () -> Void
    let create: () -> Void
    let search: () -> Void
    let inspector: () -> Void
    let extract: () -> Void
    let busy: Bool
    let hasArchive: Bool
}

private struct OrzipSceneActionsKey: FocusedValueKey { typealias Value = OrzipSceneActions }
extension FocusedValues {
    var orzipActions: OrzipSceneActions? {
        get { self[OrzipSceneActionsKey.self] }
        set { self[OrzipSceneActionsKey.self] = newValue }
    }
}

struct OrzipCommands: Commands {
    @FocusedValue(\.orzipActions) private var actions
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L10n.text("打开归档…")) { actions?.open() }
                .keyboardShortcut("o").disabled(actions == nil || actions?.busy == true)
            Button(L10n.text("新建压缩包…")) { actions?.create() }
                .keyboardShortcut("n").disabled(actions == nil || actions?.busy == true)
        }
        CommandGroup(after: .textEditing) {
            Button(L10n.text("查找文件")) { actions?.search() }
                .keyboardShortcut("f").disabled(actions?.hasArchive != true || actions?.busy == true)
        }
        CommandGroup(after: .toolbar) {
            Button(L10n.text("显示或隐藏详情")) { actions?.inspector() }
                .keyboardShortcut("i", modifiers: [.option, .command]).disabled(actions == nil)
        }
        CommandMenu(L10n.text("归档")) {
            Button(L10n.text("全部解压…")) { actions?.extract() }
                .keyboardShortcut("e").disabled(actions?.hasArchive != true || actions?.busy == true)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var pendingOpenURLs: [URL] = []
    private var promisesObserver: NSObjectProtocol?
    private var waitsForQuit = false
    private var waitsForLastWindow = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        #if DEBUG
        // Isolated preview bundles can exercise both appearances without changing macOS settings.
        if let appearance = ProcessInfo.processInfo.environment["ORZIP_UI_APPEARANCE"], ["light", "dark"].contains(appearance) {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        #endif
        NSApp.servicesProvider = FileServices.shared
        promisesObserver = NotificationCenter.default.addObserver(forName: ArchivePromiseActivity.drained, object: nil, queue: .main) { [weak self] _ in
            guard let self, !ArchivePromiseActivity.hasPending else { return }
            if self.waitsForQuit {
                self.waitsForQuit = false
                NSApp.reply(toApplicationShouldTerminate: true)
            } else if self.waitsForLastWindow && !NSApp.windows.contains(where: { $0.isVisible }) {
                NSApp.terminate(nil)
            }
            self.waitsForLastWindow = false
        }
        NSUpdateDynamicServices()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        waitsForLastWindow = ArchivePromiseActivity.hasPending
        return !waitsForLastWindow
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ArchivePromiseActivity.hasPending else { return .terminateNow }
        waitsForQuit = true
        return .terminateLater
    }

    /// Finder "Open With" / drag onto Dock icon. The window listens for this notification.
    func application(_ application: NSApplication, open urls: [URL]) {
        Self.pendingOpenURLs = urls
        NotificationCenter.default.post(name: .orzipOpenFiles, object: urls)
    }
}

extension Notification.Name {
    static let orzipOpenFiles = Notification.Name("com.orzip.openFiles")
}
