import SwiftUI

// MARK: - New Tab

struct NewTabSettings: View {
    @ObservedObject var settings: BrowserSettings
    @State private var newTitle = ""
    @State private var newAddress = ""
    @State private var addFailed = false

    private var atLimit: Bool { settings.startShortcuts.count >= StartShortcut.maxCount }

    var body: some View {
        SettingsCard(title: "Assistant prompt", footer: "A text box on the new-tab page that drafts your question into the assistant column.") {
            ToggleRow(title: "Show the “Ask” prompt", isOn: $settings.showAssistantPrompt)
        }

        SettingsCard(title: "Shortcuts (\(settings.startShortcuts.count) of \(StartShortcut.maxCount))") {
            if settings.startShortcuts.isEmpty {
                EmptyRow(text: "No shortcuts. Add one below.")
            }
            ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                if index > 0 { RowDivider() }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title).font(.ui(TypeScale.callout)).foregroundStyle(Theme.text)
                        Text(s.url.absoluteString).font(.dataMono(TypeScale.caption)).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 12)
                    ChromeButton(symbol: "arrow.left", help: "Move left", isEnabled: index > 0, size: 26) {
                        settings.moveShortcut(id: s.id, by: -1)
                    }
                    ChromeButton(symbol: "arrow.right", help: "Move right",
                                 isEnabled: index < settings.startShortcuts.count - 1, size: 26) {
                        settings.moveShortcut(id: s.id, by: 1)
                    }
                    ChromeButton(symbol: "trash", help: "Remove \(s.title)", size: 26) { settings.removeShortcut(id: s.id) }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }

        SettingsCard(title: "Add a Shortcut") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SettingsField(placeholder: "Name (optional)", text: $newTitle, onSubmit: add)
                        .frame(width: 180)
                    SettingsField(placeholder: "example.com", text: $newAddress, mono: true, onSubmit: add)
                    Button("Add", action: add)
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .disabled(atLimit || newAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if addFailed {
                    Text("Enter a web address like example.com or https://example.com.")
                        .font(.ui(TypeScale.footnote)).foregroundStyle(Theme.danger)
                } else if atLimit {
                    Text("You’ve reached the limit of \(StartShortcut.maxCount) shortcuts.")
                        .font(.ui(TypeScale.footnote)).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(16)
        }

        HStack {
            Spacer()
            Button("Restore Default Shortcuts") { settings.restoreDefaultShortcuts() }
                .buttonStyle(SettingsButtonStyle())
                .disabled(settings.startShortcuts == StartShortcut.defaults)
        }
        .onChange(of: newAddress) { addFailed = false }
    }

    private func add() {
        guard !atLimit else { return }
        if settings.addShortcut(title: newTitle, address: newAddress) {
            newTitle = ""; newAddress = ""; addFailed = false
        } else {
            addFailed = true
        }
    }
}
