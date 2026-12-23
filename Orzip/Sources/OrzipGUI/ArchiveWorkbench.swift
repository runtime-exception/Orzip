import Foundation
@preconcurrency import OrzipKit
import AppKit
import Combine
import UniformTypeIdentifiers
import ImageIO

/// Captures pipeline output (summary line / diagnostics) so the GUI can show it.
final class BufferOutput: TextOutput, @unchecked Sendable {
    private(set) var text = ""
    func write(_ text: String) {
        self.text += text
    }
}

/// Observable bridge between SwiftUI and OrzipKit. All archive work runs off the main thread;
/// UI state is updated on the main queue.
@MainActor
final class ArchiveWorkbench: ObservableObject {
    @Published var archiveURL: URL?
    @Published var detectionText: String = ""
    @Published var entries: [ArchiveEntry] = []
    @Published var allEntries: [ArchiveEntry] = [] { didSet { cachedRows = nil } }
    @Published var searchText: String = "" { didSet { cachedRows = nil } }
    @Published var diskImageIcons: [String: NSImage] = [:]
    @Published var diskImageDisplayNames: [String: String] = [:] { didSet { cachedRows = nil } }
    @Published var diskImageBackground: NSImage?
    @Published var applicationsShortcutName: String?
    static let applicationDragType = UTType(exportedAs: "com.orzip.archive-application", conformingTo: .data).identifier
    private var dragSession = UUID()
    private struct ApplicationDrag: Codable {
        let session: UUID
        let archive: String
        let path: String
        var offerID: UUID? = nil
    }

    func applicationDragData(for entry: ArchiveEntry, offerID: UUID? = nil) -> Data? {
        guard !busy, let archiveURL, ["dmg", "iso"].contains(archiveURL.pathExtension.lowercased()),
              applications.contains(entry) else { return nil }
        return try? JSONEncoder().encode(ApplicationDrag(session: dragSession, archive: archiveURL.path, path: entry.normalizedPath, offerID: offerID))
    }

    func applicationForDrop(_ data: Data) -> ArchiveEntry? {
        guard !busy, let archiveURL, ["dmg", "iso"].contains(archiveURL.pathExtension.lowercased()), data.count < 16_384,
              let drag = try? JSONDecoder().decode(ApplicationDrag.self, from: data),
              drag.session == dragSession, drag.archive == archiveURL.path else { return nil }
        return applications.first { $0.normalizedPath == drag.path }
    }

    func acceptApplicationDrop(_ data: Data) -> ArchiveEntry? {
        guard data.count < 16_384,
              let drag = try? JSONDecoder().decode(ApplicationDrag.self, from: data) else { return nil }
        // The internal target consumed this drop even if installation is rejected
        // (another window, changed archive or busy state). No Finder writer will follow.
        if let offerID = drag.offerID { ArchiveFilePromise.acceptInternalDrop(offerID) }
        return applicationForDrop(data)
    }

    func applicationDragProvider(for entry: ArchiveEntry) -> NSItemProvider {
        guard let data = applicationDragData(for: entry) else { return NSItemProvider() }
        selectedPath = entry.normalizedPath
        status = "将 \(entry.basename) 拖到 Applications 文件夹以安装"
        let provider = NSItemProvider(item: data as NSData, typeIdentifier: Self.applicationDragType)
        provider.suggestedName = entry.basename
        return provider
    }
    @Published var passwordInput = ""
    @Published var passwordPrompt = false
    @Published var passwordWasRejected = false
    private var password = ""
    private var memberSession: ArchiveMemberSession?
    private var thumbnailSession: ArchiveMemberSession?
    private let launchInstallerPackage: InstallerPackage.Launcher
    @Published var preparedPreview: PreparedArchivePreview?
    private enum PendingOperation {
        case open(URL)
        case extract(URL)
        case install(ArchiveEntry, URL)
        case preview(ArchiveEntry)
        case openDocument(ArchiveEntry)
        case extractSelection([String], URL)
        case prepareDrag([ArchiveEntry])
    }
    private var pendingOperation: PendingOperation?
    private var serviceExtractionDestination: URL?

    init(launchInstallerPackage: @escaping InstallerPackage.Launcher = InstallerPackage.open) {
        self.launchInstallerPackage = launchInstallerPackage
    }

