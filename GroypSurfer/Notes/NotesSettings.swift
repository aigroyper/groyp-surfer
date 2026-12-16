import AppKit
import SwiftUI

/// Settings ▸ General ▸ Notes: where notes are kept, and whether Groyp Surfer opens Markdown files.
struct NotesSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject private var library = NotesLibrary.shared
    @ObservedObject private var handler = MarkdownHandler.shared

    var body: some View {
        SettingsCard(title: "Notes",
                     footer: "Notes are plain Markdown files in this folder, readable by any editor. Nothing is synced or uploaded.") {
            SettingsRow(title: "Notes folder", detail: library.displayPath) {
                HStack(spacing: 8) {
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([library.root]) }
                        .buttonStyle(SettingsButtonStyle())
                    Button("Change…") { library.chooseFolder(in: store.window) }
                        .buttonStyle(SettingsButtonStyle())
                    if !library.isDefaultFolder {
                        Button("Use Default") { library.useDefaultFolder() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
                .fixedSize()
            }
            RowDivider()
            SettingsRow(title: handler.isDefault ? "Groyp Surfer opens Markdown files" : "Open Markdown files in Groyp Surfer",
                        detail: handler.detail) {
                Button(handler.isDefault ? "Default" : "Set as Default") { handler.makeDefault() }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(handler.isDefault)
            }
        }
        .onAppear { handler.refresh() }
    }
}

/// Whether double-clicking a .md file in Finder opens it in Groyp Surfer.
@MainActor
final class MarkdownHandler: ObservableObject {
    static let shared = MarkdownHandler()

    @Published private(set) var isDefault = false
    @Published private(set) var detail = "Checking…"

    func refresh() {
        let current = NSWorkspace.shared.urlForApplication(toOpen: NoteFiles.markdownType)
        isDefault = current?.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath()
        if isDefault {
            detail = ".md files from Finder open in a Groyp Surfer tab, rendered and editable, and save back to the file."
        } else if let current {
            detail = ".md files open in \(FileManager.default.displayName(atPath: current.path).replacingOccurrences(of: ".app", with: "")). You can still use Open With ▸ Groyp Surfer."
        } else {
            detail = "No app opens .md files yet."
        }
    }

    func makeDefault() {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: NoteFiles.markdownType) { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refresh()
                    if let error, self?.isDefault == false { self?.detail = error.localizedDescription }
                }
            }
        }
    }
}
