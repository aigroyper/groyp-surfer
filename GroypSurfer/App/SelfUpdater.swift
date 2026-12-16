import AppKit

/// Groyp Surfer ▸ Update from Source… — rebuilds the app from its source checkout and relaunches it.
///
/// The app is sandboxed and can't run `xcodebuild`, so it runs a hook that `scripts/install.sh`
/// puts in ~/Library/Application Scripts/<bundle id>/. macOS runs scripts from there outside the
/// sandbox via `NSUserUnixTask`. The hook builds, then swaps the bundle once this process exits.
@MainActor
final class SelfUpdater: ObservableObject {
    static let shared = SelfUpdater()

    @Published private(set) var isUpdating = false

    private static let hookName = "update-from-source"

    private var hookURL: URL? {
        try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(Self.hookName)
    }

    func update() {
        guard !isUpdating else { return }
        guard let url = hookURL, FileManager.default.isExecutableFile(atPath: url.path),
              let task = try? NSUserUnixTask(url: url) else {
            alert("Updater isn't set up",
                  "Run scripts/install.sh once from the Groyp Surfer source folder in Terminal. "
                  + "After that, this menu item rebuilds and reinstalls the app for you.")
            return
        }

        isUpdating = true
        let errorPipe = Pipe()
        task.standardError = errorPipe.fileHandleForWriting
        let pid = String(ProcessInfo.processInfo.processIdentifier)

        task.execute(withArguments: [pid]) { error in
            try? errorPipe.fileHandleForWriting.close()
            let stderr = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                self.isUpdating = false
                if let error {
                    let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.alert("Update failed", detail.isEmpty ? error.localizedDescription : detail)
                } else {
                    // The hook is waiting for us to quit before it installs the new build and relaunches.
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
