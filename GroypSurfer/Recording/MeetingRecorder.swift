import AppKit
import AVFoundation
import Combine
import WebKit

/// Records meetings to an audio file on this Mac: what Groyp Surfer plays (the other people in a call)
/// mixed with the person's microphone. Audio only; nothing leaves the Mac.
///
/// One recording at a time for the whole app, since it captures all of Groyp Surfer's sound.
/// Started from the toolbar's record button or View ▸ Record Meeting Audio (⌥⌘R).
@MainActor
final class MeetingRecorder: ObservableObject {
    static let shared: MeetingRecorder = {
        // Scripted runs keep their own settings.
        if ProcessInfo.processInfo.arguments.contains("-RecordingFolder"),
           let suite = UserDefaults(suiteName: "local.groyp.recording-test") {
            suite.removePersistentDomain(forName: "local.groyp.recording-test")
            return MeetingRecorder(defaults: suite)
        }
        return MeetingRecorder()
    }()

    enum Format: String, CaseIterable, Identifiable {
        case mp3, m4a
        var id: String { rawValue }
        var label: String { rawValue.uppercased() }
        var fileExtension: String { rawValue }
    }

    /// When the current recording started. Nil when nothing is recording.
    @Published private(set) var startedAt: Date?
    /// The file being written.
    @Published private(set) var currentFile: URL?
    /// The last finished recording, for "Show in Finder".
    @Published private(set) var lastSaved: URL?
    @Published private(set) var lastDuration: TimeInterval = 0
    /// Why the last start failed, or a warning about the recording on screen.
    @Published var notice: String?
    /// Whether the current recording includes the microphone.
    @Published private(set) var recordingMicrophone = false
    @Published private(set) var levels = MeetingAudioCapture.Levels()
    @Published private(set) var isStarting = false

    @Published var format: Format { didSet { defaults.set(format.rawValue, forKey: Keys.format) } }
    @Published var includesMicrophone: Bool { didSet { defaults.set(includesMicrophone, forKey: Keys.microphone) } }
    @Published var showsToolbarButton: Bool { didSet { defaults.set(showsToolbarButton, forKey: Keys.toolbar) } }
    @Published private(set) var folder: URL

    var isRecording: Bool { startedAt != nil }

    private enum Keys {
        static let format = "recording.format"
        static let microphone = "recording.includesMicrophone"
        static let toolbar = "recording.showsToolbarButton"
        static let folder = "recording.folderBookmark"
    }

