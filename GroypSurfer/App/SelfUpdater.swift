import AppKit

/// Update from Source (Settings ▸ About Groyp Surfer, and the app menu): rebuilds the app from its
/// source checkout and relaunches it.
///
/// The app is sandboxed and can't run `xcodebuild` or `git`, so it runs hooks that `scripts/install.sh`
/// puts in ~/Library/Application Scripts/<bundle id>/. macOS runs scripts from there outside the
/// sandbox via `NSUserUnixTask`. `update-from-source` builds, then swaps the bundle once this process
/// exits; `source-status` says which build the source folder would make now.
@MainActor
final class SelfUpdater: ObservableObject {
    static let shared = SelfUpdater()

    @Published private(set) var isUpdating = false
    /// The build's latest step ("Compiling BrowserTab.swift"), while updating.
    @Published private(set) var step: String?
    /// Why the last update didn't finish. Cleared when the next one starts.
    @Published private(set) var error: String?
    /// The source folder and the build number it would make now. Nil until read, or when the
    /// hook isn't installed.
    @Published private(set) var source: SourceStatus?

    struct SourceStatus: Equatable {
        let folder: String
        let build: String
    }

    private static let updateHook = "update-from-source"
    private static let statusHook = "source-status"

    private func hookURL(_ name: String) -> URL? {
        guard let url = try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(name),
            FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// This app's build number (CFBundleVersion): the source's commit count when it was built,
    /// with ".1" when it had uncommitted changes.
    static var installedBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    /// Reads the source folder's build number again.
    func refreshSource() {
        guard !isUpdating, let url = hookURL(Self.statusHook), let task = try? NSUserUnixTask(url: url) else { return }
        let out = Pipe()
        task.standardOutput = out.fileHandleForWriting
        task.execute(withArguments: []) { error in
            try? out.fileHandleForWriting.close()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            Task { @MainActor in
                if error == nil, lines.count >= 2 {
                    self.source = SourceStatus(folder: lines[0], build: lines[1])
                }
            }
        }
    }

    func update() {
        guard !isUpdating else { return }
        guard let url = hookURL(Self.updateHook), let task = try? NSUserUnixTask(url: url) else {
            error = "The updater isn’t set up. Run scripts/install.sh once from the Groyp Surfer source folder in Terminal. "
                + "After that, Update from Source rebuilds and reinstalls the app for you."
            return
        }

        isUpdating = true
        error = nil
        step = nil
        let out = Pipe()
        let errorPipe = Pipe()
        task.standardOutput = out.fileHandleForWriting
        task.standardError = errorPipe.fileHandleForWriting
        // Lines arrive while it builds: show the latest.
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let line = String(decoding: data, as: UTF8.self)
                .split(separator: "\n").last.map(String.init)
            Task { @MainActor in if let line { self.step = Self.stepText(line) } }
        }
        let pid = String(ProcessInfo.processInfo.processIdentifier)

        task.execute(withArguments: [pid]) { error in
            try? out.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
            let stderr = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                out.fileHandleForReading.readabilityHandler = nil
                self.isUpdating = false
                self.step = nil
                if let error {
                    let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.error = detail.isEmpty ? error.localizedDescription : detail
                } else {
                    // The hook is waiting for us to quit before it installs the new build and relaunches.
                    NSApp.terminate(nil)
                }
            }
        }
    }

    /// A line from the hook, as the About page shows it: "STEP Linking" → "Linking".
    nonisolated static func stepText(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("STEP ") ? String(trimmed.dropFirst(5)) : trimmed
    }

    /// How the source compares with this build, for the About page.
    enum Comparison: Equatable {
        case upToDate
        /// Commits in the source that this build doesn't have.
        case newChanges(Int)
        /// Same commit, but the source has edits not yet committed.
        case uncommitted
        case unknown
    }

    nonisolated static func compare(installed: String, source: String?) -> Comparison {
        guard let source else { return .unknown }
        func parts(_ build: String) -> (Int, Bool)? {
            let pieces = build.split(separator: ".")
            guard let first = pieces.first, let count = Int(first) else { return nil }
            return (count, pieces.count > 1)
        }
        guard let have = parts(installed), let next = parts(source) else { return .unknown }
        if next.0 > have.0 { return .newChanges(next.0 - have.0) }
        if next.0 == have.0, next.1, !have.1 { return .uncommitted }
        return .upToDate
    }
}
