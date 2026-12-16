import SwiftUI

/// View ▸ Developer, as in Chrome: View Source (⌥⌘U), Developer Tools (⌥⌘I),
/// JavaScript Console (⌥⌘J). Commands go to the key window.
struct DeveloperCommands: Commands {
    @ObservedObject var app: AppModel

    private var store: TabStore? {
        _ = app.revision
        return app.keyStore
    }

    var body: some Commands {
        // File ▸ Save Page As… (⌘S). BrowserCommands empties the default Save group.
        CommandGroup(after: .saveItem) {
            Button("Save Page As…") { store?.savePageAs() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(store?.pageToolTab == nil)
        }

        CommandGroup(after: .toolbar) {
            Divider()
            Menu("Developer") {
                Button("View Source") { store?.viewSource() }
                    .keyboardShortcut("u", modifiers: [.command, .option])
                Button("Developer Tools") { store?.showDeveloperTools() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button("JavaScript Console") { store?.showDeveloperTools(console: true) }
                    .keyboardShortcut("j", modifiers: [.command, .option])
            }
            .disabled(store?.pageToolTab == nil)
        }
    }
}
