import AppKit
import WebKit
import Combine

@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    enum State: Equatable {
        case choosingDestination
        case downloading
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

    init(sourceURL: URL?, filename: String) {
        self.sourceURL = sourceURL
        self.filename = filename
    }

    var isActive: Bool { state == .downloading || state == .choosingDestination }

    func cancel() {
        download?.cancel { _ in }
        state = .cancelled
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

    var activeCount: Int { items.filter(\.isActive).count }

    func adopt(_ download: WKDownload) {
        download.delegate = self
        let item = DownloadItem(sourceURL: download.originalRequest?.url,
                                filename: download.originalRequest?.url?.lastPathComponent ?? "Download")
        item.download = download
        itemsByDownload[ObjectIdentifier(download)] = item
        items.insert(item, at: 0)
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

        let commit: (URL) -> Void = { url in
            // NSSavePanel already asked the user to confirm replacing an existing file;
            // WKDownload refuses to overwrite, so remove it first.
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            item?.destination = url
            item?.filename = url.lastPathComponent
            item?.state = .downloading
            if let item {
                item.progressObservation = download.progress.observe(\.fractionCompleted) { [weak item] p, _ in
                    let fraction = p.fractionCompleted, done = p.completedUnitCount, total = p.totalUnitCount
                    Task { @MainActor in
                        item?.fraction = fraction
                        item?.bytesReceived = done
                        item?.bytesExpected = total
                    }
                }
            }
            completionHandler(url)
        }

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = self.chosenURL(panel) else {
                item?.state = .cancelled
                completionHandler(nil) // cancels the download
                self?.onNotice?(Notice(text: "Download cancelled", symbol: "xmark.circle", kind: .info))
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
                        self?.onNotice?(Notice(text: "Download cancelled", symbol: "xmark.circle", kind: .info))
                    }
                }
            } else {
                commit(url)
            }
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
        #if DEBUG
        if let u = debugChosenURL { debugChosenURL = nil; return u }
        #endif
        return panel.url
    }

    /// Cancel is the first button, so Return does not save an installer or a script.
    private func confirmDangerous(filename: String, window: NSWindow?, proceed: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "“\(filename)” can change your Mac"
        alert.informativeText = "This is a program, installer, script, or web page. Parallax will not open it. Download it only if you trust the site."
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
        onNotice?(Notice(text: "Downloaded “\(item.filename)”", symbol: "checkmark.circle.fill", kind: .success,
                         actionTitle: "Show in Finder", action: { [weak self, weak item] in
                             if let item { self?.reveal(item) }
                         }))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = itemsByDownload.removeValue(forKey: ObjectIdentifier(download)) else { return }
        item.progressObservation = nil
        if item.state == .cancelled { return }
        let message = (error as NSError).localizedDescription
        item.state = .failed(message)
        onNotice?(Notice(text: "Download failed: \(item.filename) — \(message)", symbol: "exclamationmark.triangle.fill", kind: .error))
    }
}
