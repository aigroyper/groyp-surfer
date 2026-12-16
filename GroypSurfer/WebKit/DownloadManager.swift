import AppKit
import WebKit
import Combine

@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    enum State: Equatable {
        case choosingDestination
        case downloading
        /// Stopped by the person. `resumeData` picks it up where it left off.
        case paused
        case finished
        case failed(String)
        case cancelled
    }

    let id = UUID()
    let sourceURL: URL?
    /// When the download started. The downloads page groups by day.
    let started = Date()
    @Published var filename: String
    @Published var destination: URL?
    @Published var state: State = .choosingDestination
    @Published var fraction: Double = 0
    @Published var bytesReceived: Int64 = 0
    @Published var bytesExpected: Int64 = 0
    fileprivate weak var download: WKDownload?
    fileprivate var progressObservation: NSKeyValueObservation?
    /// WebKit's resume blob from a pause or a dropped connection. Nil when the server can't resume.
    fileprivate(set) var resumeData: Data?
    /// The next destination callback is for a retry of this item, so it reuses the saved file name.
    fileprivate var restarting = false

    init(sourceURL: URL?, filename: String) {
        self.sourceURL = sourceURL
        self.filename = filename
    }

    /// Still in progress or waiting to continue. Paused downloads stay in the list on Clear.
    var isActive: Bool { state == .downloading || state == .choosingDestination || state == .paused }

    var isFailed: Bool { if case .failed = state { return true } else { return false } }

    /// A failed download that WebKit can continue from where it stopped.
    var canResume: Bool { state == .paused || (isFailed && resumeData != nil) }

    /// A failed or cancelled download that can only start over.
    var canRetry: Bool { (isFailed || state == .cancelled) && resumeData == nil && sourceURL != nil }

    func cancel() {
        download?.cancel { _ in }
        resumeData = nil
        if state == .paused, let destination { try? FileManager.default.removeItem(at: destination) }
        state = .cancelled
    }

    /// Stops the transfer and keeps WebKit's resume data, like Chrome's Pause.
    func pause() {
        guard state == .downloading, let download else { return }
        state = .paused
        progressObservation = nil
        download.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData = data }
        }
    }
}

/// Owns every WKDownload: asks where to save (NSSavePanel), tracks progress, and reports
/// completion or failure through `onNotice`.
@MainActor
final class DownloadManager: NSObject, ObservableObject, WKDownloadDelegate {
    /// The window of the tab that started the download, so a background window's save panel
    /// does not appear over whatever window is in front.
    private static func window(for download: WKDownload) -> NSWindow? {
        download.webView?.window ?? NSApp.keyWindow ?? NSApp.mainWindow
    }

    @Published private(set) var items: [DownloadItem] = []
    var onNotice: ((Notice) -> Void)?

    private var itemsByDownload: [ObjectIdentifier: DownloadItem] = [:]

    #if DEBUG
    /// Automation only: save into this folder without showing NSSavePanel.
    var debugAutoSaveDirectory: URL?
    #endif

    var activeCount: Int { items.filter { $0.state == .downloading || $0.state == .choosingDestination }.count }

    /// A web view to resume or retry a download with, when the page that started it is gone.
    var webViewForRestart: (() -> WKWebView?)?

    /// Settings ▸ Advanced security measures ▸ Block all downloads. Kept in step with the
    /// profile's settings by its windows. While on, every download is refused here.
    @Published var blocksDownloads = false
    /// Settings ▸ General ▸ Downloads ▸ Ask where to save each file. Off saves straight to the
    /// Downloads folder under a name that doesn't replace anything. Kept in step by the windows.
    var asksWhereToSave = true
    /// The file a download goes to without the save panel (`asksWhereToSave` off).
    private var presetURL: URL?
    /// Downloads refused since launch, for the popup's notice.
    @Published private(set) var blockedCount = 0
    private var lastBlockedNotice = Date.distantPast

    /// Records a refused download and shows a short message. Messages are at most one every
    /// few seconds, so a page retrying in a loop can't flood the window.
    func noteBlocked(_ url: URL?, now: Date = Date()) {
        blockedCount += 1
        guard now.timeIntervalSince(lastBlockedNotice) > 3 else { return }
        lastBlockedNotice = now
        let name = url.flatMap { $0.scheme == "data" || $0.scheme == "blob" ? nil : $0.lastPathComponent }
        let block = SecurityBlock.download(name == "/" ? nil : name)
        onNotice?(Notice(text: block.text, symbol: block.symbol, kind: .info,
                         actionTitle: onOpenSecuritySettings == nil ? nil : "Settings",
                         action: onOpenSecuritySettings))
    }