    func submitPassword() {
        guard let operation = pendingOperation else { return }
        let input = passwordInput
        passwordInput = ""
        pendingOperation = nil
        passwordPrompt = false
        if case .open(let url) = operation {
            openAttempt(url: url, password: input)
            return
        }
        password = input
        do { memberSession = try memberSession?.replacingPassword(password) }
        catch { fail(error); return }
        switch operation {
        case .open: break
        case .extract(let directory): extract(to: directory, layout: .direct)
        case .install(let application, let directory): install(application: application, to: directory)
        case .preview(let entry): preview(entry)
        case .openDocument(let entry): openDocument(entry)
        case .extractSelection(let paths, let directory): extractSelection(paths, to: directory)
        case .prepareDrag(let entries): prepareDrag(entries)
        }
    }

    func cancelPassword() {
        pendingOperation = nil
        serviceExtractionDestination = nil
        passwordInput = ""
        passwordPrompt = false
        status = "已取消"
    }

    private func handleFailure(_ error: Error, retry: PendingOperation, archive: URL, openingPassword: String? = nil) {
        if let failure = error as? OrzipError, failure.code == .password,
           !["dmg", "iso"].contains(archive.pathExtension.lowercased()) {
            busy = false
            if case .open = retry {
                passwordWasRejected = !(openingPassword ?? "").isEmpty
            } else {
                passwordWasRejected = !password.isEmpty
                password = ""
            }
            passwordInput = ""
            pendingOperation = retry
            status = "需要归档密码"
            passwordPrompt = true
        } else {
            fail(error)
        }
    }
    @Published var status: String = "拖入归档开始，或拖入文件创建压缩包"
    @Published var busy: Bool = false
    @Published private(set) var taskProgress: ArchiveTaskProgress?
    private var activeTask: ArchiveOperationControl?
    var operationProgress: ApplicationCopyProgress? {
        guard taskProgress?.phase == .installing, let transfer = taskProgress?.transfer else { return nil }
        return ApplicationCopyProgress(copiedBytes: transfer.bytes, totalBytes: transfer.total)
    }
    @Published var errorTitle = "操作失败"
    @Published var errorMessage: String?
    @Published var completedOperation: ArchiveOperationCompletion?
    @Published var installationCancelled = false


    @Published var currentDirectory: String = "" { didSet { cachedRows = nil } }
    @Published var selectedPath: String?

    var filteredEntries: [ArchiveEntry] {
        BrowserProjection.items(allEntries, directory: currentDirectory, query: searchText, displayNames: diskImageDisplayNames)
    }

    // Selection, focus and thumbnail changes should not rescan an entire package manifest.
    private var cachedRows: (sort: BrowserSort, items: [ArchiveBrowserItem])?

    func browserRows(sortedBy sort: BrowserSort) -> [ArchiveBrowserItem] {
        if let cachedRows, cachedRows.sort == sort { return cachedRows.items }
        let items = sort.sorted(filteredEntries.map { entry in
            ArchiveBrowserItem(entry: entry, displayName: diskImageDisplayNames[entry.normalizedPath])
        })
        cachedRows = (sort, items)
        return items
    }

    var applications: [ArchiveEntry] { BrowserProjection.applications(allEntries) }

    var selectedApplication: ArchiveEntry? {
        if let selectedPath { return applications.first { $0.normalizedPath == selectedPath } }
        return applications.count == 1 ? applications.first : nil
    }

    func enter(_ entry: ArchiveEntry) {
        guard entry.isDirectory, !BrowserProjection.isApplication(entry) else { return }
        currentDirectory = entry.normalizedPath
        selectedPath = nil
        searchText = ""
    }

    func goBack() {
        currentDirectory = currentDirectory.split(separator: "/").dropLast().joined(separator: "/")
        selectedPath = nil
        searchText = ""
    }

    var archiveName: String {
        archiveURL?.lastPathComponent ?? "未打开归档"
    }

    private func beginTask(_ progress: ArchiveTaskProgress) -> ArchiveOperationControl {
        busy = true
        taskProgress = progress
        status = progress.title
        let control = ArchiveOperationControl { [weak self] in
            DispatchQueue.main.async { self?.taskProgress?.state = .publishing }
        }
        activeTask = control
        return control
    }