    private let defaults: UserDefaults
    private var capture: MeetingAudioCapture?
    private var encoder: RecordingEncoder?
    private var writeError: String?
    private var meter: Timer?
    private var scopedFolder: URL?
    private var heardPages = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        format = Format(rawValue: defaults.string(forKey: Keys.format) ?? "") ?? .mp3
        includesMicrophone = defaults.object(forKey: Keys.microphone) as? Bool ?? true
        showsToolbarButton = defaults.object(forKey: Keys.toolbar) as? Bool ?? true
        if let path = Self.argumentFolder {
            folder = URL(fileURLWithPath: path, isDirectory: true)
        } else if let data = defaults.data(forKey: Keys.folder), let url = Self.resolveBookmark(data) {
            folder = url
            if url.startAccessingSecurityScopedResource() { scopedFolder = url }
        } else {
            folder = Self.defaultFolderInUse(customFolderChosen: defaults.data(forKey: Keys.folder) != nil)
        }
    }

    // MARK: Folder

    /// ~/Downloads/Groyp Surfer Recordings. The sandbox lets Groyp Surfer write in Downloads.
    static var defaultFolder: URL {
        NotesLibrary.realHome.appendingPathComponent("Downloads/Groyp Surfer Recordings", isDirectory: true)
    }

    /// The default folder before the app was renamed.
    static var legacyDefaultFolder: URL {
        NotesLibrary.realHome.appendingPathComponent("Downloads/Parallax Recordings", isDirectory: true)
    }

    /// Run at launch: renames ~/Downloads/Parallax Recordings to ~/Downloads/Groyp Surfer Recordings when
    /// the old one exists, the new one doesn't, and the person hasn't picked a folder of their own.
    static func renameLegacyDefaultFolder(defaults: UserDefaults = .standard) {
        guard argumentFolder == nil else { return }
        _ = defaultFolderInUse(customFolderChosen: defaults.data(forKey: Keys.folder) != nil)
    }

    private static func defaultFolderInUse(customFolderChosen: Bool) -> URL {
        RenamedFolder.resolve(legacy: legacyDefaultFolder, current: defaultFolder,
                              customFolderChosen: customFolderChosen, allowMove: RenamedFolder.mayMoveRealFolders)
    }

    private static var argumentFolder: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-RecordingFolder"), args.indices.contains(i + 1) else { return nil }
        return (args[i + 1] as NSString).expandingTildeInPath
    }

    var isDefaultFolder: Bool {
        let path = folder.standardizedFileURL.path
        return path == Self.defaultFolder.standardizedFileURL.path || path == Self.legacyDefaultFolder.standardizedFileURL.path
    }

    var folderDisplayPath: String {
        let home = NotesLibrary.realHome.path
        return folder.path.hasPrefix(home) ? "~" + folder.path.dropFirst(home.count) : folder.path
    }

    func chooseFolder(in window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.title = "Recordings Folder"
        panel.message = "Choose where Groyp Surfer saves meeting recordings."
        panel.prompt = "Use Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.use(folder: url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func use(folder url: URL) {
        if let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: Keys.folder)
        }
        if !isRecording { scopedFolder?.stopAccessingSecurityScopedResource() }
        scopedFolder = url.startAccessingSecurityScopedResource() ? url : nil
        folder = url
    }

    func useDefaultFolder() {
        defaults.removeObject(forKey: Keys.folder)
        if !isRecording { scopedFolder?.stopAccessingSecurityScopedResource() }
        scopedFolder = nil
        folder = Self.defaultFolderInUse(customFolderChosen: false)
    }

    private static func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    // MARK: Recording

    func toggle(store: TabStore?) {
        if isRecording { stop() } else { Task { await start(title: Self.meetingTitle(in: store)) } }
    }

    func start(title: String?) async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        notice = nil

        var microphone = includesMicrophone
        if microphone, !(await Self.microphoneAllowed()) {
            microphone = false
            notice = "Recording without your microphone: Groyp Surfer isn’t allowed to use it. Turn it on in System Settings ▸ Privacy & Security ▸ Microphone."
        }

        let url: URL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = Self.uniqueFile(in: folder, name: Self.fileName(title: title, date: Date()), ext: format.fileExtension)
        } catch {
            notice = "Groyp Surfer can’t save to \(folderDisplayPath): \(error.localizedDescription) Choose another folder in Settings ▸ General ▸ Recording."
            return
        }

        let capture = MeetingAudioCapture(includesMicrophone: microphone)
        do {
            try capture.prepare()
            let encoder: RecordingEncoder = switch format {
            case .mp3: try MP3RecordingEncoder(url: url, sampleRate: capture.sampleRate)
            case .m4a: try M4ARecordingEncoder(url: url, sampleRate: capture.sampleRate)
            }
            writeError = nil
            capture.onSamples = { [weak self, encoder] samples in
                do { try encoder.append(samples) } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.writeFailed(message) } }
                }
            }
            try capture.start()
            self.capture = capture
            self.encoder = encoder
        } catch {
            capture.stop()
            try? FileManager.default.removeItem(at: url)
            notice = error.localizedDescription
            return
        }
        currentFile = url
        recordingMicrophone = microphone
        heardPages = false
        startedAt = Date()
        startMeter()
    }

    /// Ends the recording and closes the file. Safe to call when nothing is recording.
    func stop() {
        guard let capture, let started = startedAt else { return }
        capture.stop()
        do { try encoder?.finish() } catch { notice = error.localizedDescription }
        self.capture = nil
        encoder = nil
        meter?.invalidate()
        meter = nil
        levels = .init()
        lastDuration = Date().timeIntervalSince(started)
        lastSaved = currentFile
        currentFile = nil
        startedAt = nil
        if let writeError { notice = writeError }
    }

    func showLastInFinder() {
        guard let lastSaved else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastSaved])
    }

    private func writeFailed(_ message: String) {
        guard writeError == nil else { return }
        writeError = message
        stop()
    }

    private func startMeter() {
        meter?.invalidate()
        meter = Timer.scheduledTimer(withTimeInterval: 0.125, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let capture = self.capture else { return }
                let levels = capture.takeLevels()
                self.levels = levels
                if levels.pages > 0.001 { self.heardPages = true }
                // Sound plays but nothing reaches the tap: macOS's audio-recording permission is off.
                if !self.heardPages, let started = self.startedAt, Date().timeIntervalSince(started) > 6,
                   self.notice == nil,
                   AppModel.current?.stores.contains(where: { $0.tabs.contains { $0.isAudible } }) == true {
                    self.notice = "No sound from pages is reaching the recording. Allow Groyp Surfer in System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording ▸ System Audio Recording Only."
                }
            }
        }
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: Names

    /// The tab most likely to be the meeting: one using the microphone or camera, then one playing
    /// sound, then the selected tab.
    static func meetingTitle(in store: TabStore?) -> String? {
        guard let store else { return nil }
        let tabs = store.tabs
        let calling = tabs.first { $0.webView.microphoneCaptureState != .none || $0.webView.cameraCaptureState != .none }
        let tab = calling ?? tabs.first { $0.isAudible } ?? store.selectedTab
        guard let tab, !tab.isStartPage, tab.internalPage == nil else { return nil }
        let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? tab.url?.host : title
    }

    /// "2026-11-19 14.30 Meet – abc-defg-hij". Characters Finder can't show are replaced.
    nonisolated static func fileName(title: String?, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        var name = formatter.string(from: date)
        let cleaned = (title ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        if !cleaned.isEmpty { name += " " + String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces) }
        else { name += " Recording" }
        return name
    }

    nonisolated static func uniqueFile(in folder: URL, name: String, ext: String) -> URL {
        var url = folder.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    nonisolated static func clock(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