    /// Opens Settings ▸ Advanced security measures in the window that showed the message.
    var onOpenSecuritySettings: (() -> Void)?

    func adopt(_ download: WKDownload) {
        if blocksDownloads {
            noteBlocked(download.originalRequest?.url)
            download.cancel { _ in }
            return
        }
        download.delegate = self
        let item = DownloadItem(sourceURL: download.originalRequest?.url,
                                filename: download.originalRequest?.url?.lastPathComponent ?? "Download")
        item.download = download
        itemsByDownload[ObjectIdentifier(download)] = item
        items.insert(item, at: 0)
    }

    /// Continues a paused or interrupted download from its resume data.
    func resume(_ item: DownloadItem) {
        if blocksDownloads { noteBlocked(item.sourceURL); return }
        guard item.canResume, let data = item.resumeData, let webView = item.download?.webView ?? webViewForRestart?() else {
            if item.canRetry || item.sourceURL != nil { retry(item) }
            return
        }
        item.resumeData = nil
        item.state = .downloading
        webView.resumeDownload(fromResumeData: data) { [weak self, weak item] download in
            MainActor.assumeIsolated {
                guard let self, let item else { return }
                self.attach(download, to: item)
            }
        }
    }

    /// Starts a failed or cancelled download again from the beginning, into the same file name.
    func retry(_ item: DownloadItem) {
        if blocksDownloads { noteBlocked(item.sourceURL); return }
        guard let source = item.sourceURL, let webView = item.download?.webView ?? webViewForRestart?() else { return }
        item.resumeData = nil
        item.restarting = item.destination != nil
        item.fraction = 0
        item.bytesReceived = 0
        item.state = item.restarting ? .downloading : .choosingDestination
        webView.startDownload(using: URLRequest(url: source)) { [weak self, weak item] download in
            MainActor.assumeIsolated {
                guard let self, let item else { return }
                self.attach(download, to: item)
            }
        }
    }

    private func attach(_ download: WKDownload, to item: DownloadItem) {
        download.delegate = self
        item.download = download
        itemsByDownload[ObjectIdentifier(download)] = item
        observeProgress(of: download, item: item)
    }

    private func observeProgress(of download: WKDownload, item: DownloadItem) {
        item.progressObservation = download.progress.observe(\.fractionCompleted) { [weak item] p, _ in
            let fraction = p.fractionCompleted, done = p.completedUnitCount, total = p.totalUnitCount
            Task { @MainActor in
                guard let item, item.state == .downloading else { return }
                item.fraction = fraction
                item.bytesReceived = done
                if total > 0 { item.bytesExpected = total }
            }
        }
    }

    /// Drops finished, failed and cancelled downloads started at or after `date` from the list.
    /// The files stay on disk, as in Chrome.
    func removeFinished(since date: Date) {
        items.removeAll { !$0.isActive && $0.started >= date }
    }

    func clearFinished() {
        items.removeAll { !$0.isActive }
    }

    /// Removes one finished, failed or cancelled download from the list. The file stays on disk.
    func remove(_ item: DownloadItem) {
        guard !item.isActive else { return }
        items.removeAll { $0.id == item.id }
    }

