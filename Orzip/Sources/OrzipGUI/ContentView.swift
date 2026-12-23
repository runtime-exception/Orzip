import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OrzipKit

struct ContentView: View {
    @StateObject private var model = ArchiveWorkbench()
    @StateObject private var previewController = ArchivePreviewController()
    @ObservedObject private var fileServices = FileServices.shared
    @AppStorage("orzip.inspectorShown.v2") private var showsInspector = false
    @AppStorage("orzip.diskImageIconView") private var diskImageIconView = true
    @AppStorage("orzip.archiveIconView") private var archiveIconView = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var handlingService = false
    @State private var confirmSourceRemoval = false
    @State private var isDropTarget = false
    @State private var isApplicationsDropTarget = false
    @State private var selectedPaths: Set<String> = []
    @State private var selectionAnchor: String?
    @State private var keyboardPath: String?
    @State private var sort = BrowserSort()
    @State private var searchFocusRequest = 0
    @State private var showsSearch = false
    @StateObject private var extractionOption = ExtractionOptionVisibility()
    @FocusState private var browserFocused: Bool

    private var rows: [ArchiveBrowserItem] {
        model.browserRows(sortedBy: sort)
    }
    private var selectedEntries: [ArchiveEntry] {
        ArchiveBrowserItem.selectedEntries(in: rows, selection: selectedPaths)
    }
    private var selectedApplication: ArchiveEntry? {
        if selectedPaths.isEmpty { return model.selectedApplication }
        guard selectedPaths.count == 1, let entry = selectedEntries.first,
              BrowserProjection.isApplication(entry) else { return nil }
        return entry
    }
    private var isDiskImage: Bool {
        ["dmg", "iso"].contains(model.archiveURL?.pathExtension.lowercased() ?? "")
    }
    private var iconView: Bool { isDiskImage ? diskImageIconView : archiveIconView }
    private var hasFeedback: Bool {
        model.busy || model.status.hasPrefix("解压") || model.status.hasPrefix("已创建") ||
        model.status.hasPrefix("安装") || model.status.hasPrefix("失败") || model.status == "已取消"
    }
    private var brandIcon: NSImage {
        if let url = Bundle.main.url(forResource: "BrandIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }

    private var installer: InstallerContents? {
        guard model.taskProgress == nil, isDiskImage, model.currentDirectory.isEmpty,
              model.searchText.isEmpty else { return nil }
        return InstallerContents(items: rows)
    }

    private var windowContent: some View {
        let contents = installer
        let preparation = iconView ? contents : nil
        let application = model.taskProgress == nil ? (contents?.application.entry ?? selectedApplication) : nil
        return VStack(spacing: 0) {
            if let progress = model.taskProgress {
                ArchiveTaskView(progress: progress,
                                applicationIcon: progress.installation.flatMap { model.diskImageIcons[$0.entry.normalizedPath] },
                                cancel: model.cancelTask, dismiss: model.dismissInstallationResult,
                                retry: model.retryInstallation, openApplication: model.openInstalledApplication)
            } else if model.archiveURL == nil {
                welcomeView
                if hasFeedback { browserFooter(nil, application: nil) }
            } else {
                navigationBar
                if let preparation {
                    installerPage(preparation)
                } else {
                    GeometryReader { geometry in
                        browser(size: geometry.size)
                    }
                }
                browserFooter(preparation, application: application)
            }
        }
        .font(OrzipDesign.TypeStyle.body)
        .overlay(alignment: .top) { Rectangle().fill(OrzipDesign.Palette.rule).frame(height: 1) }
        .background {
            if model.taskProgress == nil { ArchivePreviewKeyHandler(preview: previewSelection) }
        }
        .background {
            if model.taskProgress == nil || model.archiveURL != nil {
                OrzipDesign.Palette.browser.ignoresSafeArea()
                if !reduceTransparency {
                    EllipticalGradient(colors: [OrzipDesign.Palette.violet.opacity(0.075), .clear],
                                       center: .center, endRadiusFraction: 0.55)
                        .allowsHitTesting(false)
                }
            }
        }
        .background { OrzipWindowBackdrop().ignoresSafeArea() }
        .inspector(isPresented: $showsInspector) {
            ArchiveInspector(archive: model.archiveURL, format: model.detectionText,
                             entries: selectedEntries, totalCount: model.allEntries.count,
                             icon: selectedEntries.first.flatMap { model.diskImageIcons[$0.normalizedPath] },
                             close: toggleInspector)
                .inspectorColumnWidth(min: 240, ideal: OrzipDesign.Size.inspector, max: 320)
        }
        .focusedSceneValue(\.orzipActions, OrzipSceneActions(
            open: chooseArchive, create: chooseCreationInputs,
            search: showSearch, inspector: toggleInspector,
            extract: { chooseExtractionDestination() },
            busy: model.busy || model.taskProgress != nil, hasArchive: model.archiveURL != nil))
        .toolbar { windowToolbar }
        .overlay(alignment: .bottomTrailing) {
            if extractionOption.isVisible && !model.busy && model.archiveURL != nil {
                Button {
                    hideExtractionOption()
                    chooseExtractionDestination(layout: .direct)
                } label: {
                    Label(L10n.text("直接解压到所选文件夹…"), systemImage: "folder")
                }
                .buttonStyle(OrzipButtonStyle(.prominent)).controlSize(.large)
                .fixedSize()
                .padding(.bottom, 8)
                .contentShape(Rectangle())
                .background(OrzipPointerRegion { extractionOption.setHovered($0 && !model.busy, in: .option) }.allowsHitTesting(false))
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .bottomTrailing)).combined(with: .offset(y: 8)),
                    removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .bottomTrailing))))
                .padding(.trailing, application == nil ? OrzipDesign.Space.lg : 140)
                .padding(.bottom, 48)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: extractionOption.isVisible)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: OrzipDesign.Size.panelCorner)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(OrzipDesign.Space.sm).allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget, perform: handleDrop)
    }

    private var eventContent: some View {
        windowContent
        .onChange(of: model.preparedPreview?.id) { _, _ in
            if let preview = model.preparedPreview { previewController.show(preview) }
            else { previewController.close() }
        }
        .onDisappear { previewController.close() }
        .onAppear {
            if let first = AppDelegate.pendingOpenURLs.first {
                AppDelegate.pendingOpenURLs = []
                model.open(url: first)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .orzipOpenFiles)) { notification in
            if let urls = notification.object as? [URL], let first = urls.first {
                AppDelegate.pendingOpenURLs = []
                model.open(url: first)
            }
        }
        .onReceive(fileServices.$requests) { _ in
            DispatchQueue.main.async { processNextService() }
        }
        .onChange(of: model.busy) { _, busy in
            if busy { hideExtractionOption() }
            else {
                if !isDiskImage && iconView { model.loadThumbnails() }
                processNextService()
            }
        }
        .onChange(of: model.completedOperation) { _, completion in
            guard let completion, completion.kind == .extraction else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.open([completion.destination], withApplicationAt: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), configuration: configuration) { _, _ in
                DispatchQueue.main.async {
                    if model.completedOperation?.id == completion.id { NSApp.activate(ignoringOtherApps: true) }
                }
            }
        }
        .onChange(of: model.taskProgress?.isResult) { previous, current in
            if previous == true && current == nil { processNextService() }
        }
        .onChange(of: model.passwordPrompt) { _, presented in
            if !presented { DispatchQueue.main.async { processNextService() } }
        }
        .onChange(of: model.errorMessage) { _, message in if message == nil { processNextService() } }
        .onChange(of: model.installationCancelled) { _, cancelled in
            if cancelled { NSApp.terminate(nil) }
        }
        .onChange(of: model.archiveURL) { _, _ in
            hideExtractionOption()
            selectedPaths = Set(model.selectedPath.map { [$0] } ?? [])
            selectionAnchor = model.selectedPath
            keyboardPath = model.selectedPath
            #if DEBUG
            if ProcessInfo.processInfo.environment["ORZIP_UI_HOVER_EXTRACT"] == "1" {
                extractionOption.setHovered(true, in: .button)
            }
            #endif
        }
        .onChange(of: iconView) { _, _ in
            hideExtractionOption()
            browserFocused = true
        }
        .onChange(of: model.currentDirectory) { _, _ in selectedPaths = []; selectionAnchor = nil; keyboardPath = nil }
        .onChange(of: model.searchText) { _, _ in selectedPaths.formIntersection(Set(rows.map(\.id))) }
        .onChange(of: model.selectedPath) { _, path in
            if let path, selectedPaths != [path] { selectedPaths = [path] }
            else if path == nil && selectedPaths.count == 1 { selectedPaths = [] }
        }
        .onChange(of: selectedPaths) { _, paths in
            model.selectedPath = paths.count == 1 ? paths.first : nil
            if paths.isEmpty { keyboardPath = nil; selectionAnchor = nil }
            else if paths.count == 1 && keyboardPath != paths.first {
                keyboardPath = paths.first
                selectionAnchor = paths.first
            }
        }
    }

    var body: some View {
        eventContent
        .alert(L10n.text("输入归档密码"), isPresented: $model.passwordPrompt) {
            SecureField(L10n.text("密码"), text: $model.passwordInput)
            Button(L10n.text("取消"), role: .cancel) { model.cancelPassword() }
            Button(L10n.text("继续")) { model.submitPassword() }
        } message: {
            Text(L10n.text(model.passwordWasRejected ? "密码不正确，请重试。" : "此压缩包需要密码才能继续。"))
        }
        .alert(L10n.text(model.errorTitle), isPresented: errorBinding) {
            Button(L10n.text("好"), role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .alert(L10n.text("是否删除源文件？"), isPresented: $confirmSourceRemoval) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("移到废纸篓"), role: .destructive) {
                _ = model.resolveCompletion(deleteSource: true)
            }
        } message: {
            Text(L10n.format("将“%@”移到废纸篓？", model.archiveName))
        }
        .alert(L10n.text("是否删除源文件？"), isPresented: completionBinding) {
            Button(L10n.text("保留"), role: .cancel) { finishOperation(deleteSource: false) }
            Button(L10n.text("删除"), role: .destructive) { finishOperation(deleteSource: true) }
        } message: {
            Text(L10n.format("操作已完成。是否将“%@”移到废纸篓？选择后将退出 Orzip。", model.completedOperation?.source.lastPathComponent ?? ""))
        }
        .overlay {
            if let completion = model.completedOperation, completion.kind == .installation {
                InstallationCleanupPrompt(source: completion.source,
                                          keep: { finishOperation(deleteSource: false) },
                                          remove: { finishOperation(deleteSource: true) })
            }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    @ToolbarContentBuilder
    private var windowToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button(action: chooseArchive) { Image(systemName: "folder") }
                .help(L10n.text("打开归档（⌘O）")).accessibilityLabel(L10n.text("打开归档"))
                .disabled(model.busy || model.taskProgress != nil)
            Button(action: chooseCreationInputs) { Image(systemName: "plus") }
                .help(L10n.text("新建压缩包（⌘N）")).accessibilityLabel(L10n.text("新建压缩包"))
                .disabled(model.busy || model.taskProgress != nil)
        }
        .unframedToolbarItem()
        ToolbarItem(placement: .principal) {
            Text("Orzip").font(.system(size: 13, weight: .semibold))
        }
        .unframedToolbarItem()
        ToolbarItemGroup(placement: .primaryAction) {
            Button(action: toggleInspector) { Image(systemName: "sidebar.right") }
                .help(L10n.text("显示或隐藏详情（⌥⌘I）")).accessibilityLabel(L10n.text("显示详情"))
            Menu {
                if let progress = model.taskProgress {
                    Button(L10n.text("复制文件名")) { copyName(progress.filename) }
                    if case .installed = progress.state {
                        Button(L10n.text("将源文件移到废纸篓…"), role: .destructive) { confirmSourceRemoval = true }
                    }
                } else {
                    Button(L10n.text("打开归档…"), action: chooseArchive).disabled(model.busy)
                    Button(L10n.text("新建压缩包…"), action: chooseCreationInputs).disabled(model.busy)
                    if model.archiveURL != nil {
                        Divider()
                        Button(L10n.text("查找文件"), action: showSearch).disabled(model.busy)
                        Button(L10n.text("复制文件名")) { copyName(model.archiveName) }
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuIndicator(.hidden).accessibilityLabel(L10n.text("更多操作"))
        }
        .unframedToolbarItem()
    }

    private func copyName(_ name: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }

    private func showSearch() {
        showsSearch = true
        DispatchQueue.main.async { searchFocusRequest += 1 }
    }

    private func hideExtractionOption() { extractionOption.hide() }

    private var completionBinding: Binding<Bool> {
        Binding(get: { model.completedOperation?.kind == .extraction }, set: { _ in })
    }

    private func finishOperation(deleteSource: Bool) {
        guard model.resolveCompletion(deleteSource: deleteSource) else { return }
        if fileServices.requests.isEmpty { NSApp.terminate(nil) }
        else { DispatchQueue.main.async { processNextService() } }
    }

    private func toggleInspector() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsInspector.toggle() }
    }

    private var navigationBar: some View {
        HStack(spacing: 8) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(model.currentDirectory.isEmpty || model.busy).help(L10n.text("上一级"))
            Image(systemName: isDiskImage ? "externaldrive" : "archivebox")
                .font(.system(size: 16)).foregroundStyle(OrzipDesign.Palette.accent)
            Text(verbatim: model.archiveName).lineLimit(1).truncationMode(.middle)
                .help(model.archiveName).frame(minWidth: 40, alignment: .leading)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            Button(L10n.text("根目录")) { navigate(to: "") }.fixedSize()
            if !model.currentDirectory.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        let components = model.currentDirectory.split(separator: "/").map(String.init)
                        ForEach(Array(components.enumerated()), id: \.offset) { index, name in
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            Button(name) { navigate(to: components.prefix(index + 1).joined(separator: "/")) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            if showsSearch {
                NativeSearchField(text: $model.searchText, focusRequest: searchFocusRequest)
                    .frame(minWidth: 95, idealWidth: 180, maxWidth: 200, minHeight: 26, maxHeight: 26)
                Button {
                    model.searchText = ""; showsSearch = false
                } label: { Image(systemName: "xmark") }
                    .help(L10n.text("关闭搜索"))
            }
            HStack(spacing: 4) {
                viewModeButton(icons: true)
                viewModeButton(icons: false)
            }
        }
        .buttonStyle(OrzipButtonStyle(.quiet)).disabled(model.busy)
        .font(.system(size: 13))
        .padding(.horizontal, 14).frame(height: 40)
    }

    private func viewModeButton(icons: Bool) -> some View {
        let active = iconView == icons
        return Button {
            if isDiskImage { diskImageIconView = icons }
            else {
                archiveIconView = icons
                if icons { model.loadThumbnails() }
            }
        } label: {
            Image(systemName: icons ? "square.grid.2x2" : "list.bullet")
                .font(.system(size: 14, weight: .medium)).frame(width: 16, height: 14)
                .foregroundStyle(active ? OrzipDesign.Palette.accent : OrzipDesign.Palette.detail)
        }
        .background(OrzipDesign.Palette.accent.opacity(active ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
        .help(L10n.text(icons ? "切换到缩略图视图" : "切换到列表视图"))
        .accessibilityLabel(L10n.text(icons ? "缩略图视图" : "列表视图"))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func navigate(to path: String) {
        model.currentDirectory = path
        model.selectedPath = nil
        model.searchText = ""
    }

    @ViewBuilder
    private func browser(size: CGSize) -> some View {
        let items = rows
        if items.isEmpty {
            emptyView
        } else {
            ScrollViewReader { proxy in
                Group {
                    if iconView {
                        diskImageGrid(items)
                    } else {
                        ArchiveListView(items: items, columns: BrowserColumns(width: size.width),
                                        sort: $sort, clearSelection: { selectedPaths = [] }) { item, columns in
                            interactiveItem(item) {
                                ArchiveListRow(item: item, columns: columns, icon: model.diskImageIcons[item.id],
                                               sizeText: model.sizeText(item.entry), searching: !model.searchText.isEmpty,
                                               selected: selectedPaths.contains(item.id))
                            }
                        }
                    }
                }
                .focusable().focusEffectDisabled().focused($browserFocused)
                .onKeyPress { press in
                    let columns = iconView ? max(1, Int((size.width - 2 * OrzipDesign.Space.xl + OrzipDesign.Space.lg)
                        / (OrzipDesign.Size.gridItem + OrzipDesign.Space.lg))) : 1
                    return browserKey(press, columns: columns) { proxy.scrollTo($0) }
                }
                .onAppear {
                    if let path = keyboardPath { proxy.scrollTo(path) }
                }
            }
        }
    }

    private func interactiveItem<Content: View>(_ item: ArchiveBrowserItem, @ViewBuilder content: () -> Content) -> some View {
        content()
            .overlay(dragSource(for: item.entry))
            .contextMenu { entryMenu(for: selectedPaths.contains(item.id) ? selectedPaths : [item.id]) }
            .accessibilityAction { openEntry(item.entry) }
    }

    private var welcomeView: some View {
        GeometryReader { geometry in
            let iconSize = min(188, max(132, geometry.size.width * 0.18))
            let dropWidth = min(560, max(420, geometry.size.width * 0.58))
            VStack(spacing: 0) {
                Spacer(minLength: 24)

                Image(nsImage: brandIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .shadow(color: OrzipDesign.Palette.brand.opacity(0.24), radius: 18, y: 8)
                    .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text("Orzip")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(OrzipDesign.Palette.text)
                    Text(L10n.text("文件归档，轻松有序"))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(OrzipDesign.Palette.detail)
                }
                .padding(.top, 14)

                HStack(spacing: 12) {
                    Button(action: chooseArchive) {
                        Label(L10n.text("打开压缩包"), systemImage: "folder")
                    }
                    .buttonStyle(ArchiveActionStyle(primary: true))

                    Button(action: chooseCreationInputs) {
                        Label(L10n.text("创建压缩包"), systemImage: "plus")
                    }
                    .buttonStyle(ArchiveActionStyle())
                }
                .controlSize(.large)
                .padding(.top, 24)

                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.to.line.compact")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(OrzipDesign.Palette.violetText)
                    Text(L10n.text("拖入压缩包或文件到此处"))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(OrzipDesign.Palette.text)
                    Text(L10n.text("支持 ZIP · 7z · RAR · TAR · DMG"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(OrzipDesign.Palette.detail)
                }
                .frame(width: dropWidth, height: 146)
                .background(OrzipDesign.Palette.selection.opacity(isDropTarget ? 0.65 : 0.34),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(OrzipDesign.Palette.violetText.opacity(isDropTarget ? 0.95 : 0.48),
                                      style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L10n.text("拖入压缩包或文件到此处"))
                .accessibilityHint(L10n.text("支持 ZIP · 7z · RAR · TAR · DMG"))
                .padding(.top, 34)

                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, OrzipDesign.Space.xl)
    }

    private var emptyView: some View {
        VStack(spacing: OrzipDesign.Space.md) {
            Image(systemName: model.searchText.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
            Text(L10n.text(model.searchText.isEmpty ? "此归档中没有可显示的项目" : "没有匹配的文件"))
                .font(.headline)
            if !model.searchText.isEmpty {
                Text(model.searchText).foregroundStyle(.secondary).lineLimit(2)
                Button(L10n.text("清除搜索")) { model.searchText = "" }.buttonStyle(OrzipButtonStyle())
            }
        }
        .padding(OrzipDesign.Space.xl).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func browserFooter(_ preparation: InstallerContents?, application: ArchiveEntry?) -> some View {
        HStack(spacing: 12) {
            if model.busy {
                ProgressView().controlSize(.small)
                Text(model.status).lineLimit(1)
            } else {
                if let preparation, !preparation.supportingItems.isEmpty {
                    supportingFiles(preparation.supportingItems)
                } else if model.archiveURL != nil {
                    let count = rows.count
                    Text(selectedPaths.isEmpty ? L10n.format("共 %d 项", count)
                         : L10n.format("共 %d 项 · 已选择 %d 项", count, selectedPaths.count))
                        .monospacedDigit().lineLimit(1)
                }
                if let status = feedbackText {
                    Label(status, systemImage: model.status.hasPrefix("失败") || model.status.hasPrefix("解压部分完成")
                          ? "exclamationmark.circle" : (model.status == "已取消" ? "minus.circle" : "checkmark.circle"))
                        .foregroundStyle(feedbackColor).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if model.archiveURL != nil {
                extractionButton.buttonStyle(ArchiveActionStyle(primary: application == nil)).fixedSize()
                if let application {
                    Button { chooseInstallationDirectory(for: application) } label: {
                        Label(L10n.text("安装应用"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ArchiveActionStyle(primary: true)).fixedSize().disabled(model.busy)
                }
            }
        }
        .font(OrzipDesign.TypeStyle.control).foregroundStyle(OrzipDesign.Palette.detail)
        .padding(.horizontal, OrzipDesign.Space.lg).frame(height: 52)
        .overlay(alignment: .top) { Rectangle().fill(OrzipDesign.Palette.rule).frame(height: 1) }
    }

    @ViewBuilder private func supportingFiles(_ items: [ArchiveBrowserItem]) -> some View {
        if let first = items.first {
            Button { openEntry(first.entry) } label: {
                HStack(spacing: 6) {
                    BrowserIcon(item: first, image: model.diskImageIcons[first.id], size: 18)
                    Text(first.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .buttonStyle(OrzipButtonStyle(.quiet)).help(first.name)
            .modifier(BrowserHighlight(selected: selectedPaths.contains(first.id)))
            .overlay(dragSource(for: first.entry, openOnClick: true))
            .contextMenu { entryMenu(for: [first.id]) }
            if items.count > 1 {
                Menu("+\(items.count - 1)") {
                    ForEach(items.dropFirst()) { item in Button(item.name) { openEntry(item.entry) } }
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L10n.text("其他文件"))
            }
        }
    }

    private var feedbackColor: Color {
        if model.status.hasPrefix("失败") { return Color(nsColor: .systemRed) }
        if model.status.hasPrefix("解压部分完成") { return Color(nsColor: .systemOrange) }
        if model.status == "已取消" { return .secondary }
        return OrzipDesign.Palette.success
    }

    private var feedbackText: String? {
        if model.status.hasPrefix("解压完成") { return L10n.text("解压完成") }
        if model.status.hasPrefix("解压部分完成") { return L10n.text("部分项目未完成") }
        if model.status.hasPrefix("已创建") { return L10n.text("压缩包已创建") }
        if model.status.hasPrefix("安装完成") { return L10n.text("安装完成") }
        if model.status.hasPrefix("失败") { return L10n.text("操作未完成") }
        if model.status == "已取消" { return L10n.text("已取消") }
        return nil
    }

    private func installerPage(_ contents: InstallerContents) -> some View {
        let app = contents.application
        return InstallerPreparationView(name: contents.name, icon: model.diskImageIcons[app.id],
            selected: browserFocused && selectedPaths.contains(app.id),
            source: dragSource(for: app.entry),
            canAccept: { model.applicationForDrop($0) == app.entry },
            install: installDroppedApplication,
            installAction: { chooseInstallationDirectory(for: app.entry) })
            .contextMenu { entryMenu(for: [app.id]) }
            .disabled(model.busy)
            .focusable().focusEffectDisabled().focused($browserFocused)
            .onKeyPress { browserKey($0, columns: 1) }
    }

    private var extractionButton: some View {
        Button { chooseExtractionDestination() } label: {
            Label(L10n.text("全部解压…"), systemImage: "archivebox")
        }
        .disabled(model.busy)
        .help(L10n.text("默认解压到同名文件夹；悬停可选择直接解压（⌘E）"))
        .background(OrzipPointerRegion { extractionOption.setHovered($0 && !model.busy, in: .button) }.allowsHitTesting(false))
        .contextMenu {
            Button(L10n.text("解压到同名文件夹…")) { chooseExtractionDestination() }
            Button(L10n.text("直接解压到所选文件夹…")) { chooseExtractionDestination(layout: .direct) }
        }
    }

    private func diskImageGrid(_ items: [ArchiveBrowserItem]) -> some View {
        let isRoot = model.currentDirectory.isEmpty && model.searchText.isEmpty
        let shortcut = isRoot ? model.applicationsShortcutName : nil
        let background = isRoot ? model.diskImageBackground : nil
        return ScrollView(.vertical) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: OrzipDesign.Size.gridItem, maximum: 180), spacing: OrzipDesign.Space.lg)], spacing: OrzipDesign.Space.lg) {
                ForEach(items) { row in
                    interactiveItem(row) { diskImageItem(row) }
                }
                if let shortcut { applicationsDropTarget(shortcut) }
            }
            .padding(OrzipDesign.Space.xl)
            .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
            .background(alignment: .top) {
                if let background {
                    Image(nsImage: background).resizable().scaledToFit().allowsHitTesting(false)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { selectedPaths = [] })
    }

    private func browserKey(_ press: KeyPress, columns: Int, reveal: (String) -> Void = { _ in }) -> KeyPress.Result {
        if press.modifiers.contains(.command), press.characters.lowercased() == "a" {
            selectedPaths = Set(rows.map(\.id)); return .handled
        }
        let delta: Int
        switch press.key {
        case .leftArrow: delta = -1
        case .rightArrow: delta = 1
        case .upArrow: delta = -columns
        case .downArrow: delta = columns
        case .escape: selectedPaths = []; return .handled
        case .return:
            if let entry = selectedEntries.first, selectedEntries.count == 1 { openEntry(entry) }
            return .handled
        default: return .ignored
        }
        if let next = ArchiveBrowserItem.movedPath(in: rows, current: keyboardPath, delta: delta) {
            selectItem(next, extending: press.modifiers.contains(.shift), toggling: false)
            reveal(next)
        }
        return .handled
    }

    private func applicationsDropTarget(_ name: String) -> some View {
        let iconSize = OrzipDesign.Size.gridIcon
        let shape = RoundedRectangle(cornerRadius: OrzipDesign.Size.corner)
        return Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications")) } label: {
            VStack(spacing: OrzipDesign.Space.sm) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: "/Applications"))
                    .resizable().scaledToFit().frame(width: iconSize, height: iconSize)
                    .overlay(alignment: .bottomLeading) {
                        Image(systemName: "arrow.turn.up.right")
                            .font(.system(size: max(9, iconSize * 0.12), weight: .semibold))
                            .padding(max(3, iconSize * 0.045))
                            .background(.regularMaterial, in: Circle())
                            .accessibilityHidden(true)
                    }
                Text(name).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.center)
                Text(L10n.text("拖到这里安装")).font(OrzipDesign.TypeStyle.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: OrzipDesign.Size.gridItem)
            .background(isApplicationsDropTarget ? OrzipDesign.Palette.selection : .clear, in: shape)
            .overlay(shape.stroke(isApplicationsDropTarget ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(OrzipButtonStyle(.tile))
        .help(L10n.text("将应用拖到这里安装；点击可在访达中打开"))
        .accessibilityLabel(name)
        .accessibilityHint(L10n.text("将应用拖到这里安装；点击可在访达中打开"))
        .overlay(NativeApplicationDropTarget(canAccept: { data in
            !model.busy && model.applicationsShortcutName != nil && model.applicationForDrop(data) != nil
        }, install: installDroppedApplication, targeted: { isApplicationsDropTarget = $0 }))
    }

    private func diskImageItem(_ row: ArchiveBrowserItem) -> some View {
        VStack(spacing: OrzipDesign.Space.sm) {
            BrowserIcon(item: row, image: model.diskImageIcons[row.id], size: OrzipDesign.Size.gridIcon)
            Text(row.name).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: OrzipDesign.Size.gridItem)
        .font(.system(size: 14)).foregroundStyle(OrzipDesign.Palette.text)
        .modifier(BrowserHighlight(selected: selectedPaths.contains(row.id)))
        .accessibilityElement(children: .combine).accessibilityLabel(row.name)
        .accessibilityAddTraits(.isButton)
    }

    private func selectItem(_ path: String, extending: Bool, toggling: Bool) {
        keyboardPath = path
        if extending, let anchor = selectionAnchor {
            selectedPaths = ArchiveBrowserItem.selectionRange(in: rows, anchor: anchor, target: path)
        } else if toggling {
            if !selectedPaths.insert(path).inserted { selectedPaths.remove(path) }
            selectionAnchor = path
        } else { selectedPaths = [path]; selectionAnchor = path }
    }

    private func openEntry(_ entry: ArchiveEntry) {
        keyboardPath = entry.normalizedPath
        selectedPaths = [entry.normalizedPath]
        model.selectedPath = entry.normalizedPath
        if BrowserProjection.isApplication(entry) { chooseInstallationDirectory(for: entry) }
        else if InstallerPackage.matches(entry, in: model.archiveURL) { model.openInstallerPackage(entry) }
        else if entry.isDirectory { model.enter(entry) }
        else { model.preview(entry) }
    }

    private func previewSelection() {
        guard let entry = selectedEntries.first(where: { !$0.isDirectory }) else { return }
        model.preview(entry)
    }

    private func dragProviders(for entry: ArchiveEntry) -> [ArchiveFilePromise] {
        let entries = selectedPaths.contains(entry.normalizedPath) ? selectedEntries : [entry]
        return model.dragProviders(for: entries)
    }

    private func dragSource(for entry: ArchiveEntry, openOnClick: Bool = false) -> NativeArchiveDragSource {
        NativeArchiveDragSource(
            providers: { dragProviders(for: entry) },
            preview: { model.diskImageIcons[entry.normalizedPath] },
            select: { modifiers, preparingDrag in
                browserFocused = true
                if preparingDrag && modifiers.intersection([.command, .shift]).isEmpty && selectedPaths.contains(entry.normalizedPath) { return }
                selectItem(entry.normalizedPath, extending: modifiers.contains(.shift), toggling: modifiers.contains(.command))
            },
            open: { openEntry(entry) }, openOnClick: openOnClick)
    }

    @ViewBuilder
    private func entryMenu(for paths: Set<String>) -> some View {
        if !paths.isEmpty {
            let entries = ArchiveBrowserItem.selectedEntries(in: rows, selection: paths)
            if entries.count == 1, let entry = entries.first {
                if BrowserProjection.isApplication(entry) {
                    Button(L10n.text("安装应用…")) { openEntry(entry) }.disabled(model.busy)
                } else if InstallerPackage.matches(entry, in: model.archiveURL) {
                    Button(L10n.text("打开")) { openEntry(entry) }.disabled(model.busy)
                } else if entry.isDirectory {
                    Button(L10n.text("打开文件夹")) { openEntry(entry) }.disabled(model.busy)
                } else if entry.kind == .file {
                    Button(L10n.text("打开")) { model.openDocument(entry) }.disabled(model.busy)
                }
            }
            if let entry = entries.first(where: { !$0.isDirectory }) {
                Button(L10n.text("预览")) { model.preview(entry) }.disabled(model.busy)
            }
            Divider()
            Button(L10n.text("解压所选项目…")) {
                chooseExtractionDestination(selection: Array(paths))
            }.disabled(model.busy)
            Button(L10n.text("显示信息")) { selectedPaths = paths; showsInspector = true }
            Button(L10n.text("复制项目路径")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(paths.sorted().joined(separator: "\n"), forType: .string)
            }
        }
    }

    private func installDroppedApplication(_ data: Data) {
        guard !model.busy, let application = model.acceptApplicationDrop(data) else { return }
        model.selectedPath = application.normalizedPath
        model.install(application: application, to: URL(fileURLWithPath: "/Applications"))
    }

    private func chooseInstallationDirectory(for application: ArchiveEntry) {
        guard !model.busy else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("选择安装目录")
        panel.prompt = L10n.text("安装")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let directory = panel.url { model.install(application: application, to: directory) }
    }

    // MARK: Existing file operations and service routing
    private func processNextService() {
        guard !handlingService, !model.busy, model.taskProgress == nil, !model.passwordPrompt, !model.installationCancelled, model.errorMessage == nil, model.completedOperation == nil,
              !fileServices.requests.isEmpty else { return }
        handlingService = true
        defer {
            handlingService = false
            if !fileServices.requests.isEmpty && !model.busy {
                DispatchQueue.main.async { processNextService() }
            }
        }
        guard let request = fileServices.takeNext(), let first = request.urls.first else { return }
        NSApp.activate(ignoringOtherApps: true)
        do {
            switch request.action {
            case .browseArchive:
                model.open(url: first)
            case .sendToOrzip:
                if request.urls.count == 1 && FileServiceRequest.isArchive(first) { model.open(url: first) }
                else { promptCreate(inputs: request.urls, revealResult: true) }
            case .compressDefault:
                if let output = FileServiceRequest.quickArchiveURL(for: request.urls) {
                    model.create(output: output, inputs: request.urls, revealResult: true)
                }
            case .compressConfigured:
                promptCreate(inputs: request.urls, revealResult: true)
            case .extractHere, .extractTo:
                var destination = request.destination
                if request.action == .extractTo && destination == nil {
                    let panel = NSOpenPanel()
                    panel.title = L10n.text("选择解压目标目录")
                    panel.prompt = L10n.text("解压")
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.directoryURL = first.deletingLastPathComponent()
                    guard panel.runModal() == .OK, let chosen = panel.url else { return }
                    destination = chosen
                }
                let pending = try request.urls.dropFirst().map {
                    try FileServiceRequest(action: .extractHere, urls: [$0], destination: destination)
                }
                fileServices.prepend(pending)
                model.openAndExtract(url: first, to: destination ?? first.deletingLastPathComponent())
            }
        } catch {
            model.errorMessage = (error as? OrzipError)?.message ?? error.localizedDescription
        }
    }

    private func chooseArchive() {
        guard !model.busy else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("打开归档")
        panel.prompt = L10n.text("打开")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.open(url: url)
        }
    }

    private func chooseExtractionDestination(layout: ExtractionLayout = .namedFolder, selection: [String]? = nil) {
        guard !model.busy, let archive = model.archiveURL else { return }
        hideExtractionOption()
        let panel = NSOpenPanel()
        if selection != nil {
            panel.title = L10n.text("解压所选项目…")
            panel.message = L10n.text("将所选项目解压到此文件夹，同名项目自动重命名。")
        } else {
            panel.title = L10n.text(layout == .namedFolder ? "选择解压目标目录（创建同名文件夹）" : "直接解压到所选文件夹")
            panel.message = L10n.text(layout == .namedFolder ? "将在所选位置创建压缩包同名文件夹。" : "将归档内的文件和文件夹直接放入所选位置。")
        }
        panel.directoryURL = archive.deletingLastPathComponent()
        panel.prompt = L10n.text("解压")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            if let selection { model.extractSelection(selection, to: url) }
            else { model.extract(to: url, layout: layout) }
        }
    }

    private func chooseCreationInputs() {
        guard !model.busy else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("选择要压缩的文件或文件夹")
        panel.prompt = L10n.text("下一步")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            promptCreate(inputs: panel.urls)
        }
    }

    private func promptCreate(inputs: [URL], revealResult: Bool = false) {
        guard !inputs.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = L10n.text("保存压缩包")
        panel.prompt = L10n.text("创建")
        panel.nameFieldStringValue = defaultArchiveName(for: inputs)
        if let zip = UTType(filenameExtension: "zip") {
            panel.allowedContentTypes = [zip]
        }
        if panel.runModal() == .OK, var url = panel.url {
            if url.pathExtension.lowercased() != "zip" {
                url = url.appendingPathExtension("zip")
            }
            model.create(output: url, inputs: inputs, revealResult: revealResult)
        }
    }

    private func defaultArchiveName(for inputs: [URL]) -> String {
        if inputs.count == 1, let first = inputs.first {
            return "\(first.deletingPathExtension().lastPathComponent).zip"
        }
        return "Archive.zip"
    }

    // MARK: - Drag & drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !model.busy, model.taskProgress == nil, !providers.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []

        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            guard !urls.isEmpty else { return }
            if urls.count == 1, isArchive(urls[0]) {
                model.open(url: urls[0])
            } else {
                promptCreate(inputs: urls)
            }
        }
        return true
    }

    private func isArchive(_ url: URL) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath else { return false }
        return FormatDetector.classifyExtension(url.lastPathComponent) != nil
    }
}


private extension ToolbarContent {
    @ToolbarContentBuilder
    func unframedToolbarItem() -> some ToolbarContent {
        if #available(macOS 26.0, *) { self.sharedBackgroundVisibility(.hidden) }
        else { self }
    }
}