    func cancelTask() {
        guard activeTask?.cancel() == true else { return }
        taskProgress?.state = .cancelling
    }

    /// Only accept the result after the worker has released mounts and staging files.
    private func finishTask(_ control: ArchiveOperationControl, result: ArchiveTaskProgress.State? = nil) -> Bool {
        guard activeTask === control else { return false }
        activeTask = nil
        if let result, !control.isCancelled {
            taskProgress?.state = result
        } else {
            taskProgress = nil
        }
        busy = false
        if control.isCancelled {
            serviceExtractionDestination = nil
            status = "已取消"
            return false
        }
        return true
    }

    // MARK: - list

    func open(url: URL) {
        guard !busy else { return }
        dismissInstallationResult()
        dragSession = UUID()
        installationCancelled = false
        preparedPreview = nil
        pendingOperation = nil
        serviceExtractionDestination = nil
        openAttempt(url: url)
    }

    func openAndExtract(url: URL, to destination: URL) {
        guard !busy else { return }
        open(url: url)
        if busy { serviceExtractionDestination = destination }
    }

    private func openAttempt(url: URL, password: String? = nil) {
        guard !busy else { return }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            fail("无法读取归档：\(url.path)")
            return
        }
        let initial = ArchiveTaskProgress.opening(url)
        let control = beginTask(initial)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try control.checkCancellation()
                let detection = try FormatDetector.detect(archiveURL: url)
                var progress = initial
                progress.phase = .opening(detection.format)
                // Overall progress is phase-weighted. Byte estimates only describe
                // the current pass over the file, never the mount or directory walk.
                var nextUpdate = 0.0
                func report(_ fraction: Double, entries: Int? = nil, milestone: Bool = false) {
                    let now = ProcessInfo.processInfo.systemUptime
                    guard milestone || now >= nextUpdate else { return }
                    nextUpdate = now + 0.08
                    progress.fraction = fraction
                    progress.entries = entries
                    DispatchQueue.main.async { [progress] in
                        guard self.activeTask === control, !control.isCancelled else { return }
                        self.taskProgress = progress
                    }
                }
                let readStart = ProcessInfo.processInfo.systemUptime
                let members = try ArchiveMemberSession(archive: url, password: password) { bytes, size in
                    try control.checkCancellation()
                    let transfer = ArchiveTaskProgress.Transfer(bytes: bytes, total: size, start: readStart)
                    progress.transfer = transfer
                    report(0.4 * transfer.fraction)
                }
                try control.checkCancellation()
                report(0.4, milestone: true)
                let dependencies = EngineDependencies(operation: control)
                let provider = EngineProvider(dependencies: dependencies)
                try provider.preflight(for: detection)
                let engine = try provider.makeEngine(for: detection, archive: url)
                var list: [ArchiveEntry] = []
                var icons: [String: NSImage] = [:]
                var displayNames: [String: String] = [:]
                var background: NSImage?
                var shortcutName: String?
                func scanned(_ fraction: Double, _ count: Int) {
                    report(0.45 + 0.5 * fraction, entries: count)
                }
                if let disk = engine as? DiskImageEngine {
                    try disk.listEntries(archive: url, password: password, onMounted: { mount in
                        report(0.45, entries: 0, milestone: true)
                        let fm = FileManager.default
                        shortcutName = disk.applicationsShortcutName(in: mount)
                        if let names = try? fm.contentsOfDirectory(atPath: mount.path) {
                            for name in names where name.lowercased().hasSuffix(".app") {
                                try control.checkCancellation()
                                let item = mount.appendingPathComponent(name)
                                guard (try? fm.attributesOfItem(atPath: item.path)[.type]) as? FileAttributeType == .typeDirectory else { continue }
                                icons[name] = ApplicationIconLoader.load(application: item)
                                displayNames[name] = ApplicationIconLoader.displayName(application: item)
                            }
                            background = DiskImagePresentation.background(in: mount, rootNames: names)
                        }
                    }, scanProgress: scanned, emit: { try control.checkCancellation(); list.append($0) })
                } else if let zip = engine as? ZipEngine {
                    try zip.listEntries(archive: url, progress: scanned) { entry in
                        try control.checkCancellation()
                        list.append(entry)
                    }
                } else {
                    try engine.listEntries(archive: url, password: password) { entry in
                        try control.checkCancellation()
                        list.append(entry)
                        report(0.45, entries: list.count)
                    }
                }
                try control.checkCancellation()
                report(0.95, entries: list.count, milestone: true)
                let verificationStart = ProcessInfo.processInfo.systemUptime
                try members.validateSource { bytes, size in
                    try control.checkCancellation()
                    progress.phase = .verifying
                    let transfer = ArchiveTaskProgress.Transfer(bytes: bytes, total: size, start: verificationStart)
                    progress.transfer = transfer
                    report(0.95 + 0.04 * transfer.fraction, milestone: bytes == size)
                }
                try control.checkCancellation()
                let applications = BrowserProjection.applications(list)
                try control.checkCancellation()
                let topLevelCount = BrowserProjection.items(list).count
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    self.password = password ?? ""
                    self.thumbnailSession = nil
                    self.archiveURL = url
                    self.memberSession = members
                    self.diskImageIcons = icons
                    self.diskImageDisplayNames = displayNames
                    self.diskImageBackground = background
                    self.applicationsShortcutName = shortcutName
                    self.detectionText = detection.displayName
                    self.allEntries = list
                    self.entries = list
                    self.currentDirectory = ""
                    self.searchText = ""
                    self.selectedPath = applications.count == 1 ? applications.first?.normalizedPath : nil
                    self.status = "\(detection.displayName) · \(topLevelCount) 个顶层项目"
                    if let destination = self.serviceExtractionDestination {
                        self.serviceExtractionDestination = nil
                        self.extract(to: destination, layout: .direct)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    self.handleFailure(error, retry: .open(url), archive: url, openingPassword: password)
                }
            }
        }
    }

    // MARK: - Preview and file promises

    func loadThumbnails() {
        guard let session = memberSession, thumbnailSession !== session else { return }
        let images = allEntries.filter { entry in
            entry.kind == .file && !entry.isEncrypted &&
            ["png", "jpg", "jpeg", "gif", "tif", "tiff", "heic", "heif", "webp", "bmp"].contains(URL(fileURLWithPath: entry.basename).pathExtension.lowercased())
        }
        guard !images.isEmpty else { return }
        thumbnailSession = session
        DispatchQueue.global(qos: .utility).async {
            for entry in images {
                guard let url = try? session.fileURL(for: entry.normalizedPath),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 256
                      ] as CFDictionary) else { continue }
                let thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                DispatchQueue.main.async {
                    guard self.memberSession === session else { return }
                    self.diskImageIcons[entry.normalizedPath] = thumbnail
                }
            }
        }
    }

    private func currentMemberSession() throws -> ArchiveMemberSession {
        guard let archiveURL else { throw OrzipError(.ioError, subject: "", message: "请先打开归档。") }
        if let memberSession { return memberSession }
        let session = try ArchiveMemberSession(archive: archiveURL, password: password.isEmpty ? nil : password)
        memberSession = session
        return session
    }

    func preview(_ entry: ArchiveEntry) {
        guard !busy, !passwordPrompt, !entry.isDirectory, let archive = archiveURL else { return }
        prepareMember(entry, archive: archive, action: .preview(entry))
    }

    func openDocument(_ entry: ArchiveEntry) {
        guard !busy, !passwordPrompt, entry.kind == .file, let archive = archiveURL else { return }
        prepareMember(entry, archive: archive, action: .openDocument(entry))
    }

    func openInstallerPackage(_ entry: ArchiveEntry) {
        guard !busy, !passwordPrompt, InstallerPackage.matches(entry, in: archiveURL) else { return }
        do {
            let session = try currentMemberSession()
            busy = true
            status = L10n.text("正在打开安装包…")
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try InstallerPackage.stage(entry, from: session) }
                DispatchQueue.main.async {
                    switch result {
                    case .success(let package):
                        self.launchInstallerPackage(package) { error in
                            if let error { self.fail(error) }
                            else {
                                self.busy = false
                                self.status = ""
                            }
                        }
                    case .failure(let error): self.fail(error)
                    }
                }
            }
        } catch { fail(error) }
    }

    private func prepareDrag(_ entries: [ArchiveEntry]) {
        guard let entry = entries.first, let archive = archiveURL else { return }
        prepareMember(entry, archive: archive, action: .prepareDrag(entries))
    }

    private func prepareMember(_ entry: ArchiveEntry, archive: URL, action: PendingOperation) {
        do {
            let session = try currentMemberSession()
            busy = true
            switch action {
            case .openDocument: status = L10n.text("正在打开文件…")
            case .prepareDrag: status = L10n.text("正在准备拖出内容…")
            default: status = L10n.text("正在准备预览…")
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let url: URL
                    if case .openDocument = action {
                        // Never hand the archive cache to an editor. Only open an independent document copy.
                        url = try session.documentCopy(for: entry.normalizedPath)
                        guard !FileManager.default.isExecutableFile(atPath: url.path) else {
                            throw OrzipError(.unsafePath, subject: entry.basename, message: L10n.text("请先解压此项目再打开。"))
                        }
                    } else {
                        url = try session.fileURL(for: entry.normalizedPath)
                    }
                    DispatchQueue.main.async {
                        self.busy = false
                        if case .openDocument = action {
                            self.status = ""
                            if !NSWorkspace.shared.open(url) { self.fail(L10n.text("未找到可打开此文件的应用。")) }
                        } else if case .preview = action {
                            self.preparedPreview = PreparedArchivePreview(url: url, title: entry.basename, session: session)
                            self.status = "预览：\(entry.basename)"
                        } else { self.status = "内容已准备好，请再次拖出所选项目。" }
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.handleFailure(error, retry: action, archive: archive)
                    }
                }
            }
        } catch { fail(error) }
    }

    func dragProviders(for entries: [ArchiveEntry]) -> [ArchiveFilePromise] {
        guard !busy, !passwordPrompt, !entries.isEmpty, let archive = archiveURL else { return [] }
        if password.isEmpty && allEntries.contains(where: \.isEncrypted) {
            prepareDrag(entries)
            return []
        }
        do {
            let session = try currentMemberSession()
            let offerID = UUID()
            return ArchiveFilePromise.makeProviders(entries: entries, session: session, offerID: offerID,
                applicationData: { self.applicationDragData(for: $0, offerID: offerID) }, onError: { [weak self] error in
                    guard let self, self.archiveURL == archive else { return }
                    self.handleFailure(error, retry: .prepareDrag(entries), archive: archive)
                })
        } catch { fail(error); return [] }
    }

    // MARK: - extract

    func extractSelection(_ paths: [String], to directory: URL) {
        guard let archive = archiveURL, !busy, !passwordPrompt, !paths.isEmpty else { return }
        do {
            let session = try currentMemberSession()
            let control = beginTask(.init(phase: .extracting, filename: archive.lastPathComponent))
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try session.extractSelection(paths, into: directory, control: control) }
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    switch result {
                    case .success: self.status = "解压完成"
                    case .failure(let error):
                        self.handleFailure(error, retry: .extractSelection(paths, directory), archive: archive)
                    }
                }
            }
        } catch { fail(error) }
    }

    func extract(to parent: URL, layout: ExtractionLayout = .namedFolder) {
        guard let archive = archiveURL, !busy, completedOperation == nil else { return }
        let directory = layout.destination(for: archive, in: parent)
        let snapshot: ArchiveSourceSnapshot
        do { snapshot = try ArchiveSourceSnapshot(archive) }
        catch { fail(error); return }
        let control = beginTask(.init(phase: .extracting, filename: archive.lastPathComponent))
        let options = ExtractionOptions(conflict: .rename,
                                        stripAuxiliary: true,
                                        password: password.isEmpty ? nil : password)
        let stdout = BufferOutput()
        let stderr = BufferOutput()
        let dependencies = EngineDependencies(operation: control)

        DispatchQueue.global(qos: .userInitiated).async {
            let reporter = Reporter(stdout: stdout, stderr: stderr)
            do {
                let pipeline = ExtractionPipeline(dependencies: dependencies, reporter: reporter)
                let code = try pipeline.run(archivePath: archive.path,
                                            destinationPath: directory.path,
                                            options: options)
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    let summary = stdout.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if code == .ok {
                        self.status = "解压完成：\(summary.isEmpty ? directory.path : summary)"
                        self.completedOperation = ArchiveOperationCompletion(source: archive, destination: directory,
                            kind: .extraction, sourceSnapshot: snapshot)
                    } else {
                        self.status = "解压部分完成（退出码 \(code.rawValue)）：\(summary)"
                    }
                    if code != .ok && !stderr.text.isEmpty {
                        self.errorMessage = stderr.text
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    self.handleFailure(error, retry: .extract(directory), archive: archive)
                }
            }
        }
    }

    func install(application: ArchiveEntry, to directory: URL,
                 confirmReplacement: (@MainActor (ApplicationReplacement) -> Bool)? = nil) {
        guard let archive = archiveURL, !busy, completedOperation == nil else { return }
        let name = diskImageDisplayNames[application.normalizedPath] ?? (application.basename as NSString).deletingPathExtension
        let request = ArchiveTaskProgress.Installation(entry: application, name: name, directory: directory)
        let control = beginTask(.init(phase: .unpackingApp, filename: archive.lastPathComponent, installation: request))
        installationCancelled = false
        let password = self.password.isEmpty ? nil : self.password
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let snapshot = try ArchiveSourceSnapshot(archive)
                let installer = ApplicationInstaller(dependencies: EngineDependencies(operation: control))
                let installed = try installer.install(
                    archive: archive, applicationPath: application.normalizedPath,
                    destinationDirectory: directory, password: password, phaseChanged: { phase in
                        DispatchQueue.main.async {
                            guard self.activeTask === control, !control.isCancelled else { return }
                            self.taskProgress?.phase = phase == .verifying ? .checkingApp : .installing
                            if phase == .installing { self.taskProgress?.start = ProcessInfo.processInfo.systemUptime }
                        }
                    }, confirmReplacement: { replacement in
                        DispatchQueue.main.sync {
                            guard !control.isCancelled else { return false }
                            return confirmReplacement?(replacement) ?? ApplicationReplacementPrompt.confirm(replacement)
                        }
                    }, copyProgress: { progress in
                        DispatchQueue.main.async {
                            guard self.activeTask === control, !control.isCancelled, var task = self.taskProgress else { return }
                            if progress.totalBytes > 0 {
                                task.fraction = progress.fractionCompleted
                                task.transfer = .init(bytes: progress.copiedBytes, total: progress.totalBytes, start: task.start)
                                self.taskProgress = task
                            }
                        }
                    })
                DispatchQueue.main.async {
                    guard self.finishTask(control, result: .installed(installed)) else { return }
                    self.status = "安装完成：\(installed.path)"
                    self.completedOperation = ArchiveOperationCompletion(source: archive, destination: installed.deletingLastPathComponent(),
                        kind: .installation, sourceSnapshot: snapshot)
                }
            } catch is ApplicationInstallationCancelled {
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    self.status = "已取消安装"
                    // A declined replacement is a normal in-app cancellation. Keep the browser open.
                    self.installationCancelled = false
                }
            } catch {
                DispatchQueue.main.async {
                    if let failure = error as? OrzipError, failure.code == .password,
                       !["dmg", "iso"].contains(archive.pathExtension.lowercased()) {
                        guard self.finishTask(control) else { return }
                        self.handleFailure(error, retry: .install(application, directory), archive: archive)
                        return
                    }
                    let reason = Self.installationFailureReason(error)
                    guard self.finishTask(control, result: .failed(reason)) else { return }
                    self.status = "失败：\(reason)"
                }
            }
        }
    }

    private static func installationFailureReason(_ error: Error) -> String {
        guard let failure = error as? OrzipError else { return error.localizedDescription }
        switch failure.message {
        case "application requires a valid Contents/Info.plist with CFBundlePackageType APPL and CFBundleExecutable",
             "CFBundleExecutable must name a regular executable file under Contents/MacOS":
            return L10n.text("应用缺少有效的配置或可执行文件，请重新下载安装包。")
        case "selected application is not in the archive manifest":
            return L10n.text("在安装包中找不到所选应用，请重新打开安装包。")
        default:
            return failure.message
        }
    }

    func retryInstallation() {
        guard let task = taskProgress, case .failed = task.state, let request = task.installation else { return }
        install(application: request.entry, to: request.directory)
    }

    func dismissInstallationResult() {
        guard taskProgress?.isResult == true, !busy else { return }
        if completedOperation?.kind == .installation { completedOperation = nil }
        taskProgress = nil
        status = ""
    }

    func openInstalledApplication() {
        guard case .installed(let url) = taskProgress?.state else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            DispatchQueue.main.async {
                guard self.taskProgress?.state == .installed(url) else { return }
                if let error {
                    self.errorTitle = "无法打开应用"
                    self.errorMessage = error.localizedDescription
                } else {
                    self.dismissInstallationResult()
                }
            }
        }
    }

    /// Returns true only when the user choice completed; the view then exits (or processes queued services).
    func resolveCompletion(deleteSource: Bool, recycle: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) -> Bool {
        guard let completion = completedOperation, !busy else { return false }
        if completion.kind == .installation { taskProgress = nil }
        do {
            if deleteSource {
                try completion.sourceSnapshot.validate(completion.source)
                try recycle(completion.source)
            }
            completedOperation = nil
            return true
        } catch {
            completedOperation = nil
            fail(error)
            return false
        }
    }

    // MARK: - create

    func create(output: URL, inputs: [URL], revealResult: Bool = false) {
        guard !busy, !inputs.isEmpty else { return }
        let control = beginTask(.init(phase: .compressing, filename: output.lastPathComponent))
        let stdout = BufferOutput()
        let stderr = BufferOutput()
        let dependencies = EngineDependencies(operation: control)
        let inputPaths = inputs.map(\.path)

        DispatchQueue.global(qos: .userInitiated).async {
            let reporter = Reporter(stdout: stdout, stderr: stderr)
            do {
                let pipeline = CreationPipeline(dependencies: dependencies, reporter: reporter)
                let code = try pipeline.run(outputPath: output.path,
                                            inputs: inputPaths,
                                            options: CreateOptions(level: 6))
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    if code == .ok {
                        self.status = "已创建 \(output.lastPathComponent)"
                        if revealResult { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                    } else {
                        self.status = "创建完成，退出码 \(code.rawValue)"
                    }
                    if !stderr.text.isEmpty {
                        self.errorMessage = stderr.text
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.finishTask(control) else { return }
                    self.fail(error)
                }
            }
        }
    }

    // MARK: - helpers

    private func fail(_ message: String) {
        errorTitle = "操作失败"
        busy = false
        status = "失败：\(message)"
        errorMessage = message
    }

    private func fail(_ error: Error) {
        busy = false
        errorTitle = "操作失败"
        if let missing = error as? OrzipError, missing.code == .toolMissing, missing.subject == "7zz" {
            errorTitle = "解压引擎不可用"
            status = "未能启动 7-Zip 解压引擎"
            errorMessage = "Orzip 未能启动解压此文件所需的内置引擎。请重新安装完整的最新版 Orzip 后再试。\n\n如果设置过 ORZIP_7ZZ，请清除该自定义配置或修正工具路径。"
            return
        }
        if let conflict = error as? OrzipError, conflict.code == .ioError,
           conflict.message == "application already exists; choose another destination" {
            errorTitle = "应用已存在"
            status = "未安装：\(conflict.subject) 已存在"
            errorMessage = "目标文件夹中已存在“\(conflict.subject)”。原应用未被替换。\n\n如需安装到其他位置，请点击“安装应用…”并选择其他文件夹。"
            return
        }
        if let orzip = error as? OrzipError {
            status = "失败：\(orzip.message)"
            errorMessage = "\(orzip.message)\n\n退出码：\(orzip.code.rawValue)"
        } else {
            status = "失败：\(error.localizedDescription)"
            errorMessage = error.localizedDescription
        }
    }

    func sizeText(_ entry: ArchiveEntry) -> String {
        if entry.isDirectory { return "—" }
        guard let bytes = entry.size else { return "—" }
        if bytes < 1_000 { return L10n.format("%lld 字节", bytes) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func dateText(_ entry: ArchiveEntry) -> String {
        guard let date = entry.modified else { return "—" }
        return EntryFormatter.iso8601UTC(date)
            .replacingOccurrences(of: "T", with: " ")
            .replacingOccurrences(of: "Z", with: " UTC")
    }
}