    /// Opens a finished download with its default app. Dangerous file types are only revealed in Finder.
    func open(_ item: DownloadItem) {
        guard item.state == .finished, let url = item.destination else { return }
        if DownloadSafety.isDangerous(filename: url.lastPathComponent) {
            reveal(item)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func reveal(_ item: DownloadItem) {
        guard let url = item.destination else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let item = itemsByDownload[ObjectIdentifier(download)]
        if blocksDownloads {
            item?.state = .cancelled
            noteBlocked(download.originalRequest?.url)
            completionHandler(nil)
            return
        }
        // A retry writes to the file the person already chose, without asking again.
        if let item, item.restarting, let destination = item.destination {
            item.restarting = false
            try? FileManager.default.removeItem(at: destination)
            item.state = .downloading
            if response.expectedContentLength > 0 { item.bytesExpected = response.expectedContentLength }
            observeProgress(of: download, item: item)
            completionHandler(destination)
            return
        }
        item?.filename = suggestedFilename
        item?.bytesExpected = response.expectedContentLength

        let panel = NSSavePanel()
        panel.title = "Save Download"
        panel.nameFieldStringValue = suggestedFilename
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            panel.directoryURL = downloads
        }
        // A download the assistant's click started: the person decides, knowing who asked.
        if let webView = download.webView, AgentDialogs.recentlyActed(on: webView, within: 20) {
            let site = download.originalRequest?.url?.host() ?? webView.url?.host() ?? "a site"
            panel.message = "The assistant started this download from \(site). Save it only if you want the file."
        }

        let commit: (URL) -> Void = { [unowned self] url in
            // NSSavePanel already asked the user to confirm replacing an existing file;
            // WKDownload refuses to overwrite, so remove it first.
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            item?.destination = url
            item?.filename = url.lastPathComponent
            item?.state = .downloading
            if let item { self.observeProgress(of: download, item: item) }
            completionHandler(url)
        }

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            // Turned on while the save panel was open: the file doesn't start.
            if let self, self.blocksDownloads {
                item?.state = .cancelled
                completionHandler(nil)
                self.noteBlocked(download.originalRequest?.url)
                return
            }
            guard let self, response == .OK, let url = self.chosenURL(panel) else {
                item?.state = .cancelled
                completionHandler(nil) // cancels the download
                self?.onNotice?(Notice(text: "Download cancelled", symbol: .circleX, kind: .info))
                return
            }
            let name = url.lastPathComponent
            #if DEBUG
            let skipDangerConfirm = self.debugAutoSaveDirectory != nil
            #else
            let skipDangerConfirm = false
            #endif
            if DownloadSafety.isDangerous(filename: name), !skipDangerConfirm {
                self.confirmDangerous(filename: name, window: Self.window(for: download)) { [weak self] proceed in
                    if proceed {
                        commit(url)
                    } else {
                        item?.state = .cancelled
                        completionHandler(nil)
                        self?.onNotice?(Notice(text: "Download cancelled", symbol: .circleX, kind: .info))
                    }
                }
            } else {
                commit(url)
            }
        }

        if !asksWhereToSave,
           let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            presetURL = Self.unusedURL(in: folder, name: suggestedFilename)
            finish(.OK)
            return
        }
        #if DEBUG
        if let dir = debugAutoSaveDirectory {
            panel.directoryURL = dir
            panel.nameFieldStringValue = suggestedFilename
            // NSSavePanel.url is read-only; emulate the user choosing this path.
            debugChosenURL = dir.appendingPathComponent(suggestedFilename)
            finish(.OK)
            return
        }
        #endif
        if let window = Self.window(for: download) {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    #if DEBUG
    private var debugChosenURL: URL?
    #endif
    private func chosenURL(_ panel: NSSavePanel) -> URL? {
        if let u = presetURL { presetURL = nil; return u }
        #if DEBUG
        if let u = debugChosenURL { debugChosenURL = nil; return u }
        #endif
        return panel.url
    }

    /// `name` in `folder`, or "name (2).ext", "name (3).ext"… when that file exists, as Chrome does.
    nonisolated static func unusedURL(in folder: URL, name: String, exists: (URL) -> Bool = {
        FileManager.default.fileExists(atPath: $0.path)
    }) -> URL {
        let safe = name.isEmpty ? "download" : name.replacingOccurrences(of: "/", with: "-")
        let first = folder.appendingPathComponent(safe)
        guard exists(first) else { return first }
        let ext = (safe as NSString).pathExtension
        let base = ext.isEmpty ? safe : (safe as NSString).deletingPathExtension
        for n in 2...9_999 {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            if !exists(candidate) { return candidate }
        }
        return folder.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }

    /// Cancel is the first button, so Return does not save an installer or a script.
    private func confirmDangerous(filename: String, window: NSWindow?, proceed: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "“\(filename)” can change your Mac"
        alert.informativeText = "This is a program, installer, script, or web page. Groyp Surfer will not open it. Download it only if you trust the site."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Download")
        let answer: (NSApplication.ModalResponse) -> Void = { response in
            proceed(response == .alertSecondButtonReturn)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = itemsByDownload.removeValue(forKey: ObjectIdentifier(download)) else { return }
        item.progressObservation = nil
        item.fraction = 1
        item.state = .finished
        if let destination = item.destination {
            DownloadSafety.applyQuarantine(to: destination, host: item.sourceURL?.host ?? "")
        }
        onNotice?(Notice(text: "Downloaded “\(item.filename)”", symbol: .circleCheck, kind: .success,
                         actionTitle: "Show in Finder", action: { [weak self, weak item] in
                             if let item { self?.reveal(item) }
                         }))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = itemsByDownload.removeValue(forKey: ObjectIdentifier(download)) else { return }
        item.progressObservation = nil
        if item.state == .cancelled { return }
        if item.state == .paused {
            if let resumeData { item.resumeData = resumeData }
            return
        }
        let message = (error as NSError).localizedDescription
        item.resumeData = resumeData
        item.state = .failed(message)
        onNotice?(Notice(text: "Download failed: \(item.filename) — \(message)", symbol: .triangleAlert, kind: .error))
    }
}
